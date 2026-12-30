/**
 * Keeps the bookings' installments in step with their milestone (Payment_Schedule_Master__c).
 *
 * A milestone's completion date is filled by SAP (Project Milestone API) or by hand. As soon as it is
 * filled or changes, every installment (Payment_Schedule__c) of that milestone gets:
 *  - Milestone Completion Date: the milestone's completion date;
 *  - Demand Date (Pay_Date__c): when the installment is demanded. For a special payment plan it is
 *    the date given on the plan's installment, when one was given; otherwise the milestone's
 *    completion date. Pre-intimation and demand letters work from it;
 *  - Due Date: the demand date plus the milestone's Due Date Window Period (the demand window).
 */
public with sharing class PaymentScheduleMasterTriggerHandler {

    public static void handleAfterUpdate(Map<Id, SObject> newRecords, Map<Id, SObject> oldRecords) {
        Map<Id, Payment_Schedule_Master__c> newMap = (Map<Id, Payment_Schedule_Master__c>) newRecords;
        Map<Id, Payment_Schedule_Master__c> oldMap = (Map<Id, Payment_Schedule_Master__c>) oldRecords;

        Set<Id> changedMasterIds = new Set<Id>();
        for (Id masterId : newMap.keySet()) {
            Payment_Schedule_Master__c changed = newMap.get(masterId);
            Payment_Schedule_Master__c before = oldMap.get(masterId);
            if (changed.Completion_Date__c != null && (changed.Completion_Date__c != before.Completion_Date__c
                    || changed.Due_Date_Window_Period__c != before.Due_Date_Window_Period__c)) {
                changedMasterIds.add(masterId);
            }
        }

        if (!changedMasterIds.isEmpty()) {
            updateSchedules(changedMasterIds, newMap);
        }
    }

    /**
     * Sets an installment's milestone date, demand date and due date (see the class comment).
     * ownDemandDate is the demand date given on a special plan's installment, or null.
     * Returns whether anything changed.
     */
    public static Boolean applyMilestoneDate(Payment_Schedule__c schedule, Date ownDemandDate, Payment_Schedule_Master__c master) {
        Date milestoneDate = master == null ? null : master.Completion_Date__c;
        Date demandDate = demandDateOf(ownDemandDate, master);
        Date dueDate = dueDateOf(demandDate, master);

        Boolean changed = schedule.Milestone_Completion_Date__c != milestoneDate || schedule.Pay_Date__c != demandDate
            || schedule.Due_Date__c != dueDate;
        schedule.Milestone_Completion_Date__c = milestoneDate;
        schedule.Pay_Date__c = demandDate;
        schedule.Due_Date__c = dueDate;
        return changed;
    }

    /** The demand date: the one given on a special plan's installment, else the milestone's completion date. */
    public static Date demandDateOf(Date ownDemandDate, Payment_Schedule_Master__c master) {
        return ownDemandDate != null ? ownDemandDate : (master == null ? null : master.Completion_Date__c);
    }

    /** The due date: the demand date plus the milestone's demand window (Due Date Window Period); blank while either is unknown. */
    public static Date dueDateOf(Date demandDate, Payment_Schedule_Master__c master) {
        Decimal window = master == null ? null : master.Due_Date_Window_Period__c;
        return demandDate != null && window != null ? demandDate.addDays(window.intValue()) : null;
    }

    private static void updateSchedules(Set<Id> masterIds, Map<Id, Payment_Schedule_Master__c> masterMap) {
        List<Payment_Schedule__c> dates = new List<Payment_Schedule__c>();
        Set<Id> bookings = new Set<Id>();

        for (Payment_Schedule__c schedule : [
            SELECT Id, Opportunity__c, Due_Date__c, Pay_Date__c, Milestone_Completion_Date__c,
                Opportunity__r.Project__r.Allowed_Days_To_Calculate_Late_Interest__c, Grace_Period__c,
                Payment_Scheme_Installment__r.Payment_Schedule_Master__c,
                Payment_Scheme_Installment__r.Milestone_Completion_Date__c
            FROM Payment_Schedule__c
            WHERE Payment_Scheme_Installment__r.Payment_Schedule_Master__c IN :masterIds
        ]) {
            Payment_Schedule_Master__c master = masterMap.get(schedule.Payment_Scheme_Installment__r.Payment_Schedule_Master__c);

            // Keep the stored values, to update only the records that really change.
            Date oldMilestoneDate = schedule.Milestone_Completion_Date__c;
            Date oldDemandDate = schedule.Pay_Date__c;
            Date oldDueDate = schedule.Due_Date__c;

            applyMilestoneDate(schedule, schedule.Payment_Scheme_Installment__r.Milestone_Completion_Date__c, master);
            applyExtraDays(schedule, master);

            if (schedule.Milestone_Completion_Date__c != oldMilestoneDate
                || schedule.Pay_Date__c != oldDemandDate
                || schedule.Due_Date__c != oldDueDate) {
                // Only the dates are written (the booking, a master-detail, cannot be).
                dates.add(new Payment_Schedule__c(Id = schedule.Id, Milestone_Completion_Date__c = schedule.Milestone_Completion_Date__c,
                    Pay_Date__c = schedule.Pay_Date__c, Due_Date__c = schedule.Due_Date__c));
                bookings.add(schedule.Opportunity__c);
            }
        }

        if (!dates.isEmpty()) {
            update dates;
            // A moved demand date can move an installment across a tax change date (BookingTaxRateService).
            BookingTaxRateService.recalcInstallments(bookings);
        }
    }

     private static void applyExtraDays(Payment_Schedule__c schedule, Payment_Schedule_Master__c master) {
        if (master.Completion_Date__c == null || master.Due_Date_Window_Period__c == null) {
            return;
        }
                Integer days = toDays(schedule.Opportunity__r?.Project__r?.Allowed_Days_To_Calculate_Late_Interest__c)
            + toDays(master.Due_Date_Window_Period__c)
            + toDays(schedule.Grace_Period__c);
        schedule.Due_Date__c = master.Completion_Date__c.addDays(days);
    }

    private static Integer toDays(Decimal value) {
        return value == null ? 0 : value.intValue();
    }
}