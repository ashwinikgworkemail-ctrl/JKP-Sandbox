trigger ReceiptLogTrigger on Receipt_Log__c (before insert, after insert) {
    if (Trigger.isBefore) {
        // The booking's unit, whose SAP Material Code the receipt shows (BRD SW 12.5)
        OpportunityDepositStage.tagReceiptUnits(Trigger.new);
        // The account it was paid into, and a variance note where a deposit receipt is not the
        // amount still outstanding (BRD SW 12.5, 12.7).
        OpportunityDepositStage.beforeReceiptsInserted(Trigger.new);
    } else {
        // Every customer receipt on a booking raises a Finance confirmation task (BRD SW 16, SW 25).
        OpportunitySalesFlow.handleReceiptsInserted(Trigger.new);
        // A deposit now paid in full needs no overdue follow-up (BRD SW 12, 13).
        OpportunityDepositStage.afterReceiptsInserted(Trigger.new);
    }
}