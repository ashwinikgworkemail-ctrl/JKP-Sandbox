trigger TriggerOnSAPReceipt on SAP_Receipt__c (after insert, after update) {
    // Insert: a new payment or refund is applied to the payment schedule.
    // Update: a receipt marked Reversed gives back what it applied, and a receipt that only now
    // finds its booking is applied. ReceiptTriggerHandler never applies the same amount twice.
    ReceiptTriggerHandler.updtRcpdAmtOnPymntSchedule(Trigger.new, Trigger.oldMap);
    // The 1st tranche payment is in SAP, so the SPA signing can be scheduled (BRD SW 25.4, SW 26).
    OpportunitySalesFlow.handleSapReceipts(Trigger.new, Trigger.oldMap);
     if (Trigger.isInsert) {
        ReceiptTriggerHandler.sendAcknowledgements(Trigger.new);
    }

}