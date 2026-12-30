trigger TaskTrigger on Task (before update, after insert, after update) {

    // BEFORE UPDATE: Block manual closure bypass (Verify Docs & Proof tasks)
    if (Trigger.isBefore && Trigger.isUpdate) {
        Case_DeedOfAssignment.validateManualTaskClosure(Trigger.new, Trigger.oldMap);
        Case_AddingCoPurchaser.validateManualTaskClosure(Trigger.new, Trigger.oldMap);
        Case_OtherAddendum.validateManualTaskClosure(Trigger.new, Trigger.oldMap);
        Case_SalesOrderCancellation.validateTaskClosure(Trigger.new, Trigger.oldMap);
        // Deed of Transfer: what each of its tasks needs before it closes (BRD QC 21 - QC 24).
        Case_DeedOfTransfer.validateTaskClosure(Trigger.new, Trigger.oldMap);
        // DLP Issue: triage needs severity + team, the resolution its details, closure the confirmation (QC 15 - 18).
        Case_DlpIssue.validateTaskClosure(Trigger.new, Trigger.oldMap);
        // QC: the VPL and External QC tasks close through their own screen, never by hand.
        QCRequestTriggerHandler.validateManualTaskClosure(Trigger.new, Trigger.oldMap);
        // Opportunity sales lane: what each step needs before it closes (BRD SW 10 - SW 28).
        OpportunitySalesFlow.validateTaskClosure(Trigger.new, Trigger.oldMap);
    }

    // AFTER INSERT
    if (Trigger.isAfter && Trigger.isInsert) {
        // A lane task inserted already Completed still moves the booking on.
        OpportunitySalesFlow.handleTaskCompletion(Trigger.new, null);
        // A "Sales Deed & Registration" task inserted already closed still activates the DLP (QC 13).
        Case_DlpIssue.handleTaskCompletion(Trigger.new, null);
    }
    
    // AFTER UPDATE: Handle next step task creation
    if (Trigger.isAfter && Trigger.isUpdate) {
        Case_DeedOfAssignment.handleTaskCompletion(Trigger.new, Trigger.oldMap);
        // Each Addendum sub type has exactly one engine: adding a co-purchaser has its own, the
        // other six share Case_OtherAddendum, and CaseDOAHandler leaves every sub type that has a
        // lane alone. No ticket is ever acted on twice.
        Case_AddingCoPurchaser.handleTaskCompletion(Trigger.new, Trigger.oldMap);
        Case_OtherAddendum.handleTaskCompletion(Trigger.new, Trigger.oldMap);
        CaseDOAHandler.handleTaskCompletion(Trigger.new, Trigger.oldMap);
        Case_SalesOrderCancellation.handleTaskCompletion(Trigger.new, Trigger.oldMap);
        // Deed of Transfer: the next task, the status, and the email of the confirmed deed.
        Case_DeedOfTransfer.handleTaskCompletion(Trigger.new, Trigger.oldMap);
        // DLP: the next step of a ticket, and the DLP activation when the handover's Sales Deed task closes.
        Case_DlpIssue.handleTaskCompletion(Trigger.new, Trigger.oldMap);
        // Opportunity sales lane: the next task and the stage each completion leads to, including
        // SPA Signing & Upload -> Tranche Payment (BRD SW 10 - SW 28).
        OpportunitySalesFlow.handleTaskCompletion(Trigger.new, Trigger.oldMap);
        TaskTriggerHandler.handleAfterUpdate(Trigger.new, Trigger.oldMap);
        // Folded in from PartnerContractTaskTrigger (12 November). Two triggers on Task meant
        // Salesforce chose the order between them, so the same save could behave differently from
        // one run to the next. It acts only on channel partner contract verification tasks, which
        // nothing above touches, so its position here is free.
        PartnerContractService.verificationTasksClosed(Trigger.new, Trigger.oldMap);
    }
}