/**
 * Pulls SAP customer line items one customer at a time and saves them through SAP_Receipts. Used
 * for the initial transfer, where SAP needs the customer code because of the volume, and to pull
 * some customers again after their data was fixed. The daily pull is SAPReceiptSync.
 *
 *  Initial transfer, once:   SAPReceiptCustomerSync.runInitialTransfer();
 *  Some customers again:     SAPReceiptCustomerSync.run(accountIds);
 *  A customer's full history again: clear Account.SAP_Payments_Synced_Until__c, then run.
 *
 * How a run works
 *  - A batch over the Accounts with an SAP Customer Code, a few per transaction (the setting's
 *    Batch Size, 1 to 30). Each customer is asked for once per company code it has bookings in
 *    (Opportunity > Project > Company > Company Code).
 *  - Each customer keeps its own synced-until date (Account.SAP_Payments_Synced_Until__c), first
 *    from the setting's Initial From Date. It moves on only when every call for the customer was
 *    answered and every line saved, so a run started again picks up only what is missing.
 *  - Calls that may pass by themselves (no answer, 5xx, 429) are retried for those customers only,
 *    after the setting's Retry Delays (Minutes). An authentication error stops the run, logged once.
 *  - When the initial transfer has finished, every company's synced-until date is set to the day it
 *    started, and from then on the daily SAPReceiptSync pulls every customer at once.
 */
