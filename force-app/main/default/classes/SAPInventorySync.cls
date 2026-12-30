/**
 * Pulls SAP material masters (units and car parks) changed within a date range and saves them
 * through SAP_Inventory.
 *
 *  Daily:    System.schedule('SAP Inventory Sync', '0 0 1 * * ?', new SAPInventorySyncSchedule());
 *  Initial transfer of the existing inventory, once:
 *            SAPInventorySync.run(Date.newInstance(2000, 1, 1), Date.today());
 *
 * The request: {"fromDate": "01.12.2026", "toDate": "07.12.2026"} as the JSON body.
 * The answer:  {"materialMasters": [ ... ]}, every material of the range at once (see SAP_Inventory
 *              for a material's fields).
 *
 * How a run works
 *  - The scheduled run asks SAP for everything changed from the last date that synced completely
 *    (SAP_Sync_State__c "Inventory") to today. That last day is asked for again, because changes made
 *    later that day would otherwise be missed; saving a material twice does no harm. The very first
 *    run starts at the setting's Initial From Date.
 *  - SAP sends the whole range in one answer. It is saved Records Per Transaction at a time, each
 *    part in its own queueable that then queues the rest, so a large answer stays within the limits.
 *  - The synced-until date moves on once every part is saved. If SAP cannot be reached after the
 *    retries set in Retry Delays (Minutes), the run stops and the next one asks for the same range.
 *  - Integration_Log__c gets failures only: a call SAP did not answer, and each material that could
 *    not be saved.
 *
 * SAP_Interface_Setting__mdt "Inventory" holds where to call (Named Credential, path), the records
 * per transaction and the retries. Nothing runs on schedule while that record is inactive. All of it
 * is changed in Setup, without a deploy. The call, retries and failure logs go through SAPCallout.
 */
