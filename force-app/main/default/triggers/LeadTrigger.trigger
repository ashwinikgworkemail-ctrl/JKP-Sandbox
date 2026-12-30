trigger LeadTrigger on Lead (before insert, before update, after insert, after update) {  
    if (Trigger.isBefore) {
        LeadTriggerHandler.beforeInsertUpdate( Trigger.new, Trigger.oldMap, Trigger.isInsert, Trigger.isUpdate );
    }

    if (Trigger.isAfter) {
        if (Trigger.isUpdate) {
            // A channel partner lead can only be rejected with a reason
            ApprovalRejectionReason.require(Trigger.new, Trigger.oldMap,
                Lead.CP_Approval_Status__c, new Set<String>{ 'Rejected' });
        }
        LeadTriggerHandler.afterInsertUpdate( Trigger.new, Trigger.oldMap, Trigger.isInsert, Trigger.isUpdate );
    }
}