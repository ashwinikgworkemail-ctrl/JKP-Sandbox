/**
 * Pulls SAP tax conditions (the SAP Tax API) changed within a date range and saves them on
 * Tax_Master__c through SAP_Tax.
 *
 *  Daily:    System.schedule('SAP Tax Sync', '0 0 2 * * ?', new SAPTaxSyncSchedule());
 *  Initial load, once:
 *            SAPTaxSync.run(Date.newInstance(2000, 1, 1), Date.today());
 *
 * The request: {"fromDate": "01.12.2026", "toDate": "07.12.2026"} as the JSON body.
 * The answer:  {"header": {"interfaceName": "TaxConditionMaster", "messageId": "...",
 *               "loadType": "DELTA", ...}, "taxConditions": [ ... ]} (see SAP_Tax for a condition).
 *
 * How a run works
 *  - The scheduled run asks SAP for everything changed from the last date that synced completely
 *    (SAP_Sync_State__c "Tax") to today; that last day is asked for again, which does no harm. The
 *    very first run starts at the setting's Initial From Date.
 *  - Tax conditions are few (a rate per classification pair), so the answer is saved in one go.
 *  - With loadType FULL the answer lists every condition SAP has: an SAP tax master it no longer
 *    lists is made inactive. DELTA only saves what it lists.
 *  - The synced-until date moves on once the answer is saved. If SAP cannot be reached after the
 *    retries set in Retry Delays (Minutes), the run stops and the next one asks for the same range.
 *  - Integration_Log__c gets failures only: a call SAP did not answer, and each condition that could
 *    not be saved.
 *
 * SAP_Interface_Setting__mdt "Tax" holds where to call (Named Credential, path) and the retries;
 * nothing runs on schedule while it is inactive. The call, retries and failure logs go through
 * SAPCallout, as for the inventory and payments pulls.
 */
