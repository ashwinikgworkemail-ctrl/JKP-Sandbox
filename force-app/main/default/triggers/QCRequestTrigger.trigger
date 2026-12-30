trigger QCRequestTrigger on QC_Request__c (before insert,before update,after update) {
     if (Trigger.isBefore) {
        // if (Trigger.isInsert) {
        //     QCRequestTriggerHandler.handleBeforeInsert(Trigger.new);
        // }
        if (Trigger.isUpdate) {
            QCRequestTriggerHandler.handleBeforeUpdate(Trigger.new,Trigger.oldMap );
            QCRequestTriggerHandler.UpdateDate(Trigger.new,Trigger.oldMap);
         }
    }
    if (Trigger.isAfter) {
        if (Trigger.isInsert) {
            QCRequestTriggerHandler.shareRecords(Trigger.new, null);
        }
        if (Trigger.isUpdate) {
            QCRequestTriggerHandler.handleAfterUpdate(Trigger.new, Trigger.oldMap);
            QCRequestTriggerHandler.shareRecords(Trigger.new, Trigger.oldMap);
            QCRequestTriggerHandler.shareOpportunityWithEngineer(Trigger.new, Trigger.oldMap);
            QCRequestTriggerHandler.notifyInspectionEngineers(Trigger.new, Trigger.oldMap);
        }
    }
}