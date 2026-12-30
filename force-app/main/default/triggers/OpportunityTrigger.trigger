trigger OpportunityTrigger on Opportunity (before insert, before update, after insert, after update) {
    // A booking on a unit takes the unit's DLP dates - the unit is where they are kept.
    if (Trigger.isBefore) {
        UnitDlpSync.beforeBookingSave(Trigger.new, Trigger.oldMap);
        // A booking without an Email takes its customer's (Generate Cost Sheet needs one).
        OpportunityTriggerHandler.defaultEmailFromAccount(Trigger.new);
    }
    if (Trigger.isBefore && Trigger.isUpdate) {
        // A deposit extension decided by its approval process: due date + 7 days, or revoked (SW 14).
        OpportunityDepositStage.beforeOpportunityUpdate(Trigger.new, Trigger.oldMap);
        OpportunityTriggerHandler.handleBeforeUpdate(Trigger.new,Trigger.oldMap );
        
    }
    // A payout event on a sale is a date being filled in, so the commission is worked out
    // after the save, when the dates are settled. This runs on insert as well, because a sale
    // can be created with its SPA date already on it.
    if(Trigger.isAfter && Trigger.isInsert) {
        OpportunityTriggerHandler.handleAfterInsert(Trigger.new);
    }
    // The customer (Account) is the booking's primary applicant from the start.
    if (Trigger.isAfter && (Trigger.isInsert || Trigger.isUpdate)) {
        OpportunityTriggerHandler.createPrimaryApplicant(Trigger.new, Trigger.oldMap);
    }
    if (Trigger.isAfter && (Trigger.isInsert || Trigger.isUpdate)) {
        CommissionEngine.onOpportunityChange(Trigger.new, Trigger.oldMap);
    }
    // Re-assigning cases and tasks compares the CS Member against its previous value, so it can
    // only run on an update. On an insert there is no previous value and Trigger.oldMap is null.
    if (Trigger.isAfter && Trigger.isUpdate) {
        Opportunity_Handler.handleAfterUpdate(Trigger.new,Trigger.oldMap );
        // Opportunity sales lane: the tasks a stage change or the SAP Sales Order number raises.
        OpportunitySalesFlow.handleOpportunityAfterUpdate(Trigger.new, Trigger.oldMap);
        // A revoked offer letter releases the unit and the collection account; an approved extension is announced.
        OpportunityDepositStage.afterOpportunityUpdate(Trigger.new, Trigger.oldMap);
    }
    // A booking saved on a unit that some cancellation is waiting on is the ONLY thing that can
    // move that cancellation's resale settlement gate. Checking here is what releases the refund
    // on the day the new buyer qualifies rather than overnight (BRD SOC 11.9).
    if (Trigger.isAfter && (Trigger.isInsert || Trigger.isUpdate)) {
        SaleOrderCancellationGate.bookingsChanged(Trigger.new);
    }
}