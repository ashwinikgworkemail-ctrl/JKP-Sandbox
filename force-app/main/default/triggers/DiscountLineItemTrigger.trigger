trigger DiscountLineItemTrigger on Discount_LineItem__c (before insert, before update, before delete) {
    // Changing a slab of an approved discount flow sends it back for approval (BRD SW 03)
    DiscountGovernance.slabsChanged(Trigger.isDelete ? Trigger.old : Trigger.new);
}