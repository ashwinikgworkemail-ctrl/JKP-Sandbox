/**
 * The Cost Sheet page's discount panel (lwc/costSheetDiscountDecision): where the discount stands, and for the
 * approver holding the current level, Approve / Reject - with the approved amount when rejecting at L2 / L3
 * (BRD SW 05). The rules are in CostSheetDiscount.
 */
public with sharing class CostSheetDiscountController {

    @AuraEnabled
    public static CostSheetDiscount.Decision getDecision(Id costSheetId) {
        try {
            return CostSheetDiscount.decisionFor(costSheetId);
        } catch (Exception e) {
            throw error(e.getMessage());
        }
    }

    @AuraEnabled
    public static void decide(Id costSheetId, Boolean approve, Decimal counterAmount, String comments) {
        try {
            CostSheetDiscount.decide(costSheetId, approve == true, counterAmount, comments);
        } catch (CostSheetDiscount.DiscountException e) {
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