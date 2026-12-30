trigger PaymentScheduleTrigger on Payment_Schedule__c (before insert, before update) {
    PaymentScheduleTriggerHandler.setDueDates(Trigger.new, (Map<Id, Payment_Schedule__c>) Trigger.oldMap);
}