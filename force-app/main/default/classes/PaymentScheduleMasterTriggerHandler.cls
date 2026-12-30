/**
 * Keeps the bookings' installments in step with their milestone (Payment_Schedule_Master__c).
 *
 * A milestone's completion date is filled by SAP (Project Milestone API) or by hand. As soon as it is
 * filled or changes, every installment (Payment_Schedule__c) of that milestone gets:
 *  - Milestone Completion Date: the milestone's completion date;
 *  - Agreed Date: the date given on a special plan's installment, blank on a standard plan;
 *  - Due Date: the agreed date, or else the completion date, plus the milestone's Due Date Window Period (the demand window), the
 *    project's Allowed Days To Calculate Late Interest and the installment's Grace Period.
 * The Demand Date (Pay_Date__c) is not set here: it is filled when the calling letter is sent
 * (PaymentScheduleTriggerHandler.setDemandDates).
 * A special plan's installment has its own agreed date, so it is kept in step even while the milestone
 * has no completion date.
 * An installment named on a special plan may have no milestone at all; it then has no window either, and is due
 * after the project's allowed days and its grace period, as a customization is.
 */
public with sharing class PaymentScheduleMasterTriggerHandler {

    public static void handleAfterUpdate(Map<Id, SObject> newRecords, Map<Id, SObject> oldRecords) {
        Map<Id, Payment_Schedule_Master__c> newMap = (Map<Id, Payment_Schedule_Master__c>) newRecords;
        Map<Id, Payment_Schedule_Master__c> oldMap = (Map<Id, Payment_Schedule_Master__c>) oldRecords;

        Set<Id> changedMasterIds = new Set<Id>();
        for (Id masterId : newMap.keySet()) {
            Payment_Schedule_Master__c changed = newMap.get(masterId);
            Payment_Schedule_Master__c before = oldMap.get(masterId);
            if (changed.Completion_Date__c != before.Completion_Date__c
                    || changed.Due_Date_Window_Period__c != before.Due_Date_Window_Period__c) {
                changedMasterIds.add(masterId);
            }
        }

        if (!changedMasterIds.isEmpty()) {
            updateSchedules(changedMasterIds, newMap);
        }
    }

    /**
     * Sets an installment's milestone date, agreed date and due date (see the class comment).
     * agreedDate is the date given on a special plan's installment, or null.
     * Returns whether anything changed.
     */
    public static Boolean applyMilestoneDate(Payment_Schedule__c schedule, Date agreedDate, Payment_Schedule_Master__c master) {
        Date milestoneDate = master == null ? null : master.Completion_Date__c;
        Date dueDate = dueDateOf(baseDateOf(agreedDate, master), master);

        Boolean changed = schedule.Milestone_Completion_Date__c != milestoneDate
            || schedule.Agreed_Date__c != agreedDate
            || schedule.Due_Date__c != dueDate;
        schedule.Milestone_Completion_Date__c = milestoneDate;
        schedule.Agreed_Date__c = agreedDate;
        schedule.Due_Date__c = dueDate;
        return changed;
    }

    /** The date the due date counts from and the calling letter can go on: the one agreed on a special plan's installment, else the milestone's completion date. */
    public static Date baseDateOf(Date agreedDate, Payment_Schedule_Master__c master) {
        return agreedDate != null ? agreedDate : (master == null ? null : master.Completion_Date__c);
    }

    /** The due date: the agreed or completion date plus the milestone's demand window (Due Date Window Period); no window
     * without a milestone. Blank while the date, or a milestone's window, is unknown. */
    public static Date dueDateOf(Date baseDate, Payment_Schedule_Master__c master) {
        Decimal window = master == null ? 0 : master.Due_Date_Window_Period__c;
        return baseDate != null && window != null ? baseDate.addDays(window.intValue()) : null;
    }

    /** The due date with the project's allowed days and the installment's grace period added to the window. */
    public static Date dueDateOf(Date baseDate, Payment_Schedule_Master__c master, Decimal allowedDays, Decimal graceDays) {
        Date dueDate = dueDateOf(baseDate, master);
        return dueDate == null ? null : dueDate.addDays(toDays(allowedDays) + toDays(graceDays));
    }

    private static void updateSchedules(Set<Id> masterIds, Map<Id, Payment_Schedule_Master__c> masterMap) {
        List<Payment_Schedule__c> dates = new List<Payment_Schedule__c>();
        Set<Id> bookings = new Set<Id>();

        for (Payment_Schedule__c schedule : [
            SELECT Id, Opportunity__c, Due_Date__c, Agreed_Date__c, Milestone_Completion_Date__c,
                Opportunity__r.Project__r.Allowed_Days_To_Calculate_Late_Interest__c, Grace_Period__c,
                Payment_Scheme_Installment__r.Payment_Schedule_Master__c,
                Payment_Scheme_Installment__r.Milestone_Completion_Date__c
            FROM Payment_Schedule__c
            WHERE Payment_Scheme_Installment__r.Payment_Schedule_Master__c IN :masterIds
        ]) {
            Payment_Schedule_Master__c master = masterMap.get(schedule.Payment_Scheme_Installment__r.Payment_Schedule_Master__c);

            Date agreedDate = schedule.Payment_Scheme_Installment__r.Milestone_Completion_Date__c;
            // Without a completion date only a special plan's installment has a date to work from.
            if (master.Completion_Date__c == null && agreedDate == null) {
                continue;
            }

            // Keep the stored values, to update only the records that really change.
            Date oldMilestoneDate = schedule.Milestone_Completion_Date__c;
            Date oldDueDate = schedule.Due_Date__c;
            Date oldAgreedDate = schedule.Agreed_Date__c;

            applyMilestoneDate(schedule, agreedDate, master);
            schedule.Due_Date__c = dueDateOf(baseDateOf(agreedDate, master), master,
                schedule.Opportunity__r?.Project__r?.Allowed_Days_To_Calculate_Late_Interest__c, schedule.Grace_Period__c);

            if (schedule.Milestone_Completion_Date__c != oldMilestoneDate
                || schedule.Agreed_Date__c != oldAgreedDate
                || schedule.Due_Date__c != oldDueDate) {
                // Only the dates are written (the booking, a master-detail, cannot be).
                dates.add(new Payment_Schedule__c(Id = schedule.Id, Milestone_Completion_Date__c = schedule.Milestone_Completion_Date__c,
                    Agreed_Date__c = schedule.Agreed_Date__c, Due_Date__c = schedule.Due_Date__c));
                bookings.add(schedule.Opportunity__c);
            }
        }

        if (!dates.isEmpty()) {
            update dates;
            // A moved date can move an installment across a tax change date (BookingTaxRateService).
            BookingTaxRateService.recalcInstallments(bookings);
        }
    }

    private static Integer toDays(Decimal value) {
        return value == null ? 0 : value.intValue();
    }
}