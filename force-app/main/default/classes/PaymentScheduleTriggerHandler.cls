public with sharing class PaymentScheduleTriggerHandler {

    public static final String INSTALLMENT = 'Installment';
    public static final String CUSTOMIZATION = 'Customization';

    /** Whether the tranche is a customization; anything else, a blank type included, is an installment of the plan. */
    public static Boolean isCustomization(Payment_Schedule__c schedule) {
        return schedule.Schedule_Type__c == CUSTOMIZATION;
    }

    /**
     * Due dates (PaymentScheduleMasterTriggerHandler.dueDateOf). A customization tranche counts from its own Agreed
     * Date, with no window; an installment from its special plan's agreed date or its milestone's completion date.
     * oldMap is null on insert.
     */
    public static void setDueDates(List<Payment_Schedule__c> schedules, Map<Id, Payment_Schedule__c> oldMap) {
        List<Payment_Schedule__c> toCalculate = new List<Payment_Schedule__c>();
        Set<Id> installmentIds = new Set<Id>();
        Set<Id> bookingIds = new Set<Id>();

        for (Payment_Schedule__c schedule : schedules) {
            Payment_Schedule__c before = oldMap?.get(schedule.Id);
            if (before == null || schedule.Grace_Period__c != before.Grace_Period__c
                    || schedule.Schedule_Type__c != before.Schedule_Type__c
                    || (isCustomization(schedule) && schedule.Agreed_Date__c != before.Agreed_Date__c)) {
                toCalculate.add(schedule);
                installmentIds.add(schedule.Payment_Scheme_Installment__c);
                bookingIds.add(schedule.Opportunity__c);
            }
        }

        if (toCalculate.isEmpty()) {
            return;
        }

        Map<Id, Payment_Scheme_Installment__c> installments = new Map<Id, Payment_Scheme_Installment__c>([
            SELECT Id, Milestone_Completion_Date__c, Payment_Schedule_Master__r.Completion_Date__c,
                Payment_Schedule_Master__r.Due_Date_Window_Period__c
            FROM Payment_Scheme_Installment__c
            WHERE Id IN :installmentIds
        ]);
        Map<Id, Opportunity> bookings = new Map<Id, Opportunity>([
            SELECT Id, Project__r.Allowed_Days_To_Calculate_Late_Interest__c
            FROM Opportunity
            WHERE Id IN :bookingIds
        ]);

        for (Payment_Schedule__c schedule : toCalculate) {
            Decimal allowedDays = bookings.get(schedule.Opportunity__c)?.Project__r?.Allowed_Days_To_Calculate_Late_Interest__c;
            if (isCustomization(schedule)) {
                schedule.Due_Date__c = PaymentScheduleMasterTriggerHandler.dueDateOf(schedule.Agreed_Date__c,
                    null, allowedDays, schedule.Grace_Period__c);
                continue;
            }
            Payment_Scheme_Installment__c installment = installments.get(schedule.Payment_Scheme_Installment__c);
            Payment_Schedule_Master__c master = installment?.Payment_Schedule_Master__r;
            // From a special plan's agreed date, else the milestone's completion date.
            Date dueDate = PaymentScheduleMasterTriggerHandler.dueDateOf(
                PaymentScheduleMasterTriggerHandler.baseDateOf(installment?.Milestone_Completion_Date__c, master),
                master,
                allowedDays,
                schedule.Grace_Period__c);

            if (dueDate != null) {
                schedule.Due_Date__c = dueDate;
            }
        }
    }

    /** A tranche is demanded when its calling letter is sent: its Demand Date is the day the letter went, on every plan. */
    public static void setDemandDates(List<Payment_Schedule__c> schedules, Map<Id, Payment_Schedule__c> oldMap) {
        for (Payment_Schedule__c schedule : schedules) {
            if (schedule.Demand_Letter_Sent_Date__c != null
                    && schedule.Demand_Letter_Sent_Date__c != oldMap?.get(schedule.Id)?.Demand_Letter_Sent_Date__c) {
                schedule.Pay_Date__c = schedule.Demand_Letter_Sent_Date__c;
            }
        }
    }

    /** SAP can send a CUSTOMIZ receipt before the customization is on the booking: it pays the tranche once it is added. */
    public static void applyWaitingReceipts(List<Payment_Schedule__c> schedules) {
        Set<Id> bookingIds = new Set<Id>();
        for (Payment_Schedule__c schedule : schedules) {
            if (isCustomization(schedule)) {
                bookingIds.add(schedule.Opportunity__c);
            }
        }
        if (!bookingIds.isEmpty()) {
            ReceiptTriggerHandler.applyCustomizationReceipts(bookingIds);
        }
    }
}