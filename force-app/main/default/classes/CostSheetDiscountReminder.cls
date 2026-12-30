/**
 * D-35 (BRD SW 05.8a): an aged, un-actioned discount request reminds the approver holding it. Run daily:
 *   System.schedule('Discount approval reminders', '0 0 9 * * ?', new CostSheetDiscountReminder());
 * Requests waiting CostSheetDiscount.REMINDER_AFTER_DAYS days or more are reminded every run (aging bands: OP-16).
 */
public without sharing class CostSheetDiscountReminder implements Schedulable {
    public void execute(SchedulableContext context) {
        CostSheetDiscount.remindAgedApprovers();
    }
}