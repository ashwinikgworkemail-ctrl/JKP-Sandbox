/**
 * Finance approving, rejecting and releasing a commission claim.
 *
 * The path is fixed by the requirement and nothing may skip a step:
 *     Claimed  ->  Approved  ->  Payment Released
 *     Claimed  ->  Rejected  ->  back to Eligible, so the payee can claim again
 *
 * The Chief Commercial Officer approves the configuration, not the payout. A claim is Finance's
 * decision alone.
 *
 * Runs WITHOUT sharing, deliberately, and the capability check below is what stands in its place.
 *
 * A claim belongs to the person it pays, so under the usual sharing rules Finance could read a claim but
 * not write to it, and approving would fail. The alternative was to give Finance the right to modify every
 * commission record in the business, which reaches far wider than this screen. Confining the elevated
 * access to this one class is narrower: nothing here runs until the caller is shown to hold the Finance
 * capability, and outside this class the ordinary sharing rules still apply to every claim.
 */
public without sharing class CommissionApprovalService {

    @TestVisible private static final String NOT_FINANCE =
        'Only Finance can approve, reject or release a commission claim.';
    @TestVisible private static final String NOT_CLAIMED =
        '{0} is {1}. Only a claim that has been Claimed can be approved or rejected.';
    @TestVisible private static final String NOT_APPROVED =
        '{0} is {1}. Only an approved claim can be released for payment.';
    @TestVisible private static final String OWN_CLAIM =
        '{0} was claimed by you. The person who approves a payout can never be the person who claimed it.';
    @TestVisible private static final String REASON_NEEDED =
        'Enter the reason for rejecting {0}. The payee is shown this reason when the claim goes back to them.';
    @TestVisible private static final String REFERENCE_NEEDED =
        'Enter the payment reference for {0}. A payout is never released without one.';
    @TestVisible private static final String OVER_CAP =
        '{0} cannot be paid. {1} has already been approved or released for this designation on this sale, '
        + 'and the whole commission earned is only {2}. The total paid can never pass what was earned.';
    @TestVisible private static final String NOTHING_CHOSEN =
        'Choose at least one claim.';

    private static final String ELIGIBLE = 'Eligible';
    private static final String CLAIMED = 'Claimed';
    private static final String APPROVED = 'Approved';
    private static final String REJECTED = 'Rejected';
    private static final String RELEASED = 'Payment Released';
    private static final String PAY_PENDING = 'Pending';
    private static final String PAY_PAID = 'Paid';

    public class Result {
        @AuraEnabled public Integer done = 0;
        @AuraEnabled public List<String> problems = new List<String>();
        @AuraEnabled public String summary;
    }

    // ---------------------------------------------------------------- the three decisions

    /** Finance passes the claim. It is then waiting to be paid. */
    @AuraEnabled
    public static Result approve(List<Id> claimIds, Decimal approvedAmount) {
        return act(claimIds, APPROVED, null, null, approvedAmount);
    }

    /** Finance turns the claim down. It goes back to the payee with the reason. */
    @AuraEnabled
    public static Result reject(List<Id> claimIds, String reason) {
        return act(claimIds, REJECTED, reason, null, null);
    }

    /** Finance records that the money has gone out. */
    @AuraEnabled
    public static Result release(List<Id> claimIds, String paymentReference, Date paidOn) {
        return act(claimIds, RELEASED, null, paymentReference, null, paidOn);
    }

    private static Result act(List<Id> ids, String decision, String reason,
            String reference, Decimal approvedAmount) {
        return act(ids, decision, reason, reference, approvedAmount, null);
    }

    private static Result act(List<Id> ids, String decision, String reason,
            String reference, Decimal approvedAmount, Date paidOn) {
        Result result = new Result();
        if (ids == null || ids.isEmpty()) {
            result.problems.add(NOTHING_CHOSEN);
            result.summary = NOTHING_CHOSEN;
            return result;
        }
        if (!CommissionAccess.can(CommissionAccess.CONFIGURE)
                && !CommissionAccess.can(CommissionAccess.APPROVE)) {
            result.problems.add(NOT_FINANCE);
            result.summary = NOT_FINANCE;
            return result;
        }
        List<Commission_Claim__c> claims = [
            SELECT Id, Name, Opportunity__c, Designation__c, Designation_Label__c, Claim_Status__c, Payment_Status__c,
                   Claimant__c, Claimed_By__c, Expected_Commission__c, Approved_Amount__c,
                   Calculated_Commission__c
            FROM Commission_Claim__c
            WHERE Id IN :ids
            WITH SYSTEM_MODE
        ];
        Map<String, Decimal> committedOn = alreadyCommitted(claims);

        List<Commission_Claim__c> toSave = new List<Commission_Claim__c>();
        for (Commission_Claim__c claim : claims) {
            String problem = problemWith(claim, decision, reason, reference, committedOn);
            if (problem != null) {
                result.problems.add(problem);
                continue;
            }
            toSave.add(stamped(claim, decision, reason, reference, approvedAmount, paidOn));
            result.done++;
        }
        if (!toSave.isEmpty()) {
            Database.update(toSave, true, AccessLevel.SYSTEM_MODE);
        }
        result.summary = summaryOf(result, claims.size(), decision);
        return result;
    }

    // ---------------------------------------------------------------- the rules

    private static String problemWith(Commission_Claim__c claim, String decision, String reason,
            String reference, Map<String, Decimal> committedOn) {
        String name = claim.Name + ' (' + claim.Designation_Label__c + ')';

        if (decision == RELEASED) {
            if (claim.Claim_Status__c != APPROVED) {
                return fill(NOT_APPROVED, new List<String>{ name, claim.Claim_Status__c });
            }
            if (String.isBlank(reference)) {
                return fill(REFERENCE_NEEDED, new List<String>{ name });
            }
            return capProblem(claim, name, committedOn);
        }

        if (claim.Claim_Status__c != CLAIMED) {
            return fill(NOT_CLAIMED, new List<String>{ name, claim.Claim_Status__c });
        }
        // The approver is never the claimant. Whoever actually pressed the claim button counts,
        // because Finance may claim on a payee's behalf and must not then pass their own claim.
        Id raisedBy = claim.Claimed_By__c != null ? claim.Claimed_By__c : claim.Claimant__c;
        if (raisedBy == UserInfo.getUserId()) {
            return fill(OWN_CLAIM, new List<String>{ name });
        }
        if (decision == REJECTED && String.isBlank(reason)) {
            return fill(REASON_NEEDED, new List<String>{ name });
        }
        if (decision == APPROVED) {
            return capProblem(claim, name, committedOn);
        }
        return null;
    }

    /**
     * The total commission committed against one sale can never pass what the sale earns.
     * Checked when the claim is approved and again when it is released, as the requirement asks.
     */
    private static String capProblem(Commission_Claim__c claim, String name, Map<String, Decimal> committedOn) {
        // The ceiling is what this designation actually earned on this sale, not the sale value:
        // the stages of one fee can never add up to more than the fee.
        Decimal ceiling = claim.Calculated_Commission__c;
        if (ceiling == null || ceiling <= 0) {
            return null;
        }
        Decimal amount = claim.Approved_Amount__c != null
            ? claim.Approved_Amount__c : claim.Expected_Commission__c;
        if (amount == null) {
            return null;
        }
        String key = keyOf(claim.Opportunity__c, claim.Designation__c);
        Decimal committed = committedOn.containsKey(key) ? committedOn.get(key) : 0;
        // compared as money, never as a rounded percentage: rounding hides a real overpayment
        return (committed + amount) > ceiling
            ? fill(OVER_CAP, new List<String>{
                  name, CommissionFormat.numberText(committed), CommissionFormat.numberText(ceiling) })
            : null;
    }

    private static String keyOf(Id saleId, String designation) {
        return String.valueOf(saleId) + '|' + designation;
    }

    /**
     * What is already approved or released for each sale and designation, not counting the claims in
     * hand. This is what a new approval is measured against.
     */
    private static Map<String, Decimal> alreadyCommitted(List<Commission_Claim__c> claims) {
        Set<Id> saleIds = new Set<Id>();
        Set<Id> hand = new Set<Id>();
        for (Commission_Claim__c claim : claims) {
            saleIds.add(claim.Opportunity__c);
            hand.add(claim.Id);
        }
        Map<String, Decimal> committed = new Map<String, Decimal>();
        if (saleIds.isEmpty()) {
            return committed;
        }
        for (Commission_Claim__c other : [
                SELECT Opportunity__c, Designation__c, Expected_Commission__c, Approved_Amount__c
                FROM Commission_Claim__c
                WHERE Opportunity__c IN :saleIds
                  AND Id NOT IN :hand
                  AND Claim_Status__c IN (:APPROVED, :RELEASED)
                WITH SYSTEM_MODE]) {
            Decimal amount = other.Approved_Amount__c != null
                ? other.Approved_Amount__c : other.Expected_Commission__c;
            String key = keyOf(other.Opportunity__c, other.Designation__c);
            Decimal running = committed.containsKey(key) ? committed.get(key) : 0;
            committed.put(key, running + (amount == null ? 0 : amount));
        }
        return committed;
    }

    private static Commission_Claim__c stamped(Commission_Claim__c claim, String decision,
            String reason, String reference, Decimal approvedAmount, Date paidOn) {
        Commission_Claim__c change = new Commission_Claim__c(Id = claim.Id);
        if (decision == APPROVED) {
            change.Claim_Status__c = APPROVED;
            change.Payment_Status__c = PAY_PENDING;
            change.Approved_Amount__c = approvedAmount != null ? approvedAmount : claim.Expected_Commission__c;
            change.Approved_By__c = UserInfo.getUserId();
            change.Approved_On__c = System.now();
            change.Rejection_Reason__c = null;
        } else if (decision == REJECTED) {
            // Back to the payee, not a dead end: they can claim again once the reason is dealt with.
            change.Claim_Status__c = ELIGIBLE;
            change.Payment_Status__c = 'Not Due';
            change.Rejection_Reason__c = reason;
            change.Approved_By__c = UserInfo.getUserId();
            change.Approved_On__c = System.now();
            change.Claim_Date__c = null;
            change.Claimed_By__c = null;
        } else if (decision == RELEASED) {
            change.Claim_Status__c = RELEASED;
            change.Payment_Status__c = PAY_PAID;
            change.Payment_Reference__c = reference;
            change.Payment_Date__c = paidOn != null ? paidOn : Date.today();
        }
        return change;
    }

    private static String summaryOf(Result result, Integer total, String decision) {
        if (result.done == 0) {
            return 'Nothing was ' + wordFor(decision) + '.';
        }
        if (result.done == total) {
            return total == 1
                ? 'The claim was ' + wordFor(decision) + '.'
                : total + ' claims were ' + wordFor(decision) + '.';
        }
        return result.done + ' of ' + total + ' claims were ' + wordFor(decision) + '.';
    }

    private static String wordFor(String decision) {
        if (decision == APPROVED) {
            return 'approved';
        }
        if (decision == REJECTED) {
            return 'sent back to the payee';
        }
        return 'released for payment';
    }

    private static String fill(String text, List<String> parts) {
        return String.format(text, parts);
    }
}