public without sharing class SAPReceiptCustomerSync implements Database.Batchable<SObject>, Database.AllowsCallouts, Database.Stateful {

    private static final String CLASS_NAME = 'SAPReceiptCustomerSync';
    private static final Integer DEFAULT_BATCH_SIZE = 10;
    /** Up to three company codes each: at most 90 of the 100 callouts a transaction may make. */
    private static final Integer MAX_BATCH_SIZE = 30;
    /** A transaction may wait 120 s on callouts in all; this leaves room for the last one. */
    private static final Integer CALLOUT_BUDGET_MS = 100000;
    private static final Integer CALL_TIMEOUT_MS = 60000;

    // A test cannot run a scheduled retry, so there it is kept here instead.
    @TestVisible private static List<SAPReceiptCustomerSync> retriesInTest = new List<SAPReceiptCustomerSync>();
    @TestVisible private static List<Integer> delaysInTest = new List<Integer>();

    /** Null: every customer with an SAP Customer Code. */
    @TestVisible private final Set<Id> accountIds;
    @TestVisible private final Integer attempt;
    /** The initial transfer: sets the companies' synced-until dates when it is done. */
    @TestVisible private final Boolean initialTransfer;
    /** The day the run started: the end of every customer's range, across retries too. */
    @TestVisible private final Date runDate;

    // Kept across the batch's transactions (Database.Stateful).
    /** Customers whose call may pass on a retry, with the last failure. */
    @TestVisible private Map<Id, Failure> retryable = new Map<Id, Failure>();
    @TestVisible private Boolean stopped = false;

    private class Failure {
        String customerCode;
        String companyCode;
        SAPCallout.Response response;
    }

    @TestVisible
    private SAPReceiptCustomerSync(Set<Id> accountIds, Integer attempt, Boolean initialTransfer, Date runDate) {
        this.accountIds = accountIds;
        this.attempt = attempt;
        this.initialTransfer = initialTransfer;
        this.runDate = runDate;
    }

    /** Every customer with an SAP Customer Code, then the daily pull takes over. Returns the job Id. */
    public static Id runInitialTransfer() {
        return launch(new SAPReceiptCustomerSync(null, 0, true, Date.today()), 0);
    }

    /** These customers, e.g. after their missing sales order was loaded. */
    public static Id run(Set<Id> accountIds) {
        if (accountIds == null || accountIds.isEmpty()) {
            throw new IllegalArgumentException('Give the Accounts to pull.');
        }
        return launch(new SAPReceiptCustomerSync(new Set<Id>(accountIds), 0, false, Date.today()), 0);
    }

    // ---------------------------------------------------------------------------------------------
    // Batch
    // ---------------------------------------------------------------------------------------------

    public Database.QueryLocator start(Database.BatchableContext context) {
        Set<Id> ids = accountIds;
        return Database.getQueryLocator(
            'SELECT Id, SAP_Customer_Code__c, SAP_Payments_Synced_Until__c FROM Account WHERE SAP_Customer_Code__c != null'
            + (ids == null ? '' : ' AND Id IN :ids') + ' ORDER BY Id');
    }

    public void execute(Database.BatchableContext context, List<Account> customers) {
        SAP_Interface_Setting__mdt setting = SAPCallout.setting(SAPReceiptSync.INTERFACE_NAME);
        if (stopped || setting == null) {
            return;
        }
        Map<Id, Set<String>> companyCodes = companyCodes(customers);
        Long started = System.currentTimeMillis();

        List<SAP_Receipts.Line> lines = new List<SAP_Receipts.Line>();
        Map<Id, Account> complete = new Map<Id, Account>();
        Map<String, Id> customerByCode = new Map<String, Id>();
        List<Integration_Log__c> logs = new List<Integration_Log__c>();

        for (Account customer : customers) {
            Set<String> codes = companyCodes.get(customer.Id);
            if (codes == null) {
                continue; // no booking in a company yet: nothing to ask SAP
            }
            customerByCode.put(customer.SAP_Customer_Code__c.trim().toLowerCase(), customer.Id);
            Date fromDate = customer.SAP_Payments_Synced_Until__c != null ? customer.SAP_Payments_Synced_Until__c
                : (setting.Initial_From_Date__c != null ? setting.Initial_From_Date__c : runDate);
            Boolean answered = true;

            for (String companyCode : codes) {
                Integer budgetLeft = CALLOUT_BUDGET_MS - (System.currentTimeMillis() - started).intValue();
                if (stopped || budgetLeft < 5000) {
                    // Out of callout time in this transaction: asked again on the retry.
                    if (!stopped) {
                        retryable.put(customer.Id, failure(customer, companyCode, notReached()));
                    }
                    answered = false;
                    break;
                }
                SAPCallout.Response response = SAPCallout.send(setting,
                    SAPReceiptSync.request(companyCode, customer.SAP_Customer_Code__c, fromDate, runDate),
                    Math.min(CALL_TIMEOUT_MS, budgetLeft));

                if (!response.isSuccess()) {
                    answered = false;
                    if (response.category() == SAPErrorClassifier.getCategoryLabel(SAPErrorClassifier.ErrorCategory.AUTH)) {
                        stopped = true;
                        logs.add(response.failureLog(SAPReceiptSync.LOG_NAME, CLASS_NAME, 'execute',
                            'SAP refused the call (authentication), so this run stopped. Check the Named Credential "'
                                + setting.Named_Credential__c + '". Run it again to pick up the customers not done yet.', null));
                    } else if (response.mayPass()) {
                        retryable.put(customer.Id, failure(customer, companyCode, response));
                    } else {
                        logs.add(response.failureLog(SAPReceiptSync.LOG_NAME, CLASS_NAME, 'execute',
                            describe(customer, companyCode) + ': SAP did not return its line items.', customer.Id));
                    }
                    break;
                }
                try {
                    lines.addAll(SAPReceiptSync.read(response.body, companyCode));
                } catch (Exception ex) {
                    answered = false;
                    Integration_Log__c log = response.failureLog(SAPReceiptSync.LOG_NAME, CLASS_NAME, 'execute',
                        describe(customer, companyCode) + ': SAP answered, but not with a list of line items: ' + ex.getMessage(), customer.Id);
                    IntegrationLogUtility.populateError(log, 'Technical Error', log.Error_Message__c, response.body);
                    logs.add(log);
                    break;
                }
            }
            if (answered) {
                retryable.remove(customer.Id);
                complete.put(customer.Id, new Account(Id = customer.Id, SAP_Payments_Synced_Until__c = runDate));
            }
        }

        List<SAP_Receipts.ResultItem> results = SAP_Receipts.saveLines(lines);
        for (SAP_Receipts.ResultItem result : results) {
            // The customer is asked for these dates again until every line is saved.
            if (!result.success && result.line != null && result.line.customerCode != null) {
                complete.remove(customerByCode.get(result.line.customerCode.trim().toLowerCase()));
            }
        }
        logs.addAll(SAPReceiptSync.failedLines(results, CLASS_NAME));

        if (!complete.isEmpty()) {
            Database.update(complete.values(), false, AccessLevel.SYSTEM_MODE);
        }
        IntegrationLogUtility.insertLogs(logs);
    }

    /**
     * Retries the customers SAP did not answer, after the next delay; when none is left, logs them.
     * At the end of the initial transfer, the daily pull takes over from the day it started.
     */
    public void finish(Database.BatchableContext context) {
        SAP_Interface_Setting__mdt setting = SAPCallout.setting(SAPReceiptSync.INTERFACE_NAME);
        List<Integer> delays = SAPCallout.retryDelays(setting == null ? null : setting.Retry_Delays_Minutes__c);
        if (!retryable.isEmpty() && !stopped && attempt < delays.size()) {
            launch(new SAPReceiptCustomerSync(new Set<Id>(retryable.keySet()), attempt + 1, initialTransfer, runDate), delays[attempt]);
            return;
        }

        List<Integration_Log__c> logs = new List<Integration_Log__c>();
        for (Id customerId : retryable.keySet()) {
            Failure failure = retryable.get(customerId);
            logs.add(failure.response.failureLog(SAPReceiptSync.LOG_NAME, CLASS_NAME, 'finish',
                'Customer ' + failure.customerCode + ', company ' + failure.companyCode + ': SAP did not return its line items'
                    + (attempt > 0 ? ' after ' + (attempt + 1) + ' attempts' : '')
                    + '. Pull it again with SAPReceiptCustomerSync.run(new Set<Id>{ \'' + customerId + '\' }).',
                customerId));
        }
        IntegrationLogUtility.insertLogs(logs);

        if (initialTransfer && !stopped) {
            for (String code : SAPReceiptSync.companyCodes()) {
                SAPReceiptSync.markSyncedUntil(code, runDate);
            }
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    /** The company codes each customer has bookings in, sorted. */
    private static Map<Id, Set<String>> companyCodes(List<Account> customers) {
        Map<Id, List<String>> byCustomer = new Map<Id, List<String>>();
        for (Opportunity booking : [
            SELECT AccountId, Project__r.Company__r.Company_Code__c FROM Opportunity
            WHERE AccountId IN :customers AND Project__r.Company__r.Company_Code__c != null
            WITH SYSTEM_MODE
        ]) {
            if (!byCustomer.containsKey(booking.AccountId)) {
                byCustomer.put(booking.AccountId, new List<String>());
            }
            byCustomer.get(booking.AccountId).add(booking.Project__r.Company__r.Company_Code__c.trim());
        }
        Map<Id, Set<String>> codes = new Map<Id, Set<String>>();
        for (Id customerId : byCustomer.keySet()) {
            List<String> sorted = new List<String>(new Set<String>(byCustomer.get(customerId)));
            sorted.sort();
            codes.put(customerId, new Set<String>(sorted));
        }
        return codes;
    }

    private static Failure failure(Account customer, String companyCode, SAPCallout.Response response) {
        Failure failure = new Failure();
        failure.customerCode = customer.SAP_Customer_Code__c;
        failure.companyCode = companyCode;
        // Kept across transactions: only the start of the answer.
        response.body = response.body == null ? null : response.body.left(2000);
        failure.response = response;
        return failure;
    }

    private static SAPCallout.Response notReached() {
        SAPCallout.Response response = new SAPCallout.Response();
        response.body = 'Not called: the transaction had used its callout time on other customers.';
        return response;
    }

    private static String describe(Account customer, String companyCode) {
        return 'Customer ' + customer.SAP_Customer_Code__c + ', company ' + companyCode;
    }

    private static Integer batchSize(SAP_Interface_Setting__mdt setting) {
        Integer size = setting == null || setting.Batch_Size__c == null ? DEFAULT_BATCH_SIZE : setting.Batch_Size__c.intValue();
        return Math.min(MAX_BATCH_SIZE, Math.max(1, size));
    }

    private static Id launch(SAPReceiptCustomerSync job, Integer delayMinutes) {
        if (Test.isRunningTest() && delayMinutes > 0) {
            retriesInTest.add(job);
            delaysInTest.add(delayMinutes);
            return null;
        }
        Integer size = batchSize(SAPCallout.setting(SAPReceiptSync.INTERFACE_NAME));
        if (delayMinutes > 0) {
            System.scheduleBatch(job, 'SAP Payment Customer Sync retry ' + job.attempt + ' ' + Datetime.now().getTime(), delayMinutes, size);
            return null;
        }
        return Database.executeBatch(job, size);
    }
}