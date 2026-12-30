/**
 * Runs the SAP tax pull on a schedule, e.g. daily at 02:00:
 *   System.schedule('SAP Tax Sync', '0 0 2 * * ?', new SAPTaxSyncSchedule());
 * The work is done by SAPTaxSync. A queueable cannot also be schedulable, which is why this class is separate.
 */
public without sharing class SAPTaxSyncSchedule implements Schedulable {
    public void execute(SchedulableContext context) {
        SAPTaxSync.startScheduledRun();
    }
}