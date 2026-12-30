trigger PaymentScheduleMasterTrigger on Payment_Schedule_Master__c (after update) {
    PaymentScheduleMasterTriggerHandler.handleAfterUpdate(Trigger.newMap, Trigger.oldMap);
}