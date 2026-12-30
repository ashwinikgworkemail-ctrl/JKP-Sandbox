trigger ProjectTrigger on Project__c (after insert, after update) {
    if (Trigger.isAfter && Trigger.isInsert) {
        ProjectTriggerHandler.handleAfterInsert(Trigger.new);
    }
     if (Trigger.isAfter && Trigger.isUpdate) {
        ProjectTriggerHandler.handleAfterUpdate(Trigger.new, Trigger.oldMap);
    }

}