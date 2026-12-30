/**
 * Raising a commission claim.
 *
 * The engine writes a claim as Eligible: the money has fallen due and nobody has asked for it yet.
 * Raising the claim is the payee saying "I want this paid", which moves it to Claimed and sends it
 * on to Finance. A designation whose claim mode is Auto, such as the Referral fee, is raised by the
 * engine itself and is never claimed by hand; only the bell that tells Finance it is waiting for a
 * decision is rung through here.
 *
 * Runs WITH sharing on purpose: a person may only raise a claim they are allowed to see.
 */
public with sharing class CommissionClaimService {

    @TestVisible private static final String CLAIM_NOT_FOUND =
        'This claim could not be opened. Refresh the page and try again.';
    @TestVisible private static final String CLAIM_NOT_ELIGIBLE =
        '{0} cannot be claimed because it is {1}. Only a claim that is still Eligible can be raised.';
    @TestVisible private static final String CLAIM_AUTO_RAISED =
        '{0} is raised by the system and never claimed by hand.';
    @TestVisible private static final String CLAIM_NOT_YOURS =
        '{0} is owed to somebody else. A payee claims their own commission; a manager cannot claim for them.';
    @TestVisible private static final String CLAIM_REASON_NEEDED =
        'Enter why you are claiming {0} on somebody else\'s behalf. Finance may raise a claim for a payee, '
        + 'but the reason is kept with the claim.';
    @TestVisible private static final String CLAIM_NO_PAYEE =
        '{0} has nobody to pay yet. Set the payee on the claim before raising it.';
    @TestVisible private static final String NOTIFY_ONE =
        '{0} claimed {1} of commission';
    @TestVisible private static final String NOTIFY_MANY =
        '{0} commission claims were raised';
    @TestVisible private static final String NOTIFY_BODY_ONE =
        '{0} on {1}. It is waiting for Finance to approve it.';
    @TestVisible private static final String NOTIFY_BODY_MANY =
        'They are waiting for Finance to approve them.';
    @TestVisible private static final String NOTIFY_AUTO_ONE =
        '{0} of commission is due to {1}';
    @TestVisible private static final String NOTIFY_AUTO_MANY =
        '{0} commissions were raised automatically';
    @TestVisible private static final String NOTIFY_AUTO_BODY_ONE =
        '{0} on {1} was raised by the system and is waiting for Finance to approve it.';
    @TestVisible private static final String NOTIFY_AUTO_BODY_MANY =
        'They were raised by the system and are waiting for Finance to approve them.';
    @TestVisible private static final String CLAIM_NOT_THE_PARTNERS =
        '{0} is not owed to your company.';
    @TestVisible private static final String CLAIM_NOTHING_TO_DO =
        'Nothing to raise: every claim you chose has already been claimed.';

    private static final String ELIGIBLE = 'Eligible';
    private static final String CLAIMED = 'Claimed';
    private static final String AUTO = 'Auto';

    /** What the screen is told after a button press. */
    public class Result {
        @AuraEnabled public Integer raised;
        @AuraEnabled public List<String> problems = new List<String>();
        @AuraEnabled public String summary;
    }

    /**
     * What the button should say and whether it can be pressed, for the claims the user has open.
     */
    @AuraEnabled(cacheable=true)
    public static Result preview(List<Id> claimIds) {
        return check(load(claimIds), null);
    }

    /** Raises every claim that may be raised, and reports the ones that could not. */
    @AuraEnabled
    public static Result raise(List<Id> claimIds) {
        return raiseFor(claimIds, null);
    }

    /**
     * Raises the claims. A payee raises their own and needs no reason. Finance may raise one for a
     * payee, and then the reason is required and kept on the claim.
     */
    @AuraEnabled
    public static Result raiseFor(List<Id> claimIds, String onBehalfReason) {
        List<Commission_Claim__c> claims = load(claimIds);
        Result result = check(claims, onBehalfReason);
        if (result.raised == 0) {
            return result;
        }
        List<Commission_Claim__c> toSave = new List<Commission_Claim__c>();
        for (Commission_Claim__c claim : claims) {
            if (claim.Claim_Status__c == ELIGIBLE && problemWith(claim, onBehalfReason) == null) {
                Commission_Claim__c change = new Commission_Claim__c(
                    Id = claim.Id,
                    Claim_Status__c = CLAIMED,
                    Claim_Date__c = Date.today(),
                    Claimed_By__c = UserInfo.getUserId());
                if (claim.Claimant__c != UserInfo.getUserId()) {
                    change.Claim_Reason__c = onBehalfReason;
                }
                // a fresh claim carries no stale rejection
                change.Rejection_Reason__c = null;
                toSave.add(change);
            }
        }
        if (!toSave.isEmpty()) {
            Database.update(toSave, true, AccessLevel.USER_MODE);
            tellFinance(toSave);
        }
        return result;
    }

    /**
     * Tells Finance a claim is waiting for them. Nothing here may stop a claim being raised: the money
     * matters and the bell does not, so a failure to notify is swallowed and logged.
     */
    @TestVisible
    private static void tellFinance(List<Commission_Claim__c> raised) {
        new FinanceBell().ring(idsOf(raised), true, false);
    }

    /**
     * Tells Finance about the claims the engine raised on its own. The Referral fee is claimed the
     * moment the sale is signed, so nobody presses a button and nobody would otherwise be told that a
     * decision is waiting. Only the claims that came out Claimed are announced.
     */
    public static void tellFinanceOfAutoClaims(List<Commission_Claim__c> claims) {
        Set<Id> ids = new Set<Id>();
        if (claims != null) {
            for (Commission_Claim__c claim : claims) {
                if (claim.Id != null && claim.Claim_Status__c == CLAIMED) {
                    ids.add(claim.Id);
                }
            }
        }
        new FinanceBell().ring(ids, false, true);
    }

    private static Set<Id> idsOf(List<Commission_Claim__c> claims) {
        Set<Id> ids = new Set<Id>();
        if (claims != null) {
            for (Commission_Claim__c claim : claims) {
                if (claim.Id != null) {
                    ids.add(claim.Id);
                }
            }
        }
        return ids;
    }

    /**
     * The bell that tells Finance a claim is waiting for them.
     *
     * Runs WITHOUT sharing on purpose. The claim belongs to the person it pays, and whoever's save
     * brought it about - a channel partner claiming from the portal, or a sales person filling in the
     * signing date - usually holds no share on it at all. Read as that person the row simply would not
     * come back, and Finance would be told nothing.
     */
    private without sharing class FinanceBell {
        private void ring(Set<Id> ids, Boolean skipTheRaiser, Boolean raisedBySystem) {
            try {
                if (ids == null || ids.isEmpty()) {
                    return;
                }
                List<Commission_Claim__c> rows = [
                    SELECT Id, Name, Expected_Commission__c, Designation_Label__c,
                           Opportunity__r.Name, Claimant__r.Name, Payee_Account__r.Name
                    FROM Commission_Claim__c WHERE Id IN :ids WITH SYSTEM_MODE];
                if (rows.isEmpty()) {
                    return;
                }
                Set<Id> financeIds = new Set<Id>();
                for (User person : CommissionAccess.usersWho(CommissionAccess.CONFIGURE)) {
                    financeIds.add(person.Id);
                }
                // the person who raised it does not need telling. A claim the system raised was nobody's
                // doing, so there everybody in Finance hears about it.
                if (skipTheRaiser) {
                    financeIds.remove(UserInfo.getUserId());
                }
                if (financeIds.isEmpty()) {
                    return;
                }
                String title;
                String body;
                Id target;
                if (rows.size() == 1) {
                    Commission_Claim__c one = rows[0];
                    String who = one.Claimant__r.Name != null
                        ? one.Claimant__r.Name
                        : String.valueOf(one.Payee_Account__r.Name);
                    String money = CommissionFormat.numberText(one.Expected_Commission__c);
                    title = raisedBySystem
                        ? fill(NOTIFY_AUTO_ONE, new List<String>{ money, who })
                        : fill(NOTIFY_ONE, new List<String>{ who, money });
                    body = fill(raisedBySystem ? NOTIFY_AUTO_BODY_ONE : NOTIFY_BODY_ONE,
                        new List<String>{ one.Designation_Label__c, String.valueOf(one.Opportunity__r.Name) });
                    target = one.Id;
                } else {
                    title = fill(raisedBySystem ? NOTIFY_AUTO_MANY : NOTIFY_MANY,
                        new List<String>{ String.valueOf(rows.size()) });
                    body = raisedBySystem ? NOTIFY_AUTO_BODY_MANY : NOTIFY_BODY_MANY;
                    target = rows[0].Id;
                }
                CommissionNotifier.sendAbout(financeIds, title, body, target);
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR, '>>> [Commission] Finance was not notified: ' + e.getMessage());
            }
        }
    }

    /**
     * A channel partner raising their own claim from the portal. The partner is not a user of ours, so
     * the usual "only the payee may claim" rule cannot apply: instead the claim must be owed to the
     * account the portal session belongs to, which the caller has already established.
     *
     * Runs without the capability check on purpose - the account match IS the check.
     */
    public static Result raiseForAccount(List<Id> claimIds, Id partnerAccountId) {
        return new PartnerClaim().raise(claimIds, partnerAccountId);
    }

    /**
     * A channel partner has no share on their own commission record - the record belongs to the
     * business, not to them. So the portal path runs without sharing, and the check that the claim is
     * owed to their account is what stands in place of it.
     */
    private without sharing class PartnerClaim {
        private Result raise(List<Id> claimIds, Id partnerAccountId) {
        Result result = new Result();
        result.raised = 0;
        if (claimIds == null || claimIds.isEmpty() || partnerAccountId == null) {
            result.problems.add(CLAIM_NOT_FOUND);
            result.summary = CLAIM_NOT_FOUND;
            return result;
        }
        List<Commission_Claim__c> claims = [
            SELECT Id, Name, Designation__c, Designation_Label__c, Claim_Status__c,
                   Claimant__c, Payee_Account__c, Expected_Commission__c, Claimed_By__c
            FROM Commission_Claim__c
            WHERE Id IN :claimIds
            WITH SYSTEM_MODE];
        List<Commission_Claim__c> toSave = new List<Commission_Claim__c>();
        for (Commission_Claim__c claim : claims) {
            String name = claim.Name + ' (' + claim.Designation_Label__c + ')';
            if (claim.Payee_Account__c != partnerAccountId) {
                result.problems.add(fill(CLAIM_NOT_THE_PARTNERS, new List<String>{ name }));
                continue;
            }
            if (isAuto(claim.Designation__c)) {
                result.problems.add(fill(CLAIM_AUTO_RAISED, new List<String>{ name }));
                continue;
            }
            if (claim.Claim_Status__c != ELIGIBLE) {
                result.problems.add(fill(CLAIM_NOT_ELIGIBLE,
                    new List<String>{ name, claim.Claim_Status__c }));
                continue;
            }
            toSave.add(new Commission_Claim__c(
                Id = claim.Id,
                Claim_Status__c = CLAIMED,
                Claim_Date__c = Date.today(),
                Claimed_By__c = UserInfo.getUserId(),
                Rejection_Reason__c = null));
            result.raised++;
        }
        if (!toSave.isEmpty()) {
            Database.update(toSave, true, AccessLevel.SYSTEM_MODE);
            tellFinance(toSave);
        }
        result.summary = summaryOf(result, claims.size());
        return result;
        }
    }

    // ---------------------------------------------------------------- the rules

    private static List<Commission_Claim__c> load(List<Id> claimIds) {
        if (claimIds == null || claimIds.isEmpty()) {
            return new List<Commission_Claim__c>();
        }
        return [
            SELECT Id, Name, Designation__c, Designation_Label__c, Claim_Status__c,
                   Claimant__c, Payee_Account__c, Expected_Commission__c, Claimed_By__c
            FROM Commission_Claim__c
            WHERE Id IN :claimIds
            WITH USER_MODE
        ];
    }

    /** Counts what can be raised and writes a sentence for everything that cannot. */
    private static Result check(List<Commission_Claim__c> claims, String onBehalfReason) {
        Result result = new Result();
        result.raised = 0;
        if (claims.isEmpty()) {
            result.problems.add(CLAIM_NOT_FOUND);
            result.summary = CLAIM_NOT_FOUND;
            return result;
        }
        for (Commission_Claim__c claim : claims) {
            String problem = problemWith(claim, onBehalfReason);
            if (problem != null) {
                result.problems.add(problem);
            } else {
                result.raised++;
            }
        }
        result.summary = summaryOf(result, claims.size());
        return result;
    }

    /** The reason this one claim cannot be raised, or null when it can. */
    private static String problemWith(Commission_Claim__c claim, String onBehalfReason) {
        String name = claim.Designation_Label__c != null
            ? claim.Name + ' (' + claim.Designation_Label__c + ')'
            : claim.Name;
        if (isAuto(claim.Designation__c)) {
            return fill(CLAIM_AUTO_RAISED, new List<String>{ name });
        }
        if (claim.Claim_Status__c != ELIGIBLE) {
            return fill(CLAIM_NOT_ELIGIBLE, new List<String>{ name, claim.Claim_Status__c });
        }
        if (claim.Claimant__c == null && claim.Payee_Account__c == null) {
            return fill(CLAIM_NO_PAYEE, new List<String>{ name });
        }
        // A payee raises their own commission. Nobody else may, except Finance, who may raise one on a
        // payee's behalf - and then the reason is required and kept with the claim.
        Boolean mine = claim.Claimant__c == UserInfo.getUserId();
        if (!mine) {
            Boolean finance = CommissionAccess.can(CommissionAccess.CONFIGURE)
                || CommissionAccess.can(CommissionAccess.APPROVE);
            if (!finance) {
                return fill(CLAIM_NOT_YOURS, new List<String>{ name });
            }
            if (String.isBlank(onBehalfReason)) {
                return fill(CLAIM_REASON_NEEDED, new List<String>{ name });
            }
        }
        return null;
    }

    private static Boolean isAuto(String designation) {
        CommissionDto.Designation entry = CommissionCatalog.designationByKey().get(designation);
        return entry != null && entry.claimMode == AUTO;
    }

    private static String summaryOf(Result result, Integer total) {
        if (result.raised == 0) {
            return CLAIM_NOTHING_TO_DO;
        }
        if (result.raised == 1 && total == 1) {
            return 'This claim will be sent to Finance.';
        }
        return result.raised + ' of ' + total + ' claims will be sent to Finance.';
    }

    private static String fill(String text, List<String> parts) {
        return String.format(text, parts);
    }
}