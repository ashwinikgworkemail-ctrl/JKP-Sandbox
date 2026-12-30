trigger AccountTrigger on Account (after insert, after update) {
    if (Trigger.isAfter && Trigger.isInsert) {
        AccountTriggerHandler.handleAfterInsert(Trigger.new);
    }
    if (Trigger.isAfter && Trigger.isUpdate) {
        // A channel partner registration can only be rejected with a reason
        ApprovalRejectionReason.require(Trigger.new, Trigger.oldMap,
            Account.Onboarding_Status__c, new Set<String>{ 'Rejected' });
    }
}