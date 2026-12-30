/**
 * The Next Action screen (lwc/opportunityTaskAction) for the Opportunity sales-lane tasks that have
 * no screen of their own: Finance receipt confirmations, the CS verification of the SPA documents,
 * the deposit extension approvals, the 1st tranche email and follow-up, scheduling the signing (an Event
 * with the invitees, SpaSigningSchedule) and
 * resending a payment confirmation email.
 *
 * It never decides anything itself. What is still missing comes from
 * OpportunitySalesFlow.whatIsStillMissing - the same list the trigger enforces when the task is
 * saved - and completing is an ordinary update of the task, so the trigger has the last word.
 *
 * With sharing: a person works the tasks they can see and edit, nothing more.
 */
public with sharing class OpportunityTaskActionController {

    public class TaskView {
        @AuraEnabled public Id id;
        @AuraEnabled public String subject;
        @AuraEnabled public String ownerName;
        @AuraEnabled public Date dueDate;
        @AuraEnabled public String description;
        @AuraEnabled public Boolean mine;
        /** decision = Approve / Reject with a reason; email = confirm the email went; receipt = record the
         * customer's payment on this screen; signing = schedule the SPA signing; plain = nothing to fill in. */
        @AuraEnabled public String kind;
        /** receipt: true while no receipt has been recorded for this step, so the screen asks for one. */
        @AuraEnabled public Boolean receiptNeeded;
        /** receipt: the 1st tranche balance still to collect, offered as the receipt amount. */
        @AuraEnabled public Decimal suggestedAmount;
        /** Verify Documents for SPA: each applicant's SPA checklist with the files collected (SW 20.2). */
        @AuraEnabled public List<SpaDocumentChecklist.ApplicantList> documents;
        /** SW 21 Compliance Check: the documents are shown to check, not to return; the outcome is Passed / Failed. */
        @AuraEnabled public Boolean complianceCheck;
        /** What the save will refuse for, apart from what the form itself asks for. */
        @AuraEnabled public List<String> missing;
    }

    /** The open lane tasks on this booking the user can see, the user's own first. */
    @AuraEnabled
    public static List<TaskView> load(Id recordId) {
        if (recordId == null) {
            throw new AuraHandledException('This screen must be opened from a task on a booking.');
        }
        try {
            List<Task> open = [
                SELECT Id, Subject, WhatId, OwnerId, Owner.Name, ActivityDate, Description, Status,
                       CreatedDate, Decision__c, Decision_Reason__c, Customer_Response__c,
                       Email_Sent_Confirmed__c
                FROM Task
                WHERE WhatId = :recordId AND Subject IN :OpportunitySalesFlow.LANE AND Status != 'Completed'
                ORDER BY ActivityDate ASC NULLS LAST, CreatedDate ASC
            ];
            // Ask the engine what is missing as if the form were filled in, so the screen lists
            // only what the form cannot fix - the form checks its own fields.
            List<Task> asIfFilled = new List<Task>();
            for (Task t : open) {
                Task copy = t.clone(true, true, true, true);
                if (OpportunitySalesFlow.DECISIONS.contains(t.Subject)) {
                    copy.Decision__c = OpportunitySalesFlow.DECISION_APPROVED;
                }
                if (t.Subject == OpportunitySalesFlow.TASK_TRANCHE_EMAIL) {
                    copy.Email_Sent_Confirmed__c = true;
                }
                asIfFilled.add(copy);
            }
            Map<Id, List<String>> missing =
                OpportunitySalesFlow.whatIsStillMissing(asIfFilled, UserInfo.getUserId());
            Map<Id, Decimal> trancheBalance = new Map<Id, Decimal>();
            for (Task t : open) {
                if (t.Subject == OpportunitySalesFlow.TASK_FOLLOW_UP) {
                    trancheBalance = OpportunitySalesFlow.firstTrancheBalance(new Set<Id>{ recordId });
                    break;
                }
            }

            List<TaskView> mineFirst = new List<TaskView>();
            List<TaskView> others = new List<TaskView>();
            for (Task t : open) {
                TaskView v = new TaskView();
                v.id = t.Id;
                v.subject = t.Subject;
                v.ownerName = t.Owner == null ? null : t.Owner.Name;
                v.dueDate = t.ActivityDate;
                v.description = t.Description;
                v.mine = t.OwnerId == UserInfo.getUserId();
                v.kind = kindOf(t.Subject);
                v.missing = missing.containsKey(t.Id) ? missing.get(t.Id) : new List<String>();
                v.complianceCheck = t.Subject == OpportunitySalesFlow.TASK_COMPLIANCE;
                if (t.Subject == OpportunitySalesFlow.TASK_VERIFY_DOCS || v.complianceCheck) {
                    v.documents = SpaDocumentChecklist.forBookings(new Set<Id>{ t.WhatId }).get(t.WhatId);
                }
                if (v.kind == 'signing') {
                    // The appointment is what this screen's form records, so it is not listed as a gap.
                    Integer at = v.missing.indexOf(OpportunitySalesFlow.GAP_SIGNING_EVENT);
                    if (at >= 0) {
                        v.missing.remove(at);
                    }
                }
                if (v.kind == 'receipt') {
                    // The missing receipt is what this screen's form records, so it is not listed as a gap.
                    Integer at = v.missing.indexOf(OpportunitySalesFlow.GAP_FOLLOW_UP_RECEIPT);
                    v.receiptNeeded = at >= 0;
                    if (at >= 0) {
                        v.missing.remove(at);
                    }
                    v.suggestedAmount = trancheBalance.get(t.WhatId);
                }
                if (v.mine) {
                    mineFirst.add(v);
                } else {
                    others.add(v);
                }
            }
            mineFirst.addAll(others);
            return mineFirst;
        } catch (Exception e) {
            throw new AuraHandledException('The open steps could not be loaded: ' + e.getMessage());
        }
    }

    /** Completes the task with what the form collected. The trigger's gates decide whether it may. */
    @AuraEnabled
    public static void complete(Id taskId, String decision, String reason, Boolean emailSent) {
        if (taskId == null) {
            throw new AuraHandledException('Choose the step to complete.');
        }
        List<Task> found = [SELECT Id, Subject, Status FROM Task WHERE Id = :taskId LIMIT 1];
        if (found.isEmpty()) {
            throw new AuraHandledException('This task no longer exists, or you cannot see it.');
        }
        Task t = found[0];
        if (t.Status == 'Completed') {
            throw new AuraHandledException('This task has already been completed.');
        }
        String kind = kindOf(t.Subject);
        Task change = new Task(Id = t.Id, Status = 'Completed');
        if (kind == 'decision') {
            change.Decision__c = decision;
            change.Decision_Reason__c = reason;
        } else if (kind == 'email') {
            change.Email_Sent_Confirmed__c = emailSent == true;
        }
        try {
            update change;
        } catch (DmlException e) {
            throw new AuraHandledException(e.getDmlMessage(0));
        }
    }

    /**
     * Verify Documents for SPA (SW 20): the decision, and on a rejection the checklist items CS returns
     * (keys accountId|item) - their files stop counting, so Sales must upload them again. Both or neither.
     */
    @AuraEnabled
    public static void completeVerification(Id taskId, String decision, String reason, List<String> returnedItems) {
        Savepoint sp = Database.setSavepoint();
        try {
            if (decision == OpportunitySalesFlow.DECISION_REJECTED && returnedItems != null && !returnedItems.isEmpty()) {
                SpaDocumentChecklist.returnItems(returnedItems, reason);
            }
            complete(taskId, decision, reason, false);
        } catch (AuraHandledException e) {
            Database.rollback(sp);
            throw e;
        } catch (Exception e) {
            Database.rollback(sp);
            throw new AuraHandledException(e.getMessage());
        }
    }

    /**
     * Follow-up Payment in one step: records the customer's receipt on the booking (which asks Finance
     * to confirm it) and completes the task. Both or neither: a refused completion takes the receipt back.
     */
    @AuraEnabled
    public static void completeWithReceipt(Id taskId, Decimal amount, String receiptType, Date receiptDate,
                                           String paymentMode, String referenceNumber, String bank, String remarks,
                                           Decimal chequeAmount, Boolean documentConfirmed) {
        if (taskId == null) {
            throw new AuraHandledException('Choose the step to complete.');
        }
        List<Task> found = [SELECT Id, Subject, Status, WhatId FROM Task WHERE Id = :taskId LIMIT 1];
        if (found.isEmpty()) {
            throw new AuraHandledException('This task no longer exists, or you cannot see it.');
        }
        Task t = found[0];
        if (t.Status == 'Completed') {
            throw new AuraHandledException('This task has already been completed.');
        }
        if (kindOf(t.Subject) != 'receipt') {
            throw new AuraHandledException('This step does not take a receipt.');
        }
        Savepoint sp = Database.setSavepoint();
        try {
            DepositOverdueController.insertReceipt(t.WhatId, amount, receiptType, receiptDate, paymentMode,
                referenceNumber, bank, remarks, chequeAmount, documentConfirmed);
            update new Task(Id = t.Id, Status = 'Completed');
        } catch (DmlException e) {
            Database.rollback(sp);
            throw new AuraHandledException(e.getDmlMessage(0));
        } catch (AuraHandledException e) {
            Database.rollback(sp);
            throw e;
        }
    }

    /**
     * SW 26: schedules (or moves) the SPA signing and completes the task, both or neither. Returns what could
     * not be done for the customer (e.g. no contact email), for the screen to pass on; null when all went.
     */
    @AuraEnabled
    public static String completeWithSigning(Id taskId, Datetime startAt, Datetime endAt, String venue, String notes) {
        if (taskId == null) {
            throw new AuraHandledException('Choose the step to complete.');
        }
        List<Task> found = [SELECT Id, Subject, Status, WhatId FROM Task WHERE Id = :taskId LIMIT 1];
        if (found.isEmpty()) {
            throw new AuraHandledException('This task no longer exists, or you cannot see it.');
        }
        Task t = found[0];
        if (t.Status == 'Completed') {
            throw new AuraHandledException('This task has already been completed.');
        }
        if (kindOf(t.Subject) != 'signing') {
            throw new AuraHandledException('This step does not schedule the signing.');
        }
        Savepoint sp = Database.setSavepoint();
        try {
            String customerNote = SpaSigningSchedule.schedule(t.WhatId, startAt, endAt, venue, notes);
            update new Task(Id = t.Id, Status = 'Completed');
            return customerNote;
        } catch (DmlException e) {
            Database.rollback(sp);
            throw new AuraHandledException(e.getDmlMessage(0));
        } catch (AuraHandledException e) {
            Database.rollback(sp);
            throw e;
        }
    }

    private static String kindOf(String subject) {
        if (subject == OpportunitySalesFlow.TASK_FOLLOW_UP) {
            return 'receipt';
        }
        if (subject == OpportunitySalesFlow.TASK_SCHEDULE_SIGN) {
            return 'signing';
        }
        if (OpportunitySalesFlow.DECISIONS.contains(subject)) {
            return 'decision';
        }
        if (subject == OpportunitySalesFlow.TASK_TRANCHE_EMAIL) {
            return 'email';
        }
        return 'plain';
    }
}