public without sharing class SAPInventorySync implements Queueable, Database.AllowsCallouts {

    public static final String INTERFACE_NAME = 'Inventory';
    private static final String LOG_NAME = 'SAP Inventory Sync';
    private static final String LIST_KEY = 'materialMasters';
    private static final Integer DEFAULT_RECORDS_PER_TRANSACTION = 500;

    // A test cannot chain queueables, so there the next job is kept here instead of being queued.
    @TestVisible private static List<SAPInventorySync> queuedInTest = new List<SAPInventorySync>();
    @TestVisible private static List<Integer> delaysInTest = new List<Integer>();

    @TestVisible private final Date fromDate;
    @TestVisible private final Date toDate;
    @TestVisible private final Integer attempt;
    /** The materials of SAP's answer still to save; null until SAP has been called. */
    @TestVisible private final List<Object> remaining;

    @TestVisible
    private SAPInventorySync(Date fromDate, Date toDate, Integer attempt, List<Object> remaining) {
        this.fromDate = fromDate;
        this.toDate = toDate;
        this.attempt = attempt;
        this.remaining = remaining;
    }

    /** Pulls one date range now, e.g. the initial transfer. Returns the first job's Id. */
    public static Id run(Date fromDate, Date toDate) {
        if (fromDate == null || toDate == null || fromDate > toDate) {
            throw new IllegalArgumentException('Give a date range with the from date on or before the to date.');
        }
        return enqueue(new SAPInventorySync(fromDate, toDate, 0, null), 0);
    }

    // ---------------------------------------------------------------------------------------------
    // The scheduled run (SAPInventorySyncSchedule): the range not yet synced
    // ---------------------------------------------------------------------------------------------

    /** Starts a run from the last synced date to today, unless inactive or a run is still going. */
    public static void startScheduledRun() {
        SAP_Interface_Setting__mdt setting = setting();
        if (setting == null || !setting.Active__c || isRunning()) {
            return;
        }
        SAP_Sync_State__c state = SAP_Sync_State__c.getInstance(INTERFACE_NAME);
        Date fromDate = state != null && state.Synced_Until__c != null ? state.Synced_Until__c : setting.Initial_From_Date__c;
        Date toDate = Date.today();
        enqueue(new SAPInventorySync(fromDate == null ? toDate : fromDate, toDate, 0, null), 0);
    }

    /** A run still going: a second one would only repeat its work. */
    private static Boolean isRunning() {
        return [
            SELECT COUNT() FROM AsyncApexJob
            WHERE ApexClass.Name = 'SAPInventorySync' AND JobType = 'Queueable'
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

    // ---------------------------------------------------------------------------------------------
    // Queueable: the call to SAP, then one part of its answer
    // ---------------------------------------------------------------------------------------------

    public void execute(QueueableContext context) {
        SAP_Interface_Setting__mdt setting = setting();
        List<Object> materials = remaining;
        if (materials == null) {
            SAPCallout.Response response = SAPCallout.send(setting, request(fromDate, toDate), 120000);
            if (!response.isSuccess()) {
                retryOrGiveUp(SAPCallout.retryDelays(setting.Retry_Delays_Minutes__c), response);
                return;
            }
            try {
                materials = SAPCallout.items(response.body, LIST_KEY);
            } catch (Exception ex) {
                Integration_Log__c log = response.failureLog(LOG_NAME, 'SAPInventorySync', 'execute',
                    'SAP answered, but not with a list of material masters: ' + ex.getMessage(), null);
                IntegrationLogUtility.populateError(log, 'Technical Error', log.Error_Message__c, response.body);
                IntegrationLogUtility.insertLogs(new List<Integration_Log__c>{ log });
                return;
            }
        }

        Integer size = recordsPerTransaction(setting);
        IntegrationLogUtility.insertLogs(failedMaterials(SAP_Inventory.saveMaterialMasters(read(SAPCallout.slice(materials, 0, size)))));

        if (materials.size() > size) {
            enqueue(new SAPInventorySync(fromDate, toDate, 0, SAPCallout.slice(materials, size, materials.size())), 0);
        } else {
            markSyncedUntil(toDate);
        }
    }

    /** Calls again while retries are left (SAPCallout.Response.mayPass), else logs the failure. */
    private void retryOrGiveUp(List<Integer> delays, SAPCallout.Response response) {
        if (response.mayPass() && attempt < delays.size()) {
            enqueue(new SAPInventorySync(fromDate, toDate, attempt + 1, null), delays[attempt]);
            return;
        }
        IntegrationLogUtility.insertLogs(new List<Integration_Log__c>{ response.failureLog(LOG_NAME, 'SAPInventorySync', 'execute',
            'SAP did not return material masters' + (attempt > 0 ? ' after ' + (attempt + 1) + ' attempts' : '')
                + ' (' + SAPCallout.format(fromDate) + ' to ' + SAPCallout.format(toDate) + '). '
                + 'The next scheduled run asks for this range again.', null) });
    }

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    /** The material masters in part of SAP's list. An entry that is not a JSON object fails on its own. */
    @TestVisible
    private static List<SAP_Inventory.MaterialMaster> read(List<Object> items) {
        List<SAP_Inventory.MaterialMaster> materials = new List<SAP_Inventory.MaterialMaster>();
        for (Object item : items) {
            materials.add(item instanceof Map<String, Object> ? SAP_Inventory.read((Map<String, Object>) item) : null);
        }
        return materials;
    }

    // Logs are built and inserted through IntegrationLogUtility, failures only.

    private static List<Integration_Log__c> failedMaterials(List<SAP_Inventory.ResultItem> results) {
        List<Integration_Log__c> logs = new List<Integration_Log__c>();
        for (SAP_Inventory.ResultItem result : results) {
            if (result.success) {
                continue;
            }
            Integration_Log__c log = IntegrationLogUtility.buildLog(LOG_NAME, 'SAPInventorySync', 'saveMaterialMasters',
                SAPCallout.DIRECTION, result.recordId);
            IntegrationLogUtility.populateError(log, 'Master Data Error',
                (result.materialCode() == null ? '(no materialCode)' : result.materialCode()) + ': ' + result.message,
                result.material == null ? null : JSON.serialize(result.material.source));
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

    private static Id enqueue(SAPInventorySync job, Integer delayMinutes) {
        if (Test.isRunningTest() && System.isQueueable()) {
            queuedInTest.add(job);
            delaysInTest.add(delayMinutes);
            return null;
        }
        return delayMinutes > 0 ? System.enqueueJob(job, delayMinutes) : System.enqueueJob(job);
    }

    private static SAP_Interface_Setting__mdt setting() {
        return SAPCallout.setting(INTERFACE_NAME);
    }

    private static Integer recordsPerTransaction(SAP_Interface_Setting__mdt setting) {
        Integer size = setting.Page_Size__c == null ? DEFAULT_RECORDS_PER_TRANSACTION : setting.Page_Size__c.intValue();
        return Math.min(2000, Math.max(1, size));
    }
}