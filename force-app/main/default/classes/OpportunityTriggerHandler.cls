public class OpportunityTriggerHandler {

    /**
     * A booking without an Email takes its customer's (the Account's Email),
     * so the Email that Generate Cost Sheet needs is there without retyping it. Only a blank Email is
     * filled (on insert and update); one already on the booking is kept.
     */
    public static void defaultEmailFromAccount(List<Opportunity> newOpps) {
        Set<Id> accountIds = new Set<Id>();
        for (Opportunity opp : newOpps) {
            if (String.isBlank(opp.Email__c) && opp.AccountId != null) {
                accountIds.add(opp.AccountId);
            }
        }
        if (accountIds.isEmpty()) {
            return;
        }
        Map<Id, Account> accounts = new Map<Id, Account>([
            SELECT Id, Email__c FROM Account WHERE Id IN :accountIds WITH SYSTEM_MODE
        ]);
        for (Opportunity opp : newOpps) {
            Account acc = opp.AccountId == null ? null : accounts.get(opp.AccountId);
            if (String.isBlank(opp.Email__c) && acc != null) {
                opp.Email__c = acc.Email__c;
            }
        }
    }

    public static void handleBeforeUpdate(List<Opportunity> newOpps,Map<Id, Opportunity> oldMap) {
        List<Opportunity> opportunitiesToAssign = new List<Opportunity>();
        for (Opportunity opp : newOpps) {
            Opportunity oldOpp = oldMap.get(opp.Id);
            if (opp.StageName == 'SPA Creation' && oldOpp.StageName != 'SPA Creation') {
                opportunitiesToAssign.add(opp);
            }
        }
        if (opportunitiesToAssign.isEmpty()) {
            return;
        }
        List<Assignment_Group__c> assignmentGroups = [SELECT Id, Name,Supported_Sobject__c,Type__c,IsActive__c,Last_Allocated_RRid__c FROM Assignment_Group__c  WHERE IsActive__c = true AND Supported_Sobject__c = 'Opportunity' AND Name = 'Opportunity Assignment' LIMIT 1];

        if (assignmentGroups.isEmpty()) {
            System.debug('No active Opportunity Assignment Group found.');
            return;
        }
        Assignment_Group__c assignmentGroup = assignmentGroups[0];
        SobjectLoadAssignmentHelper.executeOpportunityAssignment(opportunitiesToAssign,assignmentGroup.Id);
        keepAdvisorAsSalesMember(opportunitiesToAssign, oldMap);
    }

    // The Sales Member lookup only accepts users in this role (its lookup filter, not optional).
    private static final String SALES_MEMBER_ROLE = 'Investment Advisor';

    /**
     * When the round-robin hands a booking to CS, the advisor who owned it becomes its Sales Member,
     * so the booking still names who sold it (commission, the advisor's 1st tranche tasks).
     * Runs in the same before-update as the hand-over. A previous owner outside the Sales Member
     * role is left out: the lookup filter would refuse the save, and with it the move to SPA Creation.
     */
    private static void keepAdvisorAsSalesMember(List<Opportunity> opps, Map<Id, Opportunity> oldMap) {
        Map<Id, Id> previousOwnerByOpp = new Map<Id, Id>();
        for (Opportunity opp : opps) {
            Id previousOwner = oldMap.get(opp.Id).OwnerId;
            if (opp.OwnerId != previousOwner) {
                previousOwnerByOpp.put(opp.Id, previousOwner);
            }
        }
        if (previousOwnerByOpp.isEmpty()) {
            return;
        }
        Set<Id> advisors = new Map<Id, User>([
            SELECT Id FROM User
            WHERE Id IN :previousOwnerByOpp.values() AND UserRole.Name = :SALES_MEMBER_ROLE
            WITH SYSTEM_MODE
        ]).keySet();
        for (Opportunity opp : opps) {
            Id previousOwner = previousOwnerByOpp.get(opp.Id);
            if (previousOwner != null && advisors.contains(previousOwner)) {
                opp.Sales_Member__c = previousOwner;
            }
        }
    }

    public static void shareWithPreviousOwner(List<Opportunity> newOpps, Map<Id, Opportunity> oldMap) {
        List<OpportunityShare> sharesToInsert = new List<OpportunityShare>();

        for (Opportunity opp : newOpps) {
            Opportunity oldOpp = oldMap.get(opp.Id);

            if (opp.OwnerId != oldOpp.OwnerId) {
                sharesToInsert.add(new OpportunityShare(
                    OpportunityId          = opp.Id,
                    UserOrGroupId          = oldOpp.OwnerId, 
                    OpportunityAccessLevel = 'Read',
                    RowCause               = 'Manual'
                ));
            }
        }

        if (!sharesToInsert.isEmpty()) {
            for (Database.SaveResult sr : Database.insert(sharesToInsert, false)) {
                if (!sr.isSuccess()) {
                    System.debug(LoggingLevel.ERROR, 'Opportunity share failed: ' + sr.getErrors());
                }
            }
        }
    }
    /**
     * Every booking starts with its customer as the primary applicant: an Applicant__c tagging the
     * booking's Account, marked primary. The booking form then opens on that applicant instead of
     * asking for the customer again. Runs on insert, and on an update that gives a booking without
     * any applicant its Account.
     */
    public static void createPrimaryApplicant(List<Opportunity> newOpps, Map<Id, Opportunity> oldMap) {
        Map<Id, Id> accountByOpp = new Map<Id, Id>();
        for (Opportunity opp : newOpps) {
            Opportunity before = oldMap == null ? null : oldMap.get(opp.Id);
            if (opp.AccountId != null && (before == null || before.AccountId == null)) {
                accountByOpp.put(opp.Id, opp.AccountId);
            }
        }
        if (accountByOpp.isEmpty()) {
            return;
        }
        if (oldMap != null) {
            for (Applicant__c existing : [
                SELECT Opportunity__c FROM Applicant__c WHERE Opportunity__c IN :accountByOpp.keySet() WITH SYSTEM_MODE
            ]) {
                accountByOpp.remove(existing.Opportunity__c);
            }
        }
        List<Applicant__c> applicants = new List<Applicant__c>();
        for (Id oppId : accountByOpp.keySet()) {
            applicants.add(new Applicant__c(Opportunity__c = oppId, Account__c = accountByOpp.get(oppId), IsPrimary__c = true));
        }
        if (!applicants.isEmpty()) {
            Database.insert(applicants, AccessLevel.SYSTEM_MODE);
        }
    }

    // Creates the opportinity's SharePoint folder. CreateSharePointFoldersQueueable then calls DocumentCreationHandler,
    // which creates a Document__c (and a sub-folder) for each category of the "Opportunity" Document Master.
    public static void handleAfterInsert(List<Opportunity> newOpps) {
        try {
            List<Id> oppIds = new List<Id>();
            for (Opportunity opp : newOpps) {
                oppIds.add(opp.Id);
            }
            // Enqueueing past the limit throws an uncatchable LimitException that would roll back the opp insert
            if (!oppIds.isEmpty() && Limits.getQueueableJobs() < Limits.getLimitQueueableJobs()) {
                System.enqueueJob(new CreateSharePointFoldersQueueable(oppIds), 1);
            }
        } catch (Exception e) {
            System.debug('Error in Opportunity afterInsert: ' + e.getMessage() + ' at line: ' + e.getLineNumber());
        }
    }
}