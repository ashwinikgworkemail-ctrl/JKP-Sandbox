// A rejection must say why.
//
// Salesforce's own Reject screen leaves the Comments box optional and has no setting to change that, so the
// rule is kept here: when an approval process rejects a record, its final rejection action sets a status
// field, and this class refuses that update when the approver left no comment. The record stays pending and
// the approver is told what is missing, on the Reject screen itself.
//
// It reads the comment from the approval history (ProcessInstanceStep), which the approval engine writes in
// the same transaction as the field update, so nothing new is stored. Call it from the object's own trigger
// handler in AFTER UPDATE, where that step can already be read.
public without sharing class ApprovalRejectionReason {

    @TestVisible
    private static final String NEEDS_REASON =
        'Enter a reason for rejecting this record. The rejection comment cannot be left empty.';
    private static final String STEP_REJECTED = 'Rejected';
    // The approval engine writes this step; a status changed by hand has none and is left alone
    private static final String STEP_STARTED = 'Started';
    // The approval engine writes its step in the same save as the field update, so the two stamps match; a
    // small window covers rounding without reaching back to an older rejection
    private static final Long THIS_SAVE_MS = 2000;

    // records/oldRecords come straight from the trigger. statusField is the field the rejection action sets,
    // and rejectedValues are the values that mean "rejected" on it (a visit has one per approval step).
    public static void require(List<SObject> records, Map<Id, SObject> oldRecords,
            Schema.SObjectField statusField, Set<String> rejectedValues) {
        if (records == null || records.isEmpty() || oldRecords == null || statusField == null) {
            return;
        }
        String fieldName = statusField.getDescribe().getName();
        Map<Id, SObject> justRejected = new Map<Id, SObject>();
        for (SObject record : records) {
            Id recordId = (Id) record.get('Id');
            SObject before = oldRecords.get(recordId);
            Object nowValue = record.get(fieldName);
            Object wasValue = before == null ? null : before.get(fieldName);
            String now = nowValue == null ? null : String.valueOf(nowValue);
            String was = wasValue == null ? null : String.valueOf(wasValue);
            if (String.isNotBlank(now) && now != was && rejectedValues.contains(now)) {
                justRejected.put(recordId, record);
            }
        }
        if (justRejected.isEmpty()) {
            return;
        }

        Map<Id, ProcessInstanceStep> stepByRecord = latestRejectionSteps(justRejected.keySet());
        for (Id recordId : justRejected.keySet()) {
            // No rejection step means the status was set by something other than an approval (a flow, an
            // import, an edit); this rule is only about approvals.
            ProcessInstanceStep step = stepByRecord.get(recordId);
            if (step == null) {
                continue;
            }
            SObject record = justRejected.get(recordId);
            // The step the approval engine wrote belongs to this very save. A record rejected long ago with no
            // comment must stay editable: without this, every later edit of it would be refused for a rejection
            // nobody is making now.
            Datetime savedAt = (Datetime) record.get('LastModifiedDate');
            if (savedAt != null && Math.abs(step.CreatedDate.getTime() - savedAt.getTime()) > THIS_SAVE_MS) {
                continue;
            }
            if (String.isBlank(step.Comments)) {
                record.addError(NEEDS_REASON);
            }
        }
    }

    // The newest Rejected step of each record's newest approval request
    private static Map<Id, ProcessInstanceStep> latestRejectionSteps(Set<Id> recordIds) {
        Map<Id, ProcessInstanceStep> steps = new Map<Id, ProcessInstanceStep>();
        Set<Id> seen = new Set<Id>();
        for (ProcessInstance request : [
            SELECT TargetObjectId,
                (SELECT StepStatus, Comments, CreatedDate FROM Steps ORDER BY CreatedDate DESC, Id DESC)
            FROM ProcessInstance
            WHERE TargetObjectId IN :recordIds
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC, Id DESC
        ]) {
            // Only the latest request of a record counts
            if (!seen.add(request.TargetObjectId)) {
                continue;
            }
            for (ProcessInstanceStep step : request.Steps) {
                if (step.StepStatus == STEP_REJECTED) {
                    steps.put(request.TargetObjectId, step);
                    break;
                }
                if (step.StepStatus != STEP_STARTED) {
                    // An approval or a recall came after: this request was not rejected
                    break;
                }
            }
        }
        return steps;
    }
}