/**
 * Starts the daily pull of SAP payment lines (SAPReceiptSync), unless the "Payments" setting is
 * inactive or a run is still going.
 *   System.schedule('SAP Payment Sync', '0 0 2 * * ?', new SAPReceiptSyncSchedule());
 */
public without sharing class SAPReceiptSyncSchedule implements Schedulable {
    public void execute(SchedulableContext context) {
        SAPReceiptSync.startScheduledRun();
    }
}