public without sharing class SAPTaxSync implements Queueable, Database.AllowsCallouts {

    public static final String INTERFACE_NAME = 'Tax';
    private static final String LOG_NAME = 'SAP Tax Sync';
    private static final String LIST_KEY = 'taxConditions';

    // A test cannot chain queueables, so there the next job is kept here instead of being queued.
    @TestVisible private static List<SAPTaxSync> queuedInTest = new List<SAPTaxSync>();
    @TestVisible private static List<Integer> delaysInTest = new List<Integer>();

    @TestVisible private final Date fromDate;
    @TestVisible private final Date toDate;
    @TestVisible private final Integer attempt;

    @TestVisible
    private SAPTaxSync(Date fromDate, Date toDate, Integer attempt) {
        this.fromDate = fromDate;
        this.toDate = toDate;
        this.attempt = attempt;
    }

    /** Pulls one date range now, e.g. the initial load. Returns the job's Id. */
    public static Id run(Date fromDate, Date toDate) {
        if (fromDate == null || toDate == null || fromDate > toDate) {
            throw new IllegalArgumentException('Give a date range with the from date on or before the to date.');
        }
        return enqueue(new SAPTaxSync(fromDate, toDate, 0), 0);
    }

    /** Starts a run from the last synced date to today, unless inactive or a run is still going. */
    public static void startScheduledRun() {
        SAP_Interface_Setting__mdt setting = SAPCallout.setting(INTERFACE_NAME);
        if (setting == null || !setting.Active__c || isRunning()) {
            return;
        }
        SAP_Sync_State__c state = SAP_Sync_State__c.getInstance(INTERFACE_NAME);
        Date fromDate = state != null && state.Synced_Until__c != null ? state.Synced_Until__c : setting.Initial_From_Date__c;
        Date toDate = Date.today();
        enqueue(new SAPTaxSync(fromDate == null ? toDate : fromDate, toDate, 0), 0);
    }

    private static Boolean isRunning() {
        return [
            SELECT COUNT() FROM AsyncApexJob
            WHERE ApexClass.Name = 'SAPTaxSync' AND JobType = 'Queueable'
                AND Status IN ('Holding', 'Queued', 'Preparing', 'Processing')
        ] > 0;
    }

    /** The request body. */
    @TestVisible
    private static Map<String, Object> request(Date fromDate, Date toDate) {
        return new Map<String, Object>{
            'fromDate' => SAPCallout.format(fromDate),
            'toDate' => SAPCallout.format(toDate)
        };
    }

    public void execute(QueueableContext context) {
        SAP_Interface_Setting__mdt setting = SAPCallout.setting(INTERFACE_NAME);
        SAPCallout.Response response = SAPCallout.send(setting, request(fromDate, toDate), 120000);
        if (!response.isSuccess()) {
            retryOrGiveUp(SAPCallout.retryDelays(setting.Retry_Delays_Minutes__c), response);
            return;
        }

        List<Object> items;
        try {
            items = SAPCallout.items(response.body, LIST_KEY);
        } catch (Exception ex) {
            Integration_Log__c log = response.failureLog(LOG_NAME, 'SAPTaxSync', 'execute',
                'SAP answered, but not with a list of tax conditions: ' + ex.getMessage(), null);
            IntegrationLogUtility.populateError(log, 'Technical Error', log.Error_Message__c, response.body);
            IntegrationLogUtility.insertLogs(new List<Integration_Log__c>{ log });
            return;
        }

        List<SAP_Tax.TaxCondition> conditions = read(items);
        IntegrationLogUtility.insertLogs(failedConditions(SAP_Tax.save(conditions)));

        if (isFullLoad(response.body)) {
            Set<String> keys = new Set<String>();
            for (SAP_Tax.TaxCondition condition : conditions) {
                if (condition != null && condition.key() != null) {
                    keys.add(condition.key());
                }
            }
            SAP_Tax.deactivateMissing(keys);
        }
        markSyncedUntil(toDate);
    }

    private void retryOrGiveUp(List<Integer> delays, SAPCallout.Response response) {
        if (response.mayPass() && attempt < delays.size()) {
            enqueue(new SAPTaxSync(fromDate, toDate, attempt + 1), delays[attempt]);
            return;
        }
        IntegrationLogUtility.insertLogs(new List<Integration_Log__c>{ response.failureLog(LOG_NAME, 'SAPTaxSync', 'execute',
            'SAP did not return tax conditions' + (attempt > 0 ? ' after ' + (attempt + 1) + ' attempts' : '')
                + ' (' + SAPCallout.format(fromDate) + ' to ' + SAPCallout.format(toDate) + '). '
                + 'The next scheduled run asks for this range again.', null) });
    }

    /** The conditions of SAP's list; an entry that is not a JSON object is null and fails on its own. */
    @TestVisible
    private static List<SAP_Tax.TaxCondition> read(List<Object> items) {
        List<SAP_Tax.TaxCondition> conditions = new List<SAP_Tax.TaxCondition>();
        for (Object item : items) {
            conditions.add(item instanceof Map<String, Object> ? SAP_Tax.read((Map<String, Object>) item) : null);
        }
        return conditions;
    }

    /** loadType FULL, in the header or at the top of the answer. */
    @TestVisible
    private static Boolean isFullLoad(String body) {
        Object root = JSON.deserializeUntyped(body);
        if (!(root instanceof Map<String, Object>)) {
            return false;
        }
        for (Map<String, Object> level : new List<Map<String, Object>>{ (Map<String, Object>) root, header((Map<String, Object>) root) }) {
            for (String key : level.keySet()) {
                if (key.equalsIgnoreCase('loadType') && 'FULL'.equalsIgnoreCase(String.valueOf(level.get(key)).trim())) {
                    return true;
                }
            }
        }
        return false;
    }

    private static Map<String, Object> header(Map<String, Object> root) {
        for (String key : root.keySet()) {
            if (key.equalsIgnoreCase('header') && root.get(key) instanceof Map<String, Object>) {
                return (Map<String, Object>) root.get(key);
            }
        }
        return new Map<String, Object>();
    }

    private static List<Integration_Log__c> failedConditions(List<SAP_Tax.ResultItem> results) {
        List<Integration_Log__c> logs = new List<Integration_Log__c>();
        for (SAP_Tax.ResultItem result : results) {
            if (result.success) {
                continue;
            }
            Integration_Log__c log = IntegrationLogUtility.buildLog(LOG_NAME, 'SAPTaxSync', 'save',
                SAPCallout.DIRECTION, result.recordId);
            IntegrationLogUtility.populateError(log, 'Master Data Error', result.label() + ': ' + result.message,
                result.condition == null ? null : JSON.serialize(result.condition.source));
            logs.add(log);
        }
        return logs;
    }

    private static void markSyncedUntil(Date toDate) {
        SAP_Sync_State__c state = SAP_Sync_State__c.getInstance(INTERFACE_NAME);
        if (state == null) {
            state = new SAP_Sync_State__c(Name = INTERFACE_NAME);
        }
        // A manual run over an older range must not move the date back.
        if (state.Synced_Until__c == null || toDate > state.Synced_Until__c) {
            state.Synced_Until__c = toDate;
            upsert state;
        }
    }

    private static Id enqueue(SAPTaxSync job, Integer delayMinutes) {
        if (Test.isRunningTest() && System.isQueueable()) {
            queuedInTest.add(job);
            delaysInTest.add(delayMinutes);
            return null;
        }
        return delayMinutes > 0 ? System.enqueueJob(job, delayMinutes) : System.enqueueJob(job);
    }
}