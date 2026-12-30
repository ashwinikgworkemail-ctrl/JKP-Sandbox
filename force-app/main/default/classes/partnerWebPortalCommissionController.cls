// The Commission page of the partner portal: what John Keells Properties owes this channel partner on the
// sales they brought, and the button that asks for it.
//
// A commission is written by the commission engine the moment a sale reaches a payout event, and it names
// the partner account it is owed to. The partner sees only their own: every query here is limited to the
// account the portal session belongs to (PartnerPortalAccess). Partners cannot see commission records at
// all, so this runs without sharing and in system mode.
//
// The status shown is the status on the record, so the partner and Finance are always reading the same
// word. The one exception is a commission Finance has sent back: it returns to Eligible carrying its
// reason, which would read as though nothing had happened, so that one is shown as Rejected with the
// reason, and the partner may ask again once it is dealt with.
public without sharing class partnerWebPortalCommissionController {

    @TestVisible private static final String NO_ACCOUNT =
        'Your login is not linked to a channel partner, so there is no commission to show.';
    @TestVisible private static final String NONE_YET =
        'No commission yet. When a sale you brought reaches its payout event, it appears here.';
    @TestVisible private static final String CLAIM_SENT =
        'Your claim has been sent to the Finance team of John Keells Properties.';

    private static final String ELIGIBLE = 'Eligible';
    private static final String CLAIMED = 'Claimed';
    private static final String APPROVED = 'Approved';
    private static final String RELEASED = 'Payment Released';
    private static final String CANCELLED = 'Cancelled';

    // The only word that is not the record's own: a sent-back commission sits at Eligible
    private static final String SHOW_REJECTED = 'Rejected';

    public class Row {
        @AuraEnabled public Id id;
        @AuraEnabled public String reference;
        @AuraEnabled public String project;
        @AuraEnabled public String unit;
        @AuraEnabled public String buyer;
        @AuraEnabled public String salesperson;
        @AuraEnabled public String soId;
        @AuraEnabled public String purchasePrice;
        @AuraEnabled public String commission;
        @AuraEnabled public String stage;
        @AuraEnabled public String status;
        @AuraEnabled public Boolean canClaim = false;
        @AuraEnabled public String rejectedReason;
        @AuraEnabled public String claimedOn;
        @AuraEnabled public String paidOn;
        @AuraEnabled public String paymentReference;
    }

    public class CommissionView {
        @AuraEnabled public Boolean available = false;
        @AuraEnabled public String message;
        @AuraEnabled public List<Row> rows = new List<Row>();
        @AuraEnabled public String totalOwed;
        @AuraEnabled public String totalPaid;
    }

    public class Result {
        @AuraEnabled public Boolean ok = false;
        @AuraEnabled public String message;
    }

    /** Every commission owed to the partner whose portal session this is. */
    @AuraEnabled(cacheable=true)
    public static CommissionView load() {
        CommissionView page = new CommissionView();
        PartnerPortalAccess me = PartnerPortalAccess.current();
        if (me == null || me.accountId == null) {
            page.message = NO_ACCOUNT;
            return page;
        }
        page.available = true;
        Decimal owed = 0;
        Decimal paid = 0;
        for (Commission_Claim__c claim : [
                SELECT Id, Name, Claim_Status__c, Rejection_Reason__c, Commission_Stage__c,
                       Expected_Commission__c, Commissionable_Amount__c, Claim_Date__c,
                       Payment_Date__c, Payment_Reference__c,
                       Opportunity__r.Name, Opportunity__r.Account.Name,
                       Opportunity__r.Sales_Member__r.Name,
                       Project__r.Name, Unit__r.Name
                FROM Commission_Claim__c
                WHERE Payee_Account__c = :me.accountId
                  AND Claim_Status__c != null
                WITH SYSTEM_MODE
                ORDER BY Eligibility_Date__c DESC NULLS LAST, Name DESC
                LIMIT 500]) {
            page.rows.add(rowOf(claim));
            if (claim.Claim_Status__c == RELEASED) {
                paid += value(claim.Expected_Commission__c);
            } else if (claim.Claim_Status__c != CANCELLED) {
                owed += value(claim.Expected_Commission__c);
            }
        }
        if (page.rows.isEmpty()) {
            page.message = NONE_YET;
        }
        page.totalOwed = money(owed);
        page.totalPaid = money(paid);
        return page;
    }

    /** The partner asking for a commission that is theirs. */
    @AuraEnabled
    public static Result requestClaim(Id claimId) {
        Result result = new Result();
        PartnerPortalAccess me = PartnerPortalAccess.current();
        if (me == null || me.accountId == null) {
            result.message = NO_ACCOUNT;
            return result;
        }
        CommissionClaimService.Result raised =
            CommissionClaimService.raiseForAccount(new List<Id>{ claimId }, me.accountId);
        result.ok = raised.raised > 0;
        result.message = result.ok
            ? CLAIM_SENT
            : (raised.problems.isEmpty() ? raised.summary : raised.problems[0]);
        return result;
    }

    // ---------------------------------------------------------------- how a row reads

    private static Row rowOf(Commission_Claim__c claim) {
        Row row = new Row();
        row.id = claim.Id;
        row.reference = claim.Name;
        row.project = claim.Project__c == null ? null : claim.Project__r.Name;
        row.unit = claim.Unit__c == null ? null : claim.Unit__r.Name;
        row.buyer = claim.Opportunity__c == null || claim.Opportunity__r.AccountId == null
            ? null : claim.Opportunity__r.Account.Name;
        row.salesperson = claim.Opportunity__c == null ? null : claim.Opportunity__r.Sales_Member__r.Name;
        row.soId = claim.Opportunity__c == null ? null : String.valueOf(claim.Opportunity__c);
        row.purchasePrice = money(claim.Commissionable_Amount__c);
        row.commission = money(claim.Expected_Commission__c);
        row.stage = claim.Commission_Stage__c;
        row.claimedOn = dateText(claim.Claim_Date__c);
        row.paidOn = dateText(claim.Payment_Date__c);
        row.paymentReference = claim.Payment_Reference__c;

        String status = claim.Claim_Status__c;
        Boolean sentBack = status == ELIGIBLE && String.isNotBlank(claim.Rejection_Reason__c);
        row.status = sentBack ? SHOW_REJECTED : status;
        row.rejectedReason = sentBack ? claim.Rejection_Reason__c : null;
        // a commission nobody has asked for can be claimed, and so can one that came back
        row.canClaim = status == ELIGIBLE;
        return row;
    }

    private static Decimal value(Decimal amount) {
        return amount == null ? 0 : amount;
    }

    private static String money(Decimal amount) {
        return amount == null ? null : 'LKR ' + amount.setScale(2).format();
    }

    private static String dateText(Date day) {
        return day == null ? null : DateTime.newInstance(day, Time.newInstance(0,0,0,0)).format('dd MMM yyyy');
    }
}