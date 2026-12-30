trigger CostSheetTrigger on Cost_Sheet__c (before update, after update) {
    // Discount approval levels, L2 / L3 counter-amounts and outcome notices (BRD SW 04, SW 05)
    if (Trigger.isBefore) {
        CostSheetDiscount.beforeUpdate(Trigger.new, Trigger.oldMap);
        // A finalised cost sheet is read-only (BRD SW 09.5)
        FinaliseCostSheetController.guardFinalised(Trigger.new, Trigger.oldMap);
    } else {
        CostSheetDiscount.afterUpdate(Trigger.new, Trigger.oldMap);
    }
}