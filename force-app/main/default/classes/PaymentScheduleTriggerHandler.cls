public with sharing class PaymentScheduleTriggerHandler {

    /** oldMap is null on insert. */
    public static void setDueDates(List<Payment_Schedule__c> schedules, Map<Id, Payment_Schedule__c> oldMap) {
        List<Payment_Schedule__c> toCalculate = new List<Payment_Schedule__c>();
        Set<Id> installmentIds = new Set<Id>();
        Set<Id> bookingIds = new Set<Id>();

        for (Payment_Schedule__c schedule : schedules) {
            if (oldMap == null || schedule.Grace_Period__c != oldMap.get(schedule.Id).Grace_Period__c) {
                toCalculate.add(schedule);
                installmentIds.add(schedule.Payment_Scheme_Installment__c);
                bookingIds.add(schedule.Opportunity__c);
            }
        }

        if (toCalculate.isEmpty()) {
            return;
        }

        Map<Id, Payment_Scheme_Installment__c> installments = new Map<Id, Payment_Scheme_Installment__c>([
            SELECT Id, Payment_Schedule_Master__r.Completion_Date__c,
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
            Payment_Scheme_Installment__c installment = installments.get(schedule.Payment_Scheme_Installment__c);
            Date completionDate = installment?.Payment_Schedule_Master__r?.Completion_Date__c;
            Decimal window = installment?.Payment_Schedule_Master__r?.Due_Date_Window_Period__c;

            if (completionDate == null || window == null) {
                continue;
            }

            Integer days = toDays(bookings.get(schedule.Opportunity__c)?.Project__r?.Allowed_Days_To_Calculate_Late_Interest__c)
                + toDays(window)
                + toDays(schedule.Grace_Period__c);
            schedule.Due_Date__c = completionDate.addDays(days);
        }
    }

    private static Integer toDays(Decimal value) {
        return value == null ? 0 : value.intValue();
    }
}