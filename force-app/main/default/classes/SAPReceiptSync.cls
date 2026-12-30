/**
 * The daily pull of SAP customer line items (the statement of account): for each company code,
 * every customer's lines within a date range, saved through SAP_Receipts.
 *
 *  Daily:  System.schedule('SAP Payment Sync', '0 0 2 * * ?', new SAPReceiptSyncSchedule());
 *  Now:    SAPReceiptSync.run('5055', Date.newInstance(2026, 12, 1), Date.today());
 *
 * The initial transfer is not done here: for that volume SAP answers one customer at a time, so it
 * runs through SAPReceiptCustomerSync, which then sets each company's synced-until date. Until a
 * company has that date, the daily run skips it (and logs why) rather than ask SAP for every line
 * since the Initial From Date in one go.
 *
 * How a run works
 *  - One call per company code (Company__c.Company_Code__c), the customer left blank. It asks from
 *    the company's synced-until date (SAP_Sync_State__c "Payments <code>") to today; that last day
 *    again, because lines posted later that day would otherwise be missed, and a line saved twice
 *    is only updated.
 *  - SAP sends every line of the range in one answer. It is saved Records Per Transaction at a time,
 *    each part in its own queueable that then queues the rest. The date moves on once every part is
 *    saved.
 *  - Calls that may pass by themselves (no answer, 5xx, 429) are retried after the setting's Retry
 *    Delays (Minutes); then the failure is logged and the next run asks for the same range again.
 *  - A line that cannot be saved (e.g. its sales order is not in Salesforce yet) is logged. Once the
 *    data is fixed, SAPReceiptCustomerSync.run(accountIds) pulls that customer again.
 *
 * The request, as the JSON body:
 *   {"companyCode": "5055", "customer": "", "dateFrom": "01.12.2026", "dateTo": "07.12.2026", "notedItems": "X"}
 * The answer: {"lineItems": [ ... ]} (see SAP_Receipts for a line's fields).
 *
 * Shared with SAPReceiptCustomerSync: the request, reading the answer and logging failed lines.
 * SAP_Interface_Setting__mdt "Payments" holds the Named Credential, path, records per transaction,
 * batch size, retry delays and the Active switch, all changed in Setup without a deploy.
 */
public without sharing class SAPReceiptSync implements Queueable, Database.AllowsCallouts {

    public static final String INTERFACE_NAME = 'Payments';
    public static final String LOG_NAME = 'SAP Payment Sync';
    private static final String LIST_KEY = 'lineItems';
    private static final Integer DEFAULT_RECORDS_PER_TRANSACTION = 500;

    // A test cannot chain queueables, so there the next job is kept here instead of being queued.
    @TestVisible private static List<SAPReceiptSync> queuedInTest = new List<SAPReceiptSync>();
    @TestVisible private static List<Integer> delaysInTest = new List<Integer>();

    @TestVisible private final String companyCode;
    @TestVisible private final Date fromDate;
    @TestVisible private final Date toDate;
    @TestVisible private final Integer attempt;
    /** The lines of SAP's answer still to save; null until SAP has been called. */
    @TestVisible private final List<Object> remaining;

    @TestVisible
    private SAPReceiptSync(String companyCode, Date fromDate, Date toDate, Integer attempt, List<Object> remaining) {
        this.companyCode = companyCode;
        this.fromDate = fromDate;
        this.toDate = toDate;
        this.attempt = attempt;
        this.remaining = remaining;
    }

    /** Pulls one company's lines for a date range now, whatever the Active switch. */
    public static Id run(String companyCode, Date fromDate, Date toDate) {
        if (String.isBlank(companyCode) || fromDate == null || toDate == null || fromDate > toDate) {
            throw new IllegalArgumentException('Give a company code and a date range with the from date on or before the to date.');
        }
        return enqueue(new SAPReceiptSync(companyCode.trim(), fromDate, toDate, 0, null), 0);
    }

    // ---------------------------------------------------------------------------------------------
    // The scheduled run (SAPReceiptSyncSchedule)
    // ---------------------------------------------------------------------------------------------

    /** Starts every company from its synced-until date to today, unless inactive or a pull is going. */
    public static void startScheduledRun() {
        SAP_Interface_Setting__mdt setting = SAPCallout.setting(INTERFACE_NAME);
        if (setting == null || !setting.Active__c || isRunning()) {
            return;
        }
        Date today = Date.today();
        List<Integration_Log__c> logs = new List<Integration_Log__c>();
        for (String code : companyCodes()) {
            SAP_Sync_State__c state = SAP_Sync_State__c.getInstance(syncStateName(code));
            if (state == null || state.Synced_Until__c == null) {
                Integration_Log__c log = IntegrationLogUtility.buildLog(LOG_NAME, 'SAPReceiptSync', 'startScheduledRun', SAPCallout.DIRECTION, null);
                IntegrationLogUtility.populateError(log, 'Business Error', 'Company ' + code + ' was skipped: it has no synced-until date. '
                    + 'Run the initial transfer (SAPReceiptCustomerSync.runInitialTransfer()), or set the date in Custom Settings > '
                    + 'SAP Sync State > "' + syncStateName(code) + '".', null);
                logs.add(log);
                continue;
            }
            enqueue(new SAPReceiptSync(code, state.Synced_Until__c, today, 0, null), 0);
        }
        IntegrationLogUtility.insertLogs(logs);
    }

    /** A payment pull still going, daily or initial: a second one would only repeat its work. */
    @TestVisible
    private static Boolean isRunning() {
        return [
            SELECT COUNT() FROM AsyncApexJob
            WHERE ((ApexClass.Name = 'SAPReceiptSync' AND JobType = 'Queueable')
                OR (ApexClass.Name = 'SAPReceiptCustomerSync' AND JobType = 'BatchApex'))
                AND Status IN ('Holding', 'Queued', 'Preparing', 'Processing')
        ] > 0;
    }

    // ---------------------------------------------------------------------------------------------
    // Queueable: one company's call, then one part of its answer
    // ---------------------------------------------------------------------------------------------

    public void execute(QueueableContext context) {
        SAP_Interface_Setting__mdt setting = SAPCallout.setting(INTERFACE_NAME);
        List<Object> items = remaining;
        if (items == null) {
            SAPCallout.Response response = SAPCallout.send(setting, request(companyCode, null, fromDate, toDate), 120000);
            if (!response.isSuccess()) {
                retryOrGiveUp(SAPCallout.retryDelays(setting.Retry_Delays_Minutes__c), response);
                return;
            }
            try {
                items = SAPCallout.items(response.body, LIST_KEY);
            } catch (Exception ex) {
                Integration_Log__c log = response.failureLog(LOG_NAME, 'SAPReceiptSync', 'execute',
                    'Company ' + companyCode + ': SAP answered, but not with a list of line items: ' + ex.getMessage(), null);
                IntegrationLogUtility.populateError(log, 'Technical Error', log.Error_Message__c, response.body);
                IntegrationLogUtility.insertLogs(new List<Integration_Log__c>{ log });
                return;
            }
        }

        Integer size = recordsPerTransaction(setting);
        IntegrationLogUtility.insertLogs(failedLines(SAP_Receipts.saveLines(lines(SAPCallout.slice(items, 0, size), companyCode)), 'SAPReceiptSync'));

        if (items.size() > size) {
            enqueue(new SAPReceiptSync(companyCode, fromDate, toDate, 0, SAPCallout.slice(items, size, items.size())), 0);
        } else {
            markSyncedUntil(companyCode, toDate);
        }
    }

    private void retryOrGiveUp(List<Integer> delays, SAPCallout.Response response) {
        if (response.mayPass() && attempt < delays.size()) {
            enqueue(new SAPReceiptSync(companyCode, fromDate, toDate, attempt + 1, null), delays[attempt]);
            return;
        }
        IntegrationLogUtility.insertLogs(new List<Integration_Log__c>{ response.failureLog(LOG_NAME, 'SAPReceiptSync', 'execute',
            'Company ' + companyCode + ': SAP did not return line items' + (attempt > 0 ? ' after ' + (attempt + 1) + ' attempts' : '')
                + ' (' + SAPCallout.format(fromDate) + ' to ' + SAPCallout.format(toDate) + '). '
                + 'The next scheduled run asks for this range again.', null) });
    }

    // ---------------------------------------------------------------------------------------------
    // Shared with SAPReceiptCustomerSync
    // ---------------------------------------------------------------------------------------------

    /** The SOA request's body. A blank customer asks for every customer of the company. */
    public static Map<String, Object> request(String companyCode, String customerCode, Date fromDate, Date toDate) {
        return new Map<String, Object>{
            'companyCode' => companyCode,
            'customer' => customerCode == null ? '' : customerCode.trim(),
            'dateFrom' => SAPCallout.format(fromDate),
            'dateTo' => SAPCallout.format(toDate),
            'notedItems' => 'X'
        };
    }

    /** The lines in SAP's answer (see SAPCallout.items). Throws when there is no list. */
    public static List<SAP_Receipts.Line> read(String body, String companyCode) {
        return lines(SAPCallout.items(body, LIST_KEY), companyCode);
    }

    /**
     * Lines of SAP's list, of the company they were asked for: SAP does not send the company code
     * with each line. An entry that is not a JSON object fails on its own.
     */
    public static List<SAP_Receipts.Line> lines(List<Object> items, String companyCode) {
        List<SAP_Receipts.Line> lines = new List<SAP_Receipts.Line>();
        for (Object item : items) {
            if (item instanceof Map<String, Object>) {
                lines.add(SAP_Receipts.read((Map<String, Object>) item, companyCode));
            } else {
                SAP_Receipts.Line line = new SAP_Receipts.Line();
                line.companyCode = companyCode;
                line.error = 'Not a line item: ' + String.valueOf(item).left(100) + '.';
                lines.add(line);
            }
        }
        return lines;
    }

    /** A log for every line that could not be saved, built through IntegrationLogUtility. */
    public static List<Integration_Log__c> failedLines(List<SAP_Receipts.ResultItem> results, String className) {
        List<Integration_Log__c> logs = new List<Integration_Log__c>();
        for (SAP_Receipts.ResultItem result : results) {
            if (result.success) {
                continue;
            }
            Integration_Log__c log = IntegrationLogUtility.buildLog(LOG_NAME, className, 'saveLines', SAPCallout.DIRECTION, result.recordId);
            IntegrationLogUtility.populateError(log, 'Master Data Error',
                (result.documentNo() == null ? '(no documentNo)' : 'Document ' + result.documentNo()) + ': ' + result.message,
                result.line == null ? null : JSON.serialize(result.line.source));
            logs.add(log);
        }
        return logs;
    }

    /** The company codes to pull: every Company with one, sorted. */
    public static List<String> companyCodes() {
        Set<String> codes = new Set<String>();
        for (Company__c company : [SELECT Company_Code__c FROM Company__c WHERE Company_Code__c != null WITH SYSTEM_MODE]) {
            codes.add(company.Company_Code__c.trim());
        }
        List<String> sorted = new List<String>(codes);
        sorted.sort();
        return sorted;
    }

    public static String syncStateName(String companyCode) {
        return INTERFACE_NAME + ' ' + companyCode;
    }

    /** Moves the company's synced-until date on; a run over an older range never moves it back. */
    public static void markSyncedUntil(String companyCode, Date syncedUntil) {
        SAP_Sync_State__c state = SAP_Sync_State__c.getInstance(syncStateName(companyCode));
        if (state == null) {
            state = new SAP_Sync_State__c(Name = syncStateName(companyCode));
        }
        if (state.Synced_Until__c == null || syncedUntil > state.Synced_Until__c) {
            state.Synced_Until__c = syncedUntil;
            upsert state;
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    private static Integer recordsPerTransaction(SAP_Interface_Setting__mdt setting) {
        Integer size = setting.Page_Size__c == null ? DEFAULT_RECORDS_PER_TRANSACTION : setting.Page_Size__c.intValue();
        return Math.min(2000, Math.max(1, size));
    }

    private static Id enqueue(SAPReceiptSync job, Integer delayMinutes) {
        if (Test.isRunningTest() && System.isQueueable()) {
            queuedInTest.add(job);
            delaysInTest.add(delayMinutes);
            return null;
        }
        return delayMinutes > 0 ? System.enqueueJob(job, delayMinutes) : System.enqueueJob(job);
    }
}