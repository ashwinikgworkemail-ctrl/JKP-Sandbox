/**
 * Turns an approved commission configuration into money owed.
 *
 * A payout event on a sale -- today the SPA signing date or the handover date being filled in --
 * makes this class work out what every paid designation has earned on that sale, and write one
 * Commission Claim per designation per stage. It never writes the same claim twice: every claim
 * carries a key made of the sale, the designation, the configuration lineage, the stage and the
 * event, and the claims are upserted on that key.
 *
 * What it does NOT do yet, and what the claims therefore assume:
 *  - the exceed rate is applied as MARGINAL: the part of a sale beyond the target earns it. A
 *    configuration set to Retrospective, where passing the target re-rates every earlier sale in the
 *    period, still needs the re-rating pass that tops up what was already paid.
 *  - nothing is reversed. A cancelled sale leaves its claims standing.
 *  - a sale with no channel partner and no referrer named on it earns neither of those commissions.
 *  - where the configuration says the channel partner's contract carries a target, the partner's own
 *    contract rates are used in place of the project's, when that contract has them.
 */
public without sharing class CommissionEngine {

    @TestVisible private static final String NO_PAYEE =
        'No payee could be worked out for this designation on this sale. Set the payee before the claim is paid.';
    @TestVisible private static final String NO_AMOUNT =
        'The sale has no total amount, so the commission could not be worked out. Fill the total on the opportunity and save it again.';
    @TestVisible private static final String NO_CONFIG =
        'No approved commission configuration of this project covers the date of this payout event.';

    private static final String TRIGGER_SPA = 'SPA_Signing';
    private static final String TRIGGER_HANDOVER = 'Handover';
    private static final String RELEASE_ALL = 'All At Initial';
    private static final String SPLIT_OWN = 'Own';
    private static final String SPLIT_SINGLE = 'Single';
    private static final String RATE_FLAT = 'Flat';
    private static final String STATUS_APPROVED = 'Approved';
    private static final String CP_EXTERNAL = 'CP_External';
    private static final String CONTRACT_COMPLETED = 'Completed';
    private static final String CLAIM_AUTO = 'Auto';
    private static final String CLAIM_ELIGIBLE = 'Eligible';
    private static final String CLAIM_CLAIMED = 'Claimed';

    /** Which opportunity field tells us an event has happened. */
    private static final Map<String, String> DATE_FIELD_OF_TRIGGER = new Map<String, String>{
        TRIGGER_SPA => 'SPA_Signed_Date__c',
        TRIGGER_HANDOVER => 'Handover_Date__c'
    };

    // ---------------------------------------------------------------- entry point

    /**
     * Called from the Opportunity trigger after the record is saved. Works out which payout
     * events have just happened and prices them.
     */
    public static void onOpportunityChange(List<Opportunity> records, Map<Id, Opportunity> oldMap) {
        Map<Id, Set<String>> fired = new Map<Id, Set<String>>();
        for (Opportunity record : records) {
            Opportunity before = oldMap == null ? null : oldMap.get(record.Id);
            for (String key : DATE_FIELD_OF_TRIGGER.keySet()) {
                String field = DATE_FIELD_OF_TRIGGER.get(key);
                Object now = record.get(field);
                Object was = before == null ? null : before.get(field);
                // the event happens when the date is filled in, not when it is changed or cleared
                if (now != null && was == null) {
                    if (!fired.containsKey(record.Id)) {
                        fired.put(record.Id, new Set<String>());
                    }
                    fired.get(record.Id).add(key);
                }
            }
        }
        if (!fired.isEmpty()) {
            run(fired);
        }
    }

    /** Prices the given payout events and writes the claims. Safe to call again with the same input. */
    public static void run(Map<Id, Set<String>> triggersByOpportunity) {
        if (triggersByOpportunity == null || triggersByOpportunity.isEmpty()) {
            return;
        }
        List<Opportunity> sales = [
            SELECT Id, Name, Project__c, Unit__c, AccountId,
                   SPA_Signed_Date__c, Handover_Date__c,
                   Total_Amount_Excluding_Tax__c, Total_Amount_Including_Tax__c,
                   Channel_Partner__c, Channel_Partner__r.Channel_Head__c, Referred_By__c, Sales_Member__c, CS_Member__c
            FROM Opportunity
            WHERE Id IN :triggersByOpportunity.keySet()
            WITH SYSTEM_MODE
        ];
        if (sales.isEmpty()) {
            return;
        }
        Map<Id, Commission_Config__c> configBySale = configsFor(sales, triggersByOpportunity);
        if (configBySale.isEmpty()) {
            return;
        }
        Map<Id, List<Commission_Rate__c>> ratesByConfig = ratesOf(configBySale.values());
        Map<Id, List<Commission_Stage__c>> stagesByConfig = stagesOf(configBySale.values());
        Map<Id, Id> managerOf = managersOf(sales);
        Map<Id, Decimal> baseBySale = new Map<Id, Decimal>();
        for (Opportunity sale : sales) {
            Commission_Config__c config = configBySale.get(sale.Id);
            if (config != null) {
                baseBySale.put(sale.Id, config.Price_Excludes_Tax__c == true
                    ? sale.Total_Amount_Excluding_Tax__c
                    : sale.Total_Amount_Including_Tax__c);
            }
        }
        // where every payee stands against their target, in one query for the whole batch
        Map<String, CommissionTargets.Position> positions =
            CommissionTargets.positionsFor(sales, configBySale, ratesByConfig, baseBySale);
        // the rates each channel partner has agreed in their own contract for the project, where they have any
        Map<String, List<Contract>> contractOfPartner = contractRates(sales);

        List<Commission_Claim__c> claims = new List<Commission_Claim__c>();
        Set<String> keysSeen = new Set<String>();
        for (Opportunity sale : sales) {
            Commission_Config__c config = configBySale.get(sale.Id);
            if (config == null) {
                continue;
            }
            for (String triggerKey : triggersByOpportunity.get(sale.Id)) {
                for (Commission_Claim__c claim : claimsFor(
                        sale, config, triggerKey, ratesByConfig.get(config.Id),
                        stagesByConfig.get(config.Id), managerOf, positions, contractOfPartner)) {
                    // an upsert that carries the same key twice fails the whole call, so keep one
                    if (keysSeen.add(claim.Claim_Key__c)) {
                        claims.add(claim);
                    }
                }
            }
        }
        if (!claims.isEmpty()) {
            Database.upsert(claims, Commission_Claim__c.Claim_Key__c, true, AccessLevel.SYSTEM_MODE);
            // A claim the system raised by itself was never asked for by a person, so the claim screen
            // never tells Finance about it. The Referral fee is one: it is claimed the moment the sale
            // signs and goes straight to a Finance decision, so the bell is rung from here.
            CommissionClaimService.tellFinanceOfAutoClaims(claims);
        }
    }

    // ---------------------------------------------------------------- which rules apply

    /**
     * The approved configuration of the sale's project whose period covers the date of the event.
     * Deliberately matched on the stored status and the period, never on Status Display: that is a
     * formula built on today, so a date filled in late would find nothing.
     */
    private static Map<Id, Commission_Config__c> configsFor(
            List<Opportunity> sales, Map<Id, Set<String>> triggersByOpportunity) {
        Set<Id> projectIds = new Set<Id>();
        Date earliest;
        Date latest;
        for (Opportunity sale : sales) {
            if (sale.Project__c == null) {
                continue;
            }
            projectIds.add(sale.Project__c);
            for (String triggerKey : triggersByOpportunity.get(sale.Id)) {
                Date eventOn = eventDate(sale, triggerKey);
                if (eventOn == null) {
                    continue;
                }
                earliest = (earliest == null || eventOn < earliest) ? eventOn : earliest;
                latest = (latest == null || eventOn > latest) ? eventOn : latest;
            }
        }
        Map<Id, Commission_Config__c> result = new Map<Id, Commission_Config__c>();
        if (projectIds.isEmpty() || earliest == null) {
            return result;
        }
        List<Commission_Config__c> configs = [
            SELECT Id, Project__c, Reference__c, Version__c, Start_Date__c, End_Date__c, Price_Excludes_Tax__c
            FROM Commission_Config__c
            WHERE Project__c IN :projectIds
              AND Status__c = :STATUS_APPROVED
              AND Start_Date__c <= :latest
              AND End_Date__c >= :earliest
            WITH SYSTEM_MODE
        ];
        for (Opportunity sale : sales) {
            for (String triggerKey : triggersByOpportunity.get(sale.Id)) {
                Date eventOn = eventDate(sale, triggerKey);
                if (eventOn == null) {
                    continue;
                }
                for (Commission_Config__c config : configs) {
                    if (config.Project__c == sale.Project__c
                            && config.Start_Date__c <= eventOn && config.End_Date__c >= eventOn) {
                        result.put(sale.Id, config);
                        break;
                    }
                }
            }
        }
        return result;
    }

    private static Date eventDate(Opportunity sale, String triggerKey) {
        String field = DATE_FIELD_OF_TRIGGER.get(triggerKey);
        return field == null ? null : (Date) sale.get(field);
    }

    private static Map<Id, List<Commission_Rate__c>> ratesOf(List<Commission_Config__c> configs) {
        Map<Id, List<Commission_Rate__c>> byConfig = new Map<Id, List<Commission_Rate__c>>();
        for (Commission_Rate__c rate : [
                SELECT Id, Config__c, Designation__c, Designation_Label__c, Rate_Type__c,
                       Current_Rate__c, Exceed_Rate__c, Flat_Amount__c, Split__c, Release_Mode__c,
                       Target__c, Target_Basis__c, Target_Period__c, Exceed_Mode__c
                FROM Commission_Rate__c
                WHERE Config__c IN :configs AND Active__c = true
                WITH SYSTEM_MODE]) {
            if (!byConfig.containsKey(rate.Config__c)) {
                byConfig.put(rate.Config__c, new List<Commission_Rate__c>());
            }
            byConfig.get(rate.Config__c).add(rate);
        }
        return byConfig;
    }

    private static Map<Id, List<Commission_Stage__c>> stagesOf(List<Commission_Config__c> configs) {
        Map<Id, List<Commission_Stage__c>> byConfig = new Map<Id, List<Commission_Stage__c>>();
        for (Commission_Stage__c stage : [
                SELECT Id, Config__c, Designation__c, Stage_Type__c, Release_Percent__c,
                       Trigger__c, Sequence__c
                FROM Commission_Stage__c
                WHERE Config__c IN :configs AND Active__c = true
                WITH SYSTEM_MODE
                ORDER BY Sequence__c NULLS LAST, Id]) {
            if (!byConfig.containsKey(stage.Config__c)) {
                byConfig.put(stage.Config__c, new List<Commission_Stage__c>());
            }
            byConfig.get(stage.Config__c).add(stage);
        }
        return byConfig;
    }

    // ---------------------------------------------------------------- the money

    /** One release of a commission: either a stage row of the configuration, or the single
        payment of a designation that is always paid in one go. */
    private class Release {
        Id stageId;
        String stageType;
        Decimal share;
        String triggerKey;
        String sortKey;
    }

    /** One claim per paid designation whose release is fired by this event. */
    private static List<Commission_Claim__c> claimsFor(
            Opportunity sale, Commission_Config__c config, String triggerKey,
            List<Commission_Rate__c> rates, List<Commission_Stage__c> stages,
            Map<Id, Id> managerOf, Map<String, CommissionTargets.Position> positions,
            Map<String, List<Contract>> contractOfPartner) {
        List<Commission_Claim__c> claims = new List<Commission_Claim__c>();
        if (rates == null) {
            return claims;
        }
        Decimal base = config.Price_Excludes_Tax__c == true
            ? sale.Total_Amount_Excluding_Tax__c
            : sale.Total_Amount_Including_Tax__c;
        Date eventOn = eventDate(sale, triggerKey);

        for (Commission_Rate__c rate : rates) {
            CommissionTargets.Position spot = positions.get(
                CommissionTargets.keyOf(sale.Id, rate.Designation__c));
            // A channel partner whose own contract names its rates is paid on those, not the project's
            Decimal currentRate = rate.Current_Rate__c;
            Decimal exceedRate = rate.Exceed_Rate__c;
            Contract agreed = contractRatesFor(rate, sale, contractOfPartner, eventOn);
            if (agreed != null) {
                currentRate = agreed.Commission_Current_Rate__c;
                exceedRate = agreed.Commission_Exceed_Rate__c;
            }
            Decimal earned = commissionOf(rate, base, spot, currentRate, exceedRate);
            if (earned == null) {
                continue;
            }
            List<Release> releases = releasesOf(rate, stages);
            if (releases.isEmpty()) {
                continue;
            }
            Map<String, Decimal> amountOf = allocate(earned, releases);
            for (Release release : releases) {
                if (release.triggerKey != triggerKey) {
                    continue;
                }
                Commission_Claim__c claim = new Commission_Claim__c(
                    Opportunity__c = sale.Id,
                    Unit__c = sale.Unit__c,
                    Project__c = sale.Project__c,
                    Designation__c = rate.Designation__c,
                    Designation_Label__c = rate.Designation_Label__c,
                    Config__c = config.Id,
                    Rate__c = rate.Id,
                    Stage__c = release.stageId,
                    Commissionable_Amount__c = base,
                    Commission_Rate__c = rate.Rate_Type__c == RATE_FLAT ? null : currentRate,
                    Calculated_Commission__c = earned,
                    Commission_Stage__c = release.stageType,
                    Stage_Payout__c = release.share,
                    Expected_Commission__c = amountOf.get(release.sortKey),
                    Claim_Status__c = CLAIM_ELIGIBLE,
                    Payment_Status__c = 'Not Due',
                    Eligibility_Date__c = eventOn,
                    Claim_Key__c = keyOf(sale, rate, config, release, triggerKey)
                );
                assignPayee(claim, rate, sale, managerOf);
                // A commission paid to somebody outside the business is only earned when that party is
                // actually on the sale. No channel partner means no agency brought it; no referrer means
                // nobody referred it. A fee can never be owed to a person nobody has named, so no claim
                // is written at all - not an unpayable one.
                if (paysAnOutsideParty(rate.Designation__c) && claim.Payee_Account__c == null) {
                    continue;
                }
                stampTarget(claim, rate, spot);
                // A designation whose claim mode is Auto is never claimed by a person: the Referral fee is
                // owed the moment the sale signs, so the claim is raised here and goes straight to Finance.
                if (isAutoClaimed(rate.Designation__c)) {
                    claim.Claim_Status__c = CLAIM_CLAIMED;
                    claim.Claim_Date__c = eventOn;
                }
                // A flat fee is owed whatever the sale was worth, so a missing total is only a
                // problem for a designation paid a percentage.
                if (base == null && rate.Rate_Type__c != RATE_FLAT) {
                    claim.Remarks__c = NO_AMOUNT;
                }
                claims.add(claim);
            }
        }
        return claims;
    }

    /**
     * The whole commission this designation earns on this sale, before it is split across releases.
     * Where the payee has passed their target, the part of the sale beyond it earns the exceed rate.
     * Both parts are added BEFORE rounding, and rounded once, so the releases still add back exactly.
     */
    private static Decimal commissionOf(Commission_Rate__c rate, Decimal base,
            CommissionTargets.Position spot, Decimal currentRate, Decimal exceedRate) {
        if (rate.Rate_Type__c == RATE_FLAT) {
            // a flat fee ignores the sale value entirely
            return rate.Flat_Amount__c;
        }
        if (base == null || currentRate == null) {
            return null;
        }
        if (spot == null || spot.target == null || exceedRate == null) {
            return (base * currentRate / 100).setScale(2, System.RoundingMode.HALF_UP);
        }
        Decimal raw = (spot.baseAtCurrent * currentRate / 100)
                    + (spot.baseAtExceed * exceedRate / 100);
        return raw.setScale(2, System.RoundingMode.HALF_UP);
    }

    /**
     * The completed contracts of the channel partners on these sales, for the sales' projects, that name a
     * commission %: by partner and project (contractKey), newest signed first. A sale by a partner's
     * executive is priced on the channel partner's (its head's) contract, as only channel partners hold
     * contracts. One query for the whole batch. Since December 2026 a partner holds one contract per project
     * (several for the same project too), each with that project's %; a contract without a project (made
     * before then) prices nothing.
     */
    private static Map<String, List<Contract>> contractRates(List<Opportunity> sales) {
        Set<Id> partnerIds = new Set<Id>();
        Set<Id> projectIds = new Set<Id>();
        for (Opportunity sale : sales) {
            if (sale.Project__c == null) {
                continue;
            }
            for (Id partnerId : contractHoldersOf(sale)) {
                partnerIds.add(partnerId);
                projectIds.add(sale.Project__c);
            }
        }
        Map<String, List<Contract>> byPartnerAndProject = new Map<String, List<Contract>>();
        if (partnerIds.isEmpty()) {
            return byPartnerAndProject;
        }
        for (Contract agreed : [
                SELECT Id, AccountId, Project__c, Commission_Current_Rate__c, Commission_Exceed_Rate__c, Signed_On__c,
                       Contract_Start__c, Contract_End__c
                FROM Contract
                WHERE AccountId IN :partnerIds
                  AND Project__c IN :projectIds
                  AND Contract_Stage__c = :CONTRACT_COMPLETED
                  AND Commission_Current_Rate__c != null
                WITH SYSTEM_MODE
                ORDER BY Signed_On__c DESC NULLS LAST, CreatedDate DESC]) {
            String key = contractKey(agreed.AccountId, agreed.Project__c);
            if (!byPartnerAndProject.containsKey(key)) {
                byPartnerAndProject.put(key, new List<Contract>());
            }
            byPartnerAndProject.get(key).add(agreed);
        }
        return byPartnerAndProject;
    }

    // Whose contract can price this sale: the partner on it, then their channel partner (an executive's head)
    private static List<Id> contractHoldersOf(Opportunity sale) {
        List<Id> holders = new List<Id>();
        if (sale.Channel_Partner__c != null) {
            holders.add(sale.Channel_Partner__c);
            if (sale.Channel_Partner__r != null && sale.Channel_Partner__r.Channel_Head__c != null) {
                holders.add(sale.Channel_Partner__r.Channel_Head__c);
            }
        }
        return holders;
    }

    private static String contractKey(Id partnerId, Id projectId) {
        return String.valueOf(partnerId) + ':' + String.valueOf(projectId);
    }

    /**
     * The contract whose rates should price this designation on this sale, or null to use the
     * project's own. Only the channel partner's percentage is paid this way, on their contract for the
     * sale's project: the one in force on the day the SPA was signed (else the payout's own day), or
     * failing that their newest. Where the configuration gives the partner a target, the contract must
     * name the exceed rate too: half a pair cannot price a sale past the target.
     */
    private static Contract contractRatesFor(Commission_Rate__c rate, Opportunity sale,
            Map<String, List<Contract>> contractOfPartner, Date eventOn) {
        if (rate.Designation__c != CP_EXTERNAL || rate.Rate_Type__c == RATE_FLAT || sale.Project__c == null) {
            return null;
        }
        Date onDay = sale.SPA_Signed_Date__c != null ? sale.SPA_Signed_Date__c : eventOn;
        for (Id partnerId : contractHoldersOf(sale)) {
            List<Contract> contracts = contractOfPartner.get(contractKey(partnerId, sale.Project__c));
            if (contracts == null) {
                continue;
            }
            List<Contract> usable = new List<Contract>();
            for (Contract agreed : contracts) {
                if (rate.Target__c == null || agreed.Commission_Exceed_Rate__c != null) {
                    usable.add(agreed);
                }
            }
            if (usable.isEmpty()) {
                continue;
            }
            for (Contract agreed : usable) {
                if (onDay != null && agreed.Contract_Start__c != null && agreed.Contract_Start__c <= onDay
                        && (agreed.Contract_End__c == null || agreed.Contract_End__c >= onDay)) {
                    return agreed;
                }
            }
            return usable[0];
        }
        return null;
    }

    /** Writes down how the rate was decided, so the payment can be explained without re-deriving it. */
    private static void stampTarget(Commission_Claim__c claim, Commission_Rate__c rate,
            CommissionTargets.Position spot) {
        if (spot == null) {
            return;
        }
        claim.Credit_Date__c = spot.creditDate;
        claim.Target_Period_Key__c = spot.periodKey;
        claim.Rate_Band__c = spot.band;
        claim.Target_Basis_Of_Claim__c = rate.Target_Basis__c;
        claim.Target_Applied__c = spot.target;
        claim.Achieved_Before__c = spot.achievedBefore;
        claim.Base_At_Current_Rate__c = spot.baseAtCurrent;
        claim.Base_At_Exceed_Rate__c = spot.baseAtExceed;
        claim.Exceed_Rate_Applied__c = spot.baseAtExceed > 0 ? rate.Exceed_Rate__c : null;
        // every original claim is the head of its own payout chain; a top up later points back at it
        claim.Payout_Key__c = claim.Claim_Key__c;
    }

    /**
     * How this designation is released. Three different shapes:
     *  - Single: never split. One payment of the whole fee at the designation's own fixed event,
     *    whatever stages the configuration holds. The Referral fee works this way.
     *  - Own: the designation's own stage rows. With "all at the initial event" it keeps only the
     *    Initial one and that takes the whole fee.
     *  - Shared: the stage rows of the configuration that belong to no designation.
     */
    private static List<Release> releasesOf(Commission_Rate__c rate, List<Commission_Stage__c> stages) {
        List<Release> releases = new List<Release>();
        CommissionDto.Designation entry = CommissionCatalog.designationByKey().get(rate.Designation__c);
        String split = rate.Split__c != null ? rate.Split__c : (entry == null ? null : entry.split);

        if (split == SPLIT_SINGLE) {
            String fixedTrigger = entry == null ? null : entry.fixedTrigger;
            if (String.isBlank(fixedTrigger)) {
                return releases;
            }
            Release only = new Release();
            only.stageId = null;
            only.stageType = 'Initial';
            only.share = 100;
            only.triggerKey = fixedTrigger;
            only.sortKey = 'single';
            releases.add(only);
            return releases;
        }

        Boolean ownSplit = split == SPLIT_OWN;
        List<Commission_Stage__c> mine = new List<Commission_Stage__c>();
        for (Commission_Stage__c stage : stages == null ? new List<Commission_Stage__c>() : stages) {
            Boolean isMine = ownSplit
                ? stage.Designation__c == rate.Designation__c
                : stage.Designation__c == null;
            if (!isMine) {
                continue;
            }
            // "all at the initial event" means one payment, whatever else is configured
            if (ownSplit && rate.Release_Mode__c == RELEASE_ALL && stage.Stage_Type__c != 'Initial') {
                continue;
            }
            mine.add(stage);
        }
        for (Commission_Stage__c stage : mine) {
            Release release = new Release();
            release.stageId = stage.Id;
            release.stageType = stage.Stage_Type__c;
            // a designation left with one stage takes the whole fee, whatever the row says
            release.share = mine.size() == 1 ? 100 : stage.Release_Percent__c;
            release.triggerKey = stage.Trigger__c;
            release.sortKey = String.valueOf(stage.Id);
            releases.add(release);
        }
        return releases;
    }

    /**
     * Cuts the commission into its releases. The last one is given whatever is left rather than
     * its own percentage, so the releases always add back to the commission exactly.
     */
    private static Map<String, Decimal> allocate(Decimal earned, List<Release> releases) {
        Map<String, Decimal> byRelease = new Map<String, Decimal>();
        if (earned == null) {
            return byRelease;
        }
        Decimal left = earned;
        for (Integer i = 0; i < releases.size(); i++) {
            Release release = releases[i];
            Decimal amount;
            if (i == releases.size() - 1) {
                amount = left;
            } else {
                amount = release.share == null
                    ? 0
                    : (earned * release.share / 100).setScale(2, System.RoundingMode.HALF_UP);
                left -= amount;
            }
            byRelease.put(release.sortKey, amount);
        }
        return byRelease;
    }

    // ---------------------------------------------------------------- who is paid

    /**
     * The fingerprint that makes a payout impossible to write twice. It carries the configuration
     * LINEAGE, never the version: a correction makes a new version of the same lineage and must
     * correct the claim, not add a second one. It leaves out the payee, which can be re-pointed.
     */
    private static String keyOf(Opportunity sale, Commission_Rate__c rate,
            Commission_Config__c config, Release release, String triggerKey) {
        return String.join(new List<String>{
            String.valueOf(sale.Id).left(15),
            rate.Designation__c,
            config.Reference__c,
            release.stageType,
            triggerKey,
            release.sortKey
        }, '|');
    }

    /**
     * Where the payee comes from depends on the designation. A channel partner and a referrer are
     * accounts; everyone else is one of our own users.
     */
    private static void assignPayee(Commission_Claim__c claim, Commission_Rate__c rate,
            Opportunity sale, Map<Id, Id> managerOf) {
        String designation = rate.Designation__c;
        if (designation == 'CP_External') {
            claim.Payee_Account__c = sale.Channel_Partner__c;
        } else if (designation == 'Referrer') {
            claim.Payee_Account__c = sale.Referred_By__c;
        } else if (designation == 'Sales_Advisor') {
            claim.Claimant__c = sale.Sales_Member__c;
        } else if (designation == 'Customer_Service') {
            claim.Claimant__c = sale.CS_Member__c;
        } else if (designation == 'Senior_Manager_Advisor') {
            claim.Claimant__c = managerOf.get(sale.Sales_Member__c);
        } else if (designation == 'Senior_Manager_CS') {
            claim.Claimant__c = managerOf.get(sale.CS_Member__c);
        }
        // The claim belongs to the person it pays. Without this the owner would be whoever happened to
        // save the opportunity, and on a Private object that person's colleague could not see their own
        // commission at all. A claim paid to an account has no user to own it, so Finance keeps it.
        if (claim.Claimant__c != null) {
            claim.OwnerId = claim.Claimant__c;
        }
        // CP Internal has no field on the sale saying which of our people handled the partner,
        // so its claim is written with the money but without a payee for someone to set.
        if (claim.Payee_Account__c == null && claim.Claimant__c == null) {
            claim.Remarks__c = NO_PAYEE;
        }
    }

    /** True when the designation's claim is raised by the system instead of by a person. */
    private static Boolean isAutoClaimed(String designation) {
        CommissionDto.Designation entry = CommissionCatalog.designationByKey().get(designation);
        return entry != null && entry.claimMode == CLAIM_AUTO;
    }

    /** True where the designation is paid to an account rather than to one of our own people. */
    private static Boolean paysAnOutsideParty(String designation) {
        return designation == 'CP_External' || designation == 'Referrer';
    }

    /** The manager of each person who could earn on these sales, for the Senior Manager rows. */
    private static Map<Id, Id> managersOf(List<Opportunity> sales) {
        Set<Id> userIds = new Set<Id>();
        for (Opportunity sale : sales) {
            if (sale.Sales_Member__c != null) {
                userIds.add(sale.Sales_Member__c);
            }
            if (sale.CS_Member__c != null) {
                userIds.add(sale.CS_Member__c);
            }
        }
        Map<Id, Id> managerOf = new Map<Id, Id>();
        if (userIds.isEmpty()) {
            return managerOf;
        }
        for (User person : [SELECT Id, ManagerId FROM User WHERE Id IN :userIds WITH SYSTEM_MODE]) {
            managerOf.put(person.Id, person.ManagerId);
        }
        return managerOf;
    }
}