/**
 * Runs the SAP inventory pull on a schedule, e.g. daily at 01:00:
 *   System.schedule('SAP Inventory Sync', '0 0 1 * * ?', new SAPInventorySyncSchedule());
 * The work is done by SAPInventorySync. A queueable cannot also be schedulable, which is why this class is separate.
 */
public without sharing class SAPInventorySyncSchedule implements Schedulable {
    public void execute(SchedulableContext context) {
        SAPInventorySync.startScheduledRun();
    }
}