trigger DiscountMasterTrigger on Discount_Master__c (before insert, before update, after update) {
    // FC approval before activation, one active flow per project (BRD SW 03)
    if (Trigger.isBefore) {
        DiscountGovernance.beforeMaster(Trigger.new, Trigger.oldMap);
    } else {
        DiscountGovernance.afterMaster(Trigger.new, Trigger.oldMap);
    }
}