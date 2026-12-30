/**
 * What the progress panel on a case shows: where the case has got to, who it is sitting with, and
 * what has to happen next. It serves three lanes - a Deed of Assignment, an Addendum adding a
 * co-purchaser, and an Addendum making any other change - because the panel is the same panel;
 * only the list of steps differs.
 *
 * The case's own tasks are the record of what has been done, so the stage is read from them rather than kept in
 * a field of its own that could drift. The documents are counted from the case's folders, so a CS can see at a
 * glance how much of the paperwork is in before they close anything.
 */
public with sharing class CaseDoaGuideController {

    public class Step {
        @AuraEnabled public String label;
        @AuraEnabled public String state;      // done | current | todo
        @AuraEnabled public String owner;
        @AuraEnabled public String due;
        @AuraEnabled public Boolean isDone     { get { return state == 'done'; } }
        @AuraEnabled public Boolean isCurrent  { get { return state == 'current'; } }
    }

    public class GuideView {
        @AuraEnabled public Boolean applies = false;
        // The Addendum lane has no approval step at all (BRD ACP), so the panel hides that pill
        // rather than showing "Not submitted" forever on a case that never submits anything.
        @AuraEnabled public Boolean showApproval = false;
        @AuraEnabled public String lane;
        @AuraEnabled public String subType;
        // What to do at the step the ticket is ON, written for THIS sub type. A standard Path can
        // only carry one block of guidance per record type, which is how a car park ticket came to
        // be told to collect a co-purchaser's papers.
        @AuraEnabled public List<String> guidance = new List<String>();
        @AuraEnabled public String caseNumber;
        @AuraEnabled public String stageLabel;
        @AuraEnabled public String nextAction;
        @AuraEnabled public String approvalStatus;
        @AuraEnabled public String settlementType;
        @AuraEnabled public String rejectionComments;
        // Whose words the red box carries: the approvers on a Deed of Assignment, Legal on a Deed of Transfer
        @AuraEnabled public String rejectionTitle = 'Sent back by the approvers';
        @AuraEnabled public Integer foldersTotal = 0;
        @AuraEnabled public Integer foldersFilled = 0;
        // Deed of Transfer: how many times Legal has returned the draft
        @AuraEnabled public Integer dotReturns = 0;
        @AuraEnabled public List<Step> steps = new List<Step>();
    }

    // The order the flow runs in. The payment step is whichever of the two branches this case took.
    private static final List<String> OTHER_ADDENDUM_SEQUENCE = new List<String>{
        Case_OtherAddendum.TASK_VERIFY_DOCS,
        Case_OtherAddendum.TASK_CONFIRM,
        Case_OtherAddendum.TASK_SIGNING
    };

    // Deed of Transfer (BRD QC 21-24). A returned draft's "Revise DOT Draft" task belongs to the Legal
    // step: the deed is still in review, only with CS for the moment.
    private static final List<String> DOT_SEQUENCE = new List<String>{
        Case_DeedOfTransfer.TASK_DOCUMENTS,
        Case_DeedOfTransfer.TASK_LEGAL,
        Case_DeedOfTransfer.TASK_PAYMENT,
        Case_DeedOfTransfer.TASK_SIGNING
    };

    private static final List<String> ADDENDUM_SEQUENCE = new List<String>{
        Case_AddingCoPurchaser.TASK_VERIFY_DOCS,
        Case_AddingCoPurchaser.TASK_CONFIRM_ADDENDUM,
        Case_AddingCoPurchaser.TASK_SIGNING
    };

    private static final List<String> SEQUENCE = new List<String>{
        Case_DeedOfAssignment.TASK_VERIFY_DOCS,
        'PAYMENT',
        'APPROVAL',
        Case_DeedOfAssignment.TASK_LEGAL_AMEND,
        Case_DeedOfAssignment.TASK_SIGNING,
        Case_DeedOfAssignment.TASK_UPLOAD_SIGNED_DOA
    };

    @AuraEnabled(cacheable=true)
    public static GuideView load(Id recordId) {
        GuideView view = new GuideView();
        List<Case> cases = [
            SELECT Id, CaseNumber, Type, Sub_Type__c, Status, Amount_Settlement_Type__c,
                   DOA_Approval_Status__c, Rejection_Comments__c
            FROM Case WHERE Id = :recordId WITH USER_MODE LIMIT 1
        ];
        if (cases.isEmpty()) {
            return view;
        }
        Case record = cases[0];
        Boolean isAddendum = Case_AddingCoPurchaser.isCoPurchaserAddendum(record);
        Boolean isOtherAddendum = Case_OtherAddendum.isOtherAddendum(record);
        Boolean isDot = Case_DeedOfTransfer.isDOT(record);
        if (!isAddendum && !isOtherAddendum && !isDot && !Case_DeedOfAssignment.isDOACase(record.Type)) {
            return view;
        }
        view.applies = true;
        view.lane = isDot ? 'Deed of Transfer' : (isAddendum ? 'Addendum - adding a co-purchaser'
            : (isOtherAddendum ? 'Addendum - ' + record.Sub_Type__c : 'Deed of Assignment'));
        // Neither addendum lane nor the Deed of Transfer has an approval, so the panel does not
        // show one that never comes.
        view.showApproval = !isAddendum && !isOtherAddendum && !isDot;
        view.caseNumber = record.CaseNumber;
        view.subType = record.Sub_Type__c;
        view.approvalStatus = record.DOA_Approval_Status__c;
        view.settlementType = record.Amount_Settlement_Type__c;
        view.rejectionComments = record.Rejection_Comments__c;

        // How much of the paperwork is in: a folder counts as filled once it holds a file
        for (Document__c folder : [
            SELECT Id, (SELECT Id FROM Sub_Documents__r LIMIT 1)
            FROM Document__c WHERE Case__c = :recordId WITH SYSTEM_MODE
        ]) {
            view.foldersTotal++;
            if (!folder.Sub_Documents__r.isEmpty()) {
                view.foldersFilled++;
            }
        }

        Map<String, Task> byStep = new Map<String, Task>();
        for (Task t : [
            SELECT Id, Subject, Status, IsClosed, ActivityDate, Owner.Name, CreatedDate,
                   Decision__c, Decision_Reason__c
            FROM Task WHERE WhatId = :recordId WITH SYSTEM_MODE ORDER BY CreatedDate, Id
        ]) {
            String key = isDot ? dotStepOf(t.Subject) : (isAddendum ? oneOf(ADDENDUM_SEQUENCE, t.Subject)
                : (isOtherAddendum ? oneOf(OTHER_ADDENDUM_SEQUENCE, t.Subject) : stepOf(t.Subject)));
            if (isDot && t.Subject == Case_DeedOfTransfer.TASK_LEGAL) {
                // Tasks come oldest first, so the comment shown is the latest return - and a later
                // round (open or confirmed) means that comment has been acted on.
                if (t.IsClosed && t.Decision__c == Case_DeedOfTransfer.DECISION_AMEND) {
                    view.dotReturns++;
                    view.rejectionComments = t.Decision_Reason__c;
                } else {
                    view.rejectionComments = null;
                }
            }
            if (key == null) {
                continue;
            }
            // The newest task of a step wins: a rejected case gets a second Verify task
            byStep.put(key, t);
        }

        Boolean seenOpen = false;
        if (isDot) {
            view.rejectionTitle = 'Returned by Legal for amendment';
        }
        List<String> steps = isDot ? DOT_SEQUENCE : (isAddendum ? ADDENDUM_SEQUENCE
            : (isOtherAddendum ? OTHER_ADDENDUM_SEQUENCE : SEQUENCE));
        for (String key : steps) {
            Step step = new Step();
            step.label = labelOf(key, record);
            if (key == 'APPROVAL') {
                step.owner = 'Finance & CFO';
                step.state = record.DOA_Approval_Status__c == 'Approved' ? 'done'
                    : (record.DOA_Approval_Status__c == null ? 'todo' : 'current');
            } else {
                Task t = byStep.get(key);
                step.owner = t == null ? null : t.Owner.Name;
                step.due = t == null || t.ActivityDate == null ? null : t.ActivityDate.format();
                step.state = t == null ? 'todo' : (t.IsClosed ? 'done' : 'current');
                // QC 22.9: Legal's task has no SLA, so its age is what shows a stalled deed
                if (isDot && t != null && !t.IsClosed) {
                    Integer days = t.CreatedDate.date().daysBetween(Date.today());
                    step.owner = (step.owner == null ? '' : step.owner + ' · ')
                        + (days == 0 ? 'opened today' : 'open ' + days + (days == 1 ? ' day' : ' days'));
                }
            }
            // Only the first unfinished step is the current one; everything after it is still to come
            if (step.state == 'current') {
                if (seenOpen) {
                    step.state = 'todo';
                } else {
                    seenOpen = true;
                    view.stageLabel = step.label;
                    view.nextAction = nextActionFor(key, record, step.owner);
                    view.guidance = guidanceFor(key, record);
                }
            }
            view.steps.add(step);
        }
        // A returned draft is with CS, not Legal, even though it is still the review step
        Task legalStep = isDot ? byStep.get(Case_DeedOfTransfer.TASK_LEGAL) : null;
        if (legalStep != null && !legalStep.IsClosed && legalStep.Subject == Case_DeedOfTransfer.TASK_REVISE) {
            String cs = legalStep.Owner == null ? 'Customer Service' : legalStep.Owner.Name;
            view.stageLabel = 'Returned by Legal - Customer Service revising the draft';
            view.nextAction = cs + ' revises the draft, uploads it into DOT Draft and completes the "'
                + Case_DeedOfTransfer.TASK_REVISE + '" task. A fresh review then goes to Legal.';
        }
        if (view.stageLabel == null) {
            // Nothing is open. Either every step is behind us, or none has started yet - which are very
            // different things to tell somebody looking at the case
            Boolean anyDone = false;
            for (Step s : view.steps) {
                if (s.state == 'done') {
                    anyDone = true;
                    break;
                }
            }
            if (record.Status == 'Closed') {
                view.stageLabel = 'Completed';
                view.nextAction = 'Nothing outstanding. The case is closed.';
            } else if (anyDone) {
                view.stageLabel = 'All steps complete';
                view.nextAction = 'All tasks are done. Close the case, or re-open a step.';
            } else {
                view.stageLabel = 'Waiting to start';
                view.nextAction = isDot
                    ? 'No task has been raised yet. Check the ticket has a Unit and save it.'
                    : ((isAddendum || isOtherAddendum)
                    ? 'No task has been raised yet. Check the Sub Type is set and save the ticket.'
                    : 'No task has been raised yet. Check the case Type is Deed of Assignment and save it.');
            }
        }
        return view;
    }

    /** The step a task is, when a lane's steps are matched by their exact subject. */
    private static String oneOf(List<String> steps, String subject) {
        if (String.isBlank(subject)) {
            return null;
        }
        for (String step : steps) {
            if (subject == step) {
                return step;
            }
        }
        return null;
    }

    /** The Deed of Transfer step a task belongs to; a revision is part of Legal's review. */
    private static String dotStepOf(String subject) {
        if (subject == Case_DeedOfTransfer.TASK_REVISE) {
            return Case_DeedOfTransfer.TASK_LEGAL;
        }
        return oneOf(DOT_SEQUENCE, subject);
    }

    private static String stepOf(String subject) {
        if (String.isBlank(subject)) {
            return null;
        }
        if (subject.contains(Case_DeedOfAssignment.TASK_VERIFY_DOCS))       return Case_DeedOfAssignment.TASK_VERIFY_DOCS;
        if (subject.contains(Case_DeedOfAssignment.TASK_CONFIRM_PAYMENT_PRE)
            || subject.contains(Case_DeedOfAssignment.TASK_PAYMENT_PROOF))  return 'PAYMENT';
        if (subject.contains(Case_DeedOfAssignment.TASK_LEGAL_AMEND))       return Case_DeedOfAssignment.TASK_LEGAL_AMEND;
        if (subject.contains(Case_DeedOfAssignment.TASK_UPLOAD_SIGNED_DOA)) return Case_DeedOfAssignment.TASK_UPLOAD_SIGNED_DOA;
        if (subject.contains(Case_DeedOfAssignment.TASK_SIGNING))           return Case_DeedOfAssignment.TASK_SIGNING;
        return null;
    }

    private static String labelOf(String key, Case record) {
        if (key == Case_DeedOfTransfer.TASK_DOCUMENTS) {
            return 'Document confirmation (CS)';
        }
        if (key == Case_DeedOfTransfer.TASK_LEGAL) {
            return 'Confirm / amend the DOT (Legal)';
        }
        if (key == Case_DeedOfTransfer.TASK_PAYMENT) {
            return 'Outstanding payment confirmation (Finance)';
        }
        if (key == Case_DeedOfTransfer.TASK_SIGNING) {
            return 'Signing (CS)';
        }
        if (key == Case_OtherAddendum.TASK_VERIFY_DOCS) {
            return 'Verify the change (CS)';
        }
        if (key == Case_OtherAddendum.TASK_CONFIRM) {
            return 'Confirm the addendum (Legal)';
        }
        if (key == Case_OtherAddendum.TASK_SIGNING) {
            return 'Signing (CS)';
        }
        if (key == Case_AddingCoPurchaser.TASK_VERIFY_DOCS) {
            return 'Verify the co-purchaser (CS)';
        }
        if (key == Case_AddingCoPurchaser.TASK_CONFIRM_ADDENDUM) {
            return 'Confirm the addendum (Legal)';
        }
        if (key == Case_AddingCoPurchaser.TASK_SIGNING) {
            return 'Signing (CS)';
        }
        if (key == 'PAYMENT') {
            return record.Amount_Settlement_Type__c == 'On Date DOA'
                ? 'Payment proof on the day' : 'Confirm payment (Finance)';
        }
        if (key == 'APPROVAL') {
            return 'Finance & CFO approval';
        }
        return key;
    }

    /**
     * The bullets shown under the path, for the step the ticket is on and the change it is making.
     *
     * Hard-wired here rather than configured: it is wording, and wording that must never drift
     * from what the engine actually enforces a few lines away. A Custom Label or a setting would
     * put the two in different places and let them disagree.
     */
    @TestVisible
    private static List<String> guidanceFor(String key, Case record) {
        String sub = record.Sub_Type__c == null ? '' : record.Sub_Type__c.toLowerCase().trim();
        List<String> bullets = new List<String>();

        // ---------------- Deed of Transfer
        if (key == Case_DeedOfTransfer.TASK_DOCUMENTS) {
            bullets.add('Press **Next Action** on the task and upload two scans: the **request** from the '
                + 'customer or their lawyer, and the **DOT draft**.');
            bullets.add('An image or a PDF. If a scan is not clear enough, ask for a fresh copy offline - '
                + 'the task stays open until you have one.');
            bullets.add('Closing the task sends the draft to Legal.');
            return bullets;
        }
        if (key == Case_DeedOfTransfer.TASK_LEGAL) {
            bullets.add('Legal either **confirms** the draft ("Closed & send") or **returns it** with a '
                + 'comment. There is no limit on the rounds and no deadline.');
            bullets.add('A returned draft comes to Customer Service: upload the revised version and '
                + 'complete the "' + Case_DeedOfTransfer.TASK_REVISE + '" task to send it back.');
            bullets.add('Confirming emails **exactly the draft Legal reviewed** to the customer and asks '
                + 'Finance to confirm the payment position.');
            return bullets;
        }
        if (key == Case_DeedOfTransfer.TASK_PAYMENT) {
            bullets.add('Finance checks the unit\'s outstanding balance.');
            bullets.add('**A balance outstanding stops the transfer**: Finance tells Customer Service and '
                + 'leaves the task open until it is cleared. There is no override.');
            bullets.add('Check the **Despatch** panel: if the email of the deed failed, Customer Service '
                + 'retries it from there.');
            return bullets;
        }
        if (key == Case_DeedOfTransfer.TASK_SIGNING) {
            bullets.add('Arrange the signing with the customer. In **Next Action**, set the Signing Date and '
                + 'upload the **executed deed**.');
            bullets.add('Completing the task records the deed on the unit and **closes the ticket**. A '
                + 'closed ticket cannot be changed; a new request needs a new ticket.');
            return bullets;
        }

        // ---------------- step 1: what this change has to capture
        if (key == Case_AddingCoPurchaser.TASK_VERIFY_DOCS) {
            bullets.add('Press **Next Action** on the task. One screen takes the co-purchaser\'s '
                + 'details and their documents together.');
            bullets.add('Every box is required, and the documents are the **co-purchaser\'s** - '
                + 'the existing purchaser\'s file is not collected again.');
            bullets.add('Closing the task tells Compliance and sends the addendum to Legal.');
            return bullets;
        }
        if (key == Case_OtherAddendum.TASK_VERIFY_DOCS) {
            bullets.add('Press **Next Action** on the task. The screen asks only for what this '
                + 'change needs.');
            if (sub == 'adding car park' || sub == 'removing car park') {
                bullets.add('Say **how many car parks** and what the amount changes to. Finance '
                    + 'adjusts the cost sheet by hand afterwards, so the count has to be right.');
            } else if (sub == 'removing co-purchaser') {
                bullets.add('Choose **which joint owner** is coming off. The primary owner is never '
                    + 'offered - removing them would be a Deed of Assignment, not an addendum.');
            } else if (sub == 'unit customization') {
                bullets.add('Describe the **customisation** and record what the amount changes to.');
            } else if (sub == 'other price change') {
                bullets.add('Record the **amount before and after**. The screen shows you which way '
                    + 'the price moves and by how much.');
            } else if (sub == 'rectification') {
                bullets.add('Describe the **error being corrected**. A rectification moves no money, '
                    + 'so no amount is asked for.');
            }
            bullets.add('Closing the task tells Compliance and sends the addendum to Legal.');
            return bullets;
        }

        // ---------------- step 2: Legal
        if (key == Case_AddingCoPurchaser.TASK_CONFIRM_ADDENDUM
                || key == Case_OtherAddendum.TASK_CONFIRM) {
            bullets.add('Attach the confirmed addendum. The task will not close without it, and the '
                + 'version you close is the version sent out.');
            if (key == Case_AddingCoPurchaser.TASK_CONFIRM_ADDENDUM) {
                bullets.add('Closing it emails the addendum to **both** parties - the existing '
                    + 'purchaser and the co-purchaser - each written for them.');
            } else if (Case_OtherAddendum.PRICE_AFFECTING.contains(sub)) {
                bullets.add('This change moves money, so record **who approved the revised amount '
                    + 'and when**. Legal cannot confirm a price change without it.');
                bullets.add('Closing it emails the addendum to the customer.');
            } else {
                bullets.add('Closing it emails the addendum to the customer.');
            }
            return bullets;
        }

        // ---------------- step 3: signing, and what the closure actually does
        if (key == Case_AddingCoPurchaser.TASK_SIGNING || key == Case_OtherAddendum.TASK_SIGNING) {
            bullets.add('Upload the signed addendum and set the Signing Date and Upload Date. '
                + 'Signing cannot be later than upload, and neither can be in the future.');
            if (key == Case_AddingCoPurchaser.TASK_SIGNING) {
                bullets.add('Closing it **adds the co-purchaser to the booking** as a joint '
                    + 'applicant. The existing purchaser stays the primary owner.');
                bullets.add('Finance is then asked to map them onto the **existing** sale order in '
                    + 'SAP - no new sale order, nothing cancelled.');
            } else if (sub == 'removing co-purchaser') {
                bullets.add('Closing it **takes that joint owner off the booking**. Who it was is '
                    + 'kept on this ticket, because the applicant record itself goes.');
                bullets.add('Finance is then told to make the matching change by hand.');
            } else {
                bullets.add('Closing it tells Finance to make the change **by hand** - the cost '
                    + 'sheet, the schedule or the car-park line as it applies.');
                bullets.add('This lane is deliberately **not integrated to SAP**.');
            }
            bullets.add('The ticket then closes itself. Nobody types the status.');
            return bullets;
        }
        return bullets;
    }

    private static String nextActionFor(String key, Case record, String owner) {
        String who = String.isBlank(owner) ? 'the owner' : owner.substringBefore(' · ');
        if (key == Case_DeedOfTransfer.TASK_DOCUMENTS) {
            return who + ' uploads the customer\'s request and the DOT draft from Next Action. Closing '
                + 'the task sends the draft to Legal.';
        }
        if (key == Case_DeedOfTransfer.TASK_LEGAL) {
            return who + ' has the deed. Legal confirms it (it is then emailed to the customer) or '
                + 'returns it with a comment, and Customer Service revises it.';
        }
        if (key == Case_DeedOfTransfer.TASK_PAYMENT) {
            return who + ' confirms nothing is outstanding on the unit. While a balance is '
                + 'outstanding the task stays open and the transfer waits.';
        }
        if (key == Case_DeedOfTransfer.TASK_SIGNING) {
            return who + ' completes the signing and uploads the executed deed. That closes the ticket.';
        }
        if (key == Case_OtherAddendum.TASK_VERIFY_DOCS) {
            return who + ' records the change and its documents from Next Action. Closing the task '
                + 'tells Compliance and sends the addendum to Legal.';
        }
        if (key == Case_OtherAddendum.TASK_CONFIRM) {
            return who + ' attaches the confirmed addendum and closes the task. That emails it to '
                + 'the customer.';
        }
        if (key == Case_OtherAddendum.TASK_SIGNING) {
            return who + ' uploads the signed addendum with its dates. Closing it hands the change '
                + 'to Finance and closes the ticket - this lane is not integrated to SAP.';
        }
        if (key == Case_AddingCoPurchaser.TASK_VERIFY_DOCS) {
            return who + ' captures the co-purchaser\'s details and their documents from Next Action. '
                + 'Closing the task tells Compliance and sends the addendum to Legal.';
        }
        if (key == Case_AddingCoPurchaser.TASK_CONFIRM_ADDENDUM) {
            return who + ' attaches the confirmed addendum and closes the task. That emails it to '
                + 'the existing purchaser and the co-purchaser.';
        }
        if (key == Case_AddingCoPurchaser.TASK_SIGNING) {
            return who + ' uploads the signed addendum with its dates. Closing it adds the '
                + 'co-purchaser to the booking as a joint applicant and closes the ticket.';
        }
        if (key == Case_DeedOfAssignment.TASK_VERIFY_DOCS) {
            return String.isBlank(record.Amount_Settlement_Type__c)
                ? 'Upload the documents and choose the Amount Settlement Type. The task cannot be closed without it.'
                : who + ' uploads the documents, then closes the task.';
        }
        if (key == 'PAYMENT') {
            return who + ' confirms the settlement. The approval goes to Finance and the CFO once this is closed.';
        }
        if (key == 'APPROVAL') {
            return record.DOA_Approval_Status__c == 'Rejected'
                ? 'Rejected. A fresh Verify task has been raised for CS with the approver\'s comment.'
                : 'Waiting on Finance and the CFO. Both must approve.';
        }
        if (key == Case_DeedOfAssignment.TASK_LEGAL_AMEND) {
            return who + ' confirms or amends the DOA. Closing it emails the draft to the customer.';
        }
        if (key == Case_DeedOfAssignment.TASK_SIGNING) {
            return who + ' arranges signing. Closing it creates the new buyer and moves the opportunity.';
        }
        return who + ' uploads the signed DOA. Closing it closes the case.';
    }
}