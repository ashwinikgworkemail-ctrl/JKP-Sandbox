/**
 * SW 21: the Compliance check on a random sample of approved booking files.
 *
 *   CS approves the SPA documents   -> the system draws the sample, once per booking. A booking that is
 *                                      Selected gets "Compliance Check - SPA Documents" (Head of Compliance)
 *                                      and Compliance is told; the rest are marked Not Selected.
 *   the Compliance task is completed -> Passed (Approved) or Failed (Rejected, with findings) is written on
 *                                      the booking, and the CS member and the Sales advisor are told.
 *
 * Rules (BRD SW 21.2 - 21.6):
 *   - Nobody chooses the sample: the draw is random and happens ONCE per booking, so rejecting and
 *     re-approving the documents cannot re-draw it.
 *   - The share is business-configured (OP-5): Sample % on the Task Master record for the task.
 *     Blank = every booking, 0 = none.
 *   - It runs in parallel with the Legal SPA task and blocks nothing; what a Failed check should do
 *     beyond telling CS and Sales is OP-5, still open.
 *   - Outcome on the booking, history-tracked; the task itself is the audit of who checked and when.
 *
 * Without sharing for the same reason as OpportunitySalesFlow: it runs inside the CS user's task completion
 * and writes to a booking that user may not own.
 */
public without sharing class ComplianceSampling {

    public static final String SELECTED = 'Selected';
    public static final String NOT_SELECTED = 'Not Selected';
    public static final String PASSED = 'Passed';
    public static final String FAILED = 'Failed';

    /** Lets a test fix the draw; null = a real random draw. */
    @TestVisible
    private static Double drawForTest;

    /**
     * SW 21.1 / 21.2: on CS approval, draw the sample for bookings that have not been drawn yet. Marks each
     * booking and returns the Compliance Check tasks to raise; the engine raises them with its own, then
     * calls tellCompliance.
     */
    public static List<OpportunitySalesFlow.Raise> sample(Set<Id> approvedOppIds) {
        List<OpportunitySalesFlow.Raise> toRaise = new List<OpportunitySalesFlow.Raise>();
        if (approvedOppIds == null || approvedOppIds.isEmpty()) {
            return toRaise;
        }
        Decimal percent = samplePercent();
        List<Opportunity> marks = new List<Opportunity>();
        for (Opportunity opp : [
            SELECT Id, Compliance_Check__c FROM Opportunity
            WHERE Id IN :approvedOppIds AND Compliance_Check__c = null WITH SYSTEM_MODE
        ]) {
            Boolean drawn = isDrawn(percent);
            marks.add(new Opportunity(Id = opp.Id, Compliance_Check__c = drawn ? SELECTED : NOT_SELECTED));
            if (drawn) {
                toRaise.add(new OpportunitySalesFlow.Raise(opp.Id, OpportunitySalesFlow.TASK_COMPLIANCE,
                    'This booking was picked at random for a compliance check (SW 21). Customer Service has '
                        + 'approved its SPA documents; open Next Action, check the documents, and record Passed, '
                        + 'or Failed with what you found. This does not hold up the SPA.'));
            }
        }
        if (!marks.isEmpty()) {
            Database.update(marks, AccessLevel.SYSTEM_MODE);
        }
        return toRaise;
    }

    /** Tells the owner of each Compliance Check task just raised (SW 21.1). */
    public static void tellCompliance(List<OpportunitySalesFlow.Raise> raised) {
        Set<Id> chosen = new Set<Id>();
        for (OpportunitySalesFlow.Raise r : raised) {
            chosen.add(r.opportunityId);
        }
        if (chosen.isEmpty()) {
            return;
        }
        for (Task t : [
            SELECT WhatId, OwnerId, What.Name FROM Task
            WHERE WhatId IN :chosen AND Subject = :OpportunitySalesFlow.TASK_COMPLIANCE AND Status != 'Completed'
            WITH SYSTEM_MODE
        ]) {
            OpportunitySalesFlow.notify('Compliance check - booking selected',
                t.What.Name + ' was picked at random for a compliance check of its SPA documents (SW 21).',
                t.WhatId, t.OwnerId);
        }
    }

    /** SW 21.5: the outcome goes on the booking, and CS and Sales are told. */
    public static void recordOutcome(List<Task> completed) {
        if (completed == null || completed.isEmpty()) {
            return;
        }
        Map<Id, Opportunity> outcomes = new Map<Id, Opportunity>();
        for (Task t : completed) {
            Boolean isPass = t.Decision__c == OpportunitySalesFlow.DECISION_APPROVED;
            outcomes.put(t.WhatId, new Opportunity(Id = t.WhatId,
                Compliance_Check__c = isPass ? PASSED : FAILED,
                Compliance_Checked_By__c = UserInfo.getUserId(),
                Compliance_Checked_On__c = System.now(),
                Compliance_Findings__c = String.isBlank(t.Decision_Reason__c) ? null : t.Decision_Reason__c.left(255)));
        }
        Database.update(outcomes.values(), AccessLevel.SYSTEM_MODE);

        for (Opportunity opp : [
            SELECT Id, Name, CS_Member__c, Sales_Member__c, OwnerId, Compliance_Check__c, Compliance_Findings__c
            FROM Opportunity WHERE Id IN :outcomes.keySet() WITH SYSTEM_MODE
        ]) {
            String body = 'The compliance check of the SPA documents on ' + opp.Name + ' has '
                + (opp.Compliance_Check__c == PASSED ? 'passed.' : 'FAILED: ' + opp.Compliance_Findings__c);
            Set<Id> told = new Set<Id>();
            for (Id person : new List<Id>{ opp.CS_Member__c, opp.Sales_Member__c != null ? opp.Sales_Member__c : opp.OwnerId }) {
                if (person != null && person != UserInfo.getUserId() && told.add(person)) {
                    OpportunitySalesFlow.notify('Compliance check ' + opp.Compliance_Check__c.toLowerCase(), body, opp.Id, person);
                }
            }
        }
    }

    @TestVisible
    private static Boolean isDrawn(Decimal percent) {
        if (percent == null) {
            return true;
        }
        Double draw = drawForTest != null ? drawForTest : Math.random();
        return draw * 100 < percent;
    }

    /** Sample % on the active Task Master record for the task (read with the engine's own); blank or none = every booking. */
    @TestVisible
    private static Decimal samplePercent() {
        Task_Master__c tm = OpportunitySalesFlow.masterFor(OpportunitySalesFlow.TASK_COMPLIANCE);
        return tm == null || tm.IsActive__c != true ? null : tm.Sample_Percent__c;
    }
}