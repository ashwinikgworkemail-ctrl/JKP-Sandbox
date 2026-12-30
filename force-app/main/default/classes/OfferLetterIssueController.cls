/**
 * The two offer letter screens (BRD SW 11). The rules are in OpportunityDepositStage.
 *
 *   Generate Offer Letter Doc (lwc/offerLetterDraft, a button at Negotiation): Sales picks one of
 *   the booking's cost sheets and gets an offer letter for it, as often as they need. Nothing on
 *   the booking changes.
 *
 *   Issue Offer Letter (lwc/callForOffersLetter, the Next Action of that task): opening it
 *   generates THE offer letter, once, for the finalised cost sheet. That starts the deposit clock
 *   and books the unit.
 */
public with sharing class OfferLetterIssueController {

    @AuraEnabled
    public static OpportunityDepositStage.LetterState getState(Id recordId) {
        if (recordId == null) {
            throw error('Opportunity Id is required.');
        }
        try {
            return OpportunityDepositStage.letterState(recordId);
        } catch (OpportunityDepositStage.DepositException e) {
            throw error(e.getMessage());
        }
    }

    @AuraEnabled
    public static DocGenController.GenerateResult issue(Id recordId) {
        if (recordId == null) {
            throw error('Opportunity Id is required.');
        }
        try {
            return OpportunityDepositStage.issueOfferLetter(recordId);
        } catch (OpportunityDepositStage.DepositException e) {
            throw error(e.getMessage());
        } catch (DmlException e) {
            throw error(e.getDmlMessage(0));
        }
    }

    /** The cost sheets a Negotiation offer letter can be generated for, and the stage the booking is at. */
    public class DraftScreen {
        @AuraEnabled public Boolean atNegotiation;
        @AuraEnabled public String stageName;
        @AuraEnabled public List<OpportunityDepositStage.DraftChoice> costSheets;
    }

    @AuraEnabled
    public static DraftScreen getCostSheets(Id recordId) {
        if (recordId == null) {
            throw error('Opportunity Id is required.');
        }
        Opportunity opp = [SELECT Id, StageName FROM Opportunity WHERE Id = :recordId LIMIT 1];
        DraftScreen screen = new DraftScreen();
        screen.stageName = opp.StageName;
        screen.atNegotiation = opp.StageName == OpportunityDepositStage.STAGE_NEGOTIATION;
        // Only cost sheets whose price is approved are offered for the cost sheet document: those are the only
        // ones that go to the customer, and the only ones that can be finalised
        screen.costSheets = new List<OpportunityDepositStage.DraftChoice>();
        for (OpportunityDepositStage.DraftChoice c : OpportunityDepositStage.draftChoices(opp.Id)) {
            if (c.unavailableReason == null) {
                screen.costSheets.add(c);
            }
        }
        return screen;
    }

    @AuraEnabled
    public static DocGenController.GenerateResult generateForCostSheet(Id recordId, Id costSheetId) {
        if (recordId == null || costSheetId == null) {
            throw error('Choose a cost sheet.');
        }
        try {
            return OpportunityDepositStage.generateNegotiationLetter(recordId, costSheetId);
        } catch (OpportunityDepositStage.DepositException e) {
            throw error(e.getMessage());
        } catch (DmlException e) {
            throw error(e.getDmlMessage(0));
        }
    }

    private static AuraHandledException error(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}