trigger SpecialDiscountUnitTrigger on Special_Discount_Unit__c (before insert, before update, before delete) {
    // A special discount's units are fixed once it is submitted (BRD SW 03)
    DiscountGovernance.guardSpecialUnits(Trigger.isDelete ? Trigger.old : Trigger.new);
}