trigger CommissionConfigTrigger on Commission_Config__c (before insert, before update, before delete, after insert, after update, after undelete) {
    if (Trigger.isAfter && Trigger.isUpdate) {
        // The Commission Setup screen already asks for a comment; this covers the standard Reject screen too
        ApprovalRejectionReason.require(Trigger.new, Trigger.oldMap,
            Commission_Config__c.Status__c, new Set<String>{ 'Rejected' });
    }
    CommissionTriggerHandler.configs(Trigger.operationType, Trigger.new, Trigger.oldMap);
}