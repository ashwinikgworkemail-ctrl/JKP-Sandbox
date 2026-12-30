trigger SpecialDiscountUnitTrigger on Special_Discount_Unit__c (before insert, before update, before delete, after insert, after update) {
    // A special discount's units are fixed once it is submitted, and a unit is in only one at a time (BRD SW 03)
    if (Trigger.isBefore) {
        DiscountGovernance.guardSpecialUnits(Trigger.isDelete ? Trigger.old : Trigger.new);
    } else {
        DiscountGovernance.refuseSecondSpecial(Trigger.new);
    }
}