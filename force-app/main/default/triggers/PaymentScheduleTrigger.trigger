trigger PaymentScheduleTrigger on Payment_Schedule__c (before insert, before update, after insert) {
    if (Trigger.isBefore) {
        PaymentScheduleTriggerHandler.setDueDates(Trigger.new, (Map<Id, Payment_Schedule__c>) Trigger.oldMap);
        PaymentScheduleTriggerHandler.setDemandDates(Trigger.new, (Map<Id, Payment_Schedule__c>) Trigger.oldMap);
    } else {
        PaymentScheduleTriggerHandler.applyWaitingReceipts(Trigger.new);
    }
}