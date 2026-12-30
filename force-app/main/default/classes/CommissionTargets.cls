/**
 * Where a payee stands against their target, and which rate that earns them on one sale.
 *
 * A target is measured over a period and across many sales, but a sale is priced on its own. So before
 * pricing, this works out what the payee had already sold in that period, and splits the sale between the
 * rate below the target and the rate beyond it.
 *
 * Every sale counts on ONE day: the day its SPA was signed. Not the day each payout event happened. If the
 * Initial claim of a sale were measured on the SPA date and the Final claim on the handover date, the two
 * could land in different periods, be priced at different rates, and the payment cap would then refuse the
 * later one for good.
 */
public without sharing class CommissionTargets {

    private static final String BAND_NONE = 'No Target';
    private static final String BAND_CURRENT = 'Current';
    private static final String BAND_EXCEED = 'Exceed';
    private static final String BAND_SPLIT = 'Split';
    private static final String BASIS_UNITS = 'Units';
    private static final String PERIOD_CONFIG = 'Configuration Period';

    /** Where one payee stood on one sale, and how that sale is split between the two rates. */
    public class Position {
        public Date creditDate;
        public String periodKey;
        public Decimal target;
        public Decimal achievedBefore;
        public String band = BAND_NONE;
        public Decimal baseAtCurrent = 0;
        public Decimal baseAtExceed = 0;
    }

    /**
     * The position of every (sale, designation) in hand. Keyed 'saleId|designation'.
     * One query for the lot, whatever the number of sales.
     */
    public static Map<String, Position> positionsFor(
            List<Opportunity> sales,
            Map<Id, Commission_Config__c> configBySale,
            Map<Id, List<Commission_Rate__c>> ratesByConfig,
            Map<Id, Decimal> baseBySale) {

        Map<String, Position> out = new Map<String, Position>();
        Set<String> periodKeys = new Set<String>();
        Map<String, Commission_Rate__c> rateOfKey = new Map<String, Commission_Rate__c>();

        for (Opportunity sale : sales) {
            Commission_Config__c config = configBySale.get(sale.Id);
            if (config == null || ratesByConfig.get(config.Id) == null) {
                continue;
            }
            Date creditOn = creditDateOf(sale);
            for (Commission_Rate__c rate : ratesByConfig.get(config.Id)) {
                Position spot = new Position();
                spot.creditDate = creditOn;
                spot.periodKey = periodKeyOf(rate.Target_Period__c, creditOn, config);
                String key = keyOf(sale.Id, rate.Designation__c);
                out.put(key, spot);
                rateOfKey.put(key, rate);
                if (hasTarget(rate)) {
                    periodKeys.add(spot.periodKey);
                }
            }
        }
        if (periodKeys.isEmpty()) {
            return out;        // nothing has a target, so nothing to count
        }

        Map<String, Decimal> achieved = attainment(periodKeys, sales);

        for (String key : out.keySet()) {
            Commission_Rate__c rate = rateOfKey.get(key);
            Position spot = out.get(key);
            Id saleId = Id.valueOf(key.substringBefore('|'));
            Decimal base = baseBySale.get(saleId);
            if (!hasTarget(rate)) {
                spot.baseAtCurrent = base == null ? 0 : base;
                continue;
            }
            spot.target = rate.Target__c;
            String bucket = rate.Designation__c + '|' + spot.periodKey;
            spot.achievedBefore = achieved.containsKey(bucket) ? achieved.get(bucket) : 0;
            band(spot, rate, base);
        }
        return out;
    }

    /** Splits the sale between the two rates, by where the payee already stood. */
    private static void band(Position spot, Commission_Rate__c rate, Decimal base) {
        Decimal sale = base == null ? 0 : base;
        Boolean byUnits = rate.Target_Basis__c == BASIS_UNITS;
        // Reaching the target exactly already earns the better rate.
        Boolean alreadyThere = spot.achievedBefore >= spot.target;

        if (byUnits) {
            // A sale is one unit, so it is wholly on one side of the line - it can never straddle.
            spot.band = alreadyThere ? BAND_EXCEED : BAND_CURRENT;
            spot.baseAtCurrent = alreadyThere ? 0 : sale;
            spot.baseAtExceed = alreadyThere ? sale : 0;
            return;
        }
        // Counted in value, one sale can fall on both sides of the line.
        if (alreadyThere) {
            spot.band = BAND_EXCEED;
            spot.baseAtExceed = sale;
            return;
        }
        Decimal room = spot.target - spot.achievedBefore;
        if (room >= sale) {
            spot.band = BAND_CURRENT;
            spot.baseAtCurrent = sale;
            return;
        }
        spot.band = BAND_SPLIT;
        spot.baseAtCurrent = room;
        spot.baseAtExceed = sale - room;
    }

    private static Boolean hasTarget(Commission_Rate__c rate) {
        // No target, or a target of nothing, means the current rate on everything. A null target is NOT a
        // target of zero: zero would be passed by the very first sale and pay the exceed rate on everything.
        return rate.Target__c != null && rate.Target__c > 0 && rate.Exceed_Rate__c != null;
    }

    /**
     * What each payee had already sold in each period, read off the claims already written.
     * Counted strictly before this run's sales, so pricing a sale never counts itself.
     */
    private static Map<String, Decimal> attainment(Set<String> periodKeys, List<Opportunity> sales) {
        Set<Id> mine = new Set<Id>();
        for (Opportunity sale : sales) {
            mine.add(sale.Id);
        }
        Map<String, Decimal> achieved = new Map<String, Decimal>();
        Map<String, Set<Id>> salesSeen = new Map<String, Set<Id>>();
        for (Commission_Claim__c claim : [
                SELECT Opportunity__c, Designation__c, Target_Period_Key__c, Commissionable_Amount__c,
                       Target_Basis_Of_Claim__c
                FROM Commission_Claim__c
                WHERE Target_Period_Key__c IN :periodKeys
                  AND Opportunity__c NOT IN :mine
                  AND Claim_Status__c != 'Cancelled'
                  AND Adjustment_Type__c = null
                WITH SYSTEM_MODE]) {
            String bucket = claim.Designation__c + '|' + claim.Target_Period_Key__c;
            // one sale counts once, however many stages it was released in
            if (!salesSeen.containsKey(bucket)) {
                salesSeen.put(bucket, new Set<Id>());
            }
            if (!salesSeen.get(bucket).add(claim.Opportunity__c)) {
                continue;
            }
            Decimal step = claim.Target_Basis_Of_Claim__c == BASIS_UNITS
                ? 1
                : (claim.Commissionable_Amount__c == null ? 0 : claim.Commissionable_Amount__c);
            Decimal running = achieved.containsKey(bucket) ? achieved.get(bucket) : 0;
            achieved.put(bucket, running + step);
        }
        return achieved;
    }

    // ---------------------------------------------------------------- periods

    /** The day a sale counts on: the day its SPA was signed. */
    public static Date creditDateOf(Opportunity sale) {
        return sale.SPA_Signed_Date__c != null ? sale.SPA_Signed_Date__c : sale.Handover_Date__c;
    }

    /** Which period a day falls in, written so two sales of one period share the text exactly. */
    public static String periodKeyOf(String targetPeriod, Date day, Commission_Config__c config) {
        if (day == null) {
            return 'CFG';
        }
        if (targetPeriod == 'Month') {
            return String.valueOf(day.year()) + '-' + leftPad(day.month());
        }
        if (targetPeriod == 'Quarter') {
            Integer quarter = ((day.month() - 1) / 3) + 1;
            return String.valueOf(day.year()) + 'Q' + String.valueOf(quarter);
        }
        if (targetPeriod == 'Year') {
            return String.valueOf(day.year());
        }
        // The whole configuration period. Its lineage keeps two tenures of one project apart.
        return 'CFG-' + (config != null && config.Reference__c != null ? config.Reference__c : 'X');
    }

    private static String leftPad(Integer month) {
        return month < 10 ? '0' + String.valueOf(month) : String.valueOf(month);
    }

    public static String keyOf(Id saleId, String designation) {
        return String.valueOf(saleId) + '|' + designation;
    }
}