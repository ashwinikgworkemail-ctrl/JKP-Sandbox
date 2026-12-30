/**
 * The one trigger on Case. It holds no logic of its own - it decides WHEN each handler runs, and
 * nothing else.
 *
 * THE ORDER BELOW IS A CONTRACT, NOT A PREFERENCE. Each handler is a separate class because each
 * covers a separate lane of the BRD (Deed of Assignment, Addendum, Sale Order Cancellation), but
 * two of them depend on each other:
 *
 *   1. CaseRecordTypeSync      must run FIRST - everything after it reads Type, and this is what
 *                              makes Type and the record type agree.
 *   2. Case_DeedOfAssignment   tags the customer, the booking and the owner.
 *   3. CaseBuyerDetails        fills the Existing Buyer section FROM that customer, so it must run
 *                              AFTER step 2. Move it above and the section silently comes out
 *                              blank on every case that did not arrive with an Account already on
 *                              it - which is every case raised from the Opportunity's Cases list.
 *   4. Case_AddingCoPurchaser  copies the permanent address over the communication one while they
 *                              are the same. Order-free: it touches only its own lane's fields.
 *   5. Case_DeedOfTransfer     reads the unit off the booking, so it must run AFTER step 2.
 *   6. Case_DlpIssue           sets its own owner (the DLP Manager), so it runs LAST - after the
 *                              owner tagBeforeSave gives every new case.
 *
 * Reordering the first three is a behaviour change, not a tidy-up.
 */
trigger CaseTrigger on Case (before insert, before update, after insert, after update) {

    if (Trigger.isBefore) {
        // First, so everything after this sees a case whose Type and record type agree.
        CaseRecordTypeSync.reconcile(Trigger.new);
        // The customer, the booking and the owner - all three, in that order, in one place.
        Case_DeedOfAssignment.tagBeforeSave(Trigger.new, Trigger.oldMap);
        // A DOA rejection is refused without the approver's comment (BRD DOA 06.4). Before update only.
        if (Trigger.isUpdate) {
            Case_DeedOfAssignment.requireRejectionComment(Trigger.new, Trigger.oldMap);
        }
        // MUST stay after tagBeforeSave: the existing buyer's details come off the customer's
        // account (BRD DOA 02.2), and the tagging above is what puts that customer in place.
        CaseBuyerDetails.fillFromAccount(Trigger.new);
        // Addendum - adding a co-purchaser: the communication address follows the permanent one
        // while the "same as" box is ticked.
        Case_AddingCoPurchaser.mirrorCommunicationAddress(Trigger.new);
        // Sale Order Cancellation: the before/after SPA route is READ off the booking, never
        // chosen (BRD SOC 01.5), and the outgoing buyer's paid amount is frozen here because it
        // is the bar the next buyer has to clear at the resale gate.
        Case_SalesOrderCancellation.routeBeforeSave(Trigger.new, Trigger.oldMap);
        // Deed of Cancellation: a dunning ticket closes itself when the payment is confirmed or
        // the Letter of Termination goes out. BRD DOC 03.5 does not allow it to be closed by
        // hand while a balance is outstanding.
        Case_DeedOfCancellation.guardManualClosure(Trigger.new, Trigger.oldMap);
        // Deed of Transfer: raised against a unit (read off the booking when only that was
        // picked), one open ticket per unit, the status moves only as tasks close, and a closed
        // ticket is read-only (BRD QC 21.11, QC 24.5, QC 24.8). After tagBeforeSave, which is
        // what fills the booking in.
        Case_DeedOfTransfer.beforeSave(Trigger.new, Trigger.oldMap);
        // DLP Issue: raised only while the unit's Defect Liability Period runs (BRD QC 14.7, D-25), by
        // the customer for their own unit or by the QC team for a phone/email report; owned by the
        // DLP Manager; status and SLA move only through its tasks. LAST, so its owner stands.
        Case_DlpIssue.beforeSave(Trigger.new, Trigger.oldMap);
    }
    
    // AFTER INSERT
    if (Trigger.isAfter && Trigger.isInsert) {
        Case_DeedOfAssignment.handleCaseAfterInsert(Trigger.new); // <-- FOR DEED OF ASSIGNMENT
        Case_AddingCoPurchaser.handleCaseTyped(Trigger.new, null); // <-- ADDENDUM: adding a co-purchaser
        Case_OtherAddendum.handleCaseTyped(Trigger.new, null);     // <-- ADDENDUM: the other six changes
        CaseDOAHandler.handleCases(Trigger.new, null);           // <-- addendum with no sub type yet
        Case_SalesOrderCancellation.handleCaseAfterInsert(Trigger.new);  // <-- SALE ORDER CANCELLATION
        Case_DeedOfTransfer.handleCaseTyped(Trigger.new, null);          // <-- DEED OF TRANSFER
        Case_DlpIssue.handleCaseTyped(Trigger.new, null);                // <-- DLP ISSUE: triage task, stage, DLP Manager
        CaseTriggerHandler.handleAfterInsert(Trigger.new);
    }

    // AFTER UPDATE
    if (Trigger.isAfter && Trigger.isUpdate) {
        CaseDOAHandler.handleCases(Trigger.new, Trigger.oldMap);
        // Sub Type is rarely set at creation, so these lanes start on the save that fills it in.
        Case_AddingCoPurchaser.handleCaseTyped(Trigger.new, Trigger.oldMap);
        Case_OtherAddendum.handleCaseTyped(Trigger.new, Trigger.oldMap);
        Case_DeedOfAssignment.handleCaseTyped(Trigger.new, Trigger.oldMap); // <-- DOA: also when a case is typed after creation
        Case_DeedOfAssignment.handleAfterApproval(Trigger.new, Trigger.oldMap); // <-- FOR DOA APPROVAL
        // A case typed as a cancellation after it was created starts the lane then.
        Case_SalesOrderCancellation.handleCaseTyped(Trigger.new, Trigger.oldMap);
        Case_SalesOrderCancellation.handleCaseAfterUpdate(Trigger.new, Trigger.oldMap);
        // A case re-typed as a Deed of Transfer starts that lane then.
        Case_DeedOfTransfer.handleCaseTyped(Trigger.new, Trigger.oldMap);
        // A case re-typed as a DLP Issue starts that lane then.
        Case_DlpIssue.handleCaseTyped(Trigger.new, Trigger.oldMap);
        // A new buyer who turns out to be a company, or a condition ticked later, needs more folders
        CaseBuyerDetails.resyncChecklists(Trigger.new, Trigger.oldMap);
    }
}