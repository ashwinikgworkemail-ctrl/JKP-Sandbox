trigger SpecialDiscountTrigger on Special_Discount__c (before insert, before update, after update) {
    // Financial Controller approval of project special discounts (BRD SW 03)
    if (Trigger.isBefore) {
        DiscountGovernance.beforeSpecial(Trigger.new, Trigger.oldMap);
    } else {
        DiscountGovernance.afterSpecial(Trigger.new, Trigger.oldMap);
    }
}