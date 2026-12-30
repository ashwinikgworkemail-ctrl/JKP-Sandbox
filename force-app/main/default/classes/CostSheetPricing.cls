/**
 * Prices a cost sheet from SAP's master data. Salesforce holds no prices or tax rates of its own.
 *
 * Prices: the SAP price conditions (not discounts) in Pricing_Master__c for the unit and each car park that is
 * valid on the pricing date, for the booking's distribution channel (81 when a channel partner is
 * tagged, else 80) and currency. Where several rows of one condition type are valid, the one with
 * the latest Valid From wins. Each condition becomes one cost sheet line (Pricing_Element__c) and
 * goes on the Sales Order item as-is:
 *   ZJPS JKP List Price          price, required for every unit and car park
 *   ZJPL JKP Land Value, ZJPQ JKP Cost   statistical: sent to SAP, not part of the price or tax
 * The cost sheet's own discount is one more negative line on the unit: ZJPD for a Special Discount,
 * ZJPZ for an On Spot one, so SAP can tell them apart on the Sales Order. Discounts go from Salesforce
 * to SAP only: discount rows in Pricing_Master__c are ignored.
 *
 * Car parks: the unit's default car parks (Parking__c.Unit__c = the unit, Allocation Default) always
 * come with it. A default car park with its own SAP list price is charged like any material; one
 * without a price is included in the unit price and shown as a zero line. Additional car parks the
 * buyer opts for are priced like the unit and need a list price.
 *
 * Tax: SAP's tax conditions in Tax_Master__c, picked by the material tax classification of the unit
 * or car park, customer tax classification 8 (fixed for JKP by SAP) and the pricing date. Every
 * charged material must have both; a missing classification or tax condition stops pricing until
 * the tax is updated in SAP.
 */
public without sharing class CostSheetPricing {

    public static final String LIST_PRICE = 'ZJPS';
    public static final String SPECIAL_DISCOUNT = 'ZJPD';
    public static final String ON_SPOT_DISCOUNT = 'ZJPZ';
    public static final String CUSTOMER_TAX_CLASSIFICATION = '8';
    public static final String CHANNEL_DIRECT = '80';
    public static final String CHANNEL_PARTNER = '81';
    public static final Set<String> STATISTICAL = new Set<String>{ 'ZJPL', 'ZJPQ' };
    public static final Set<String> DISCOUNTS = new Set<String>{ 'ZJPD', 'ZJPV', 'ZJPX', 'ZJPZ' };
    /** The SAP conditions that become lines, in order: price, then the statistical ones. */
    private static final List<String> LINE_ORDER = new List<String>{ 'ZJPS', 'ZJPL', 'ZJPQ' };

    public class PricingException extends Exception {}

    public class Result {
        @AuraEnabled public List<Pricing_Element__c> lines = new List<Pricing_Element__c>();
        @AuraEnabled public List<String> warnings = new List<String>();
        @AuraEnabled public Decimal netExcludingTax = 0;
        @AuraEnabled public Decimal tax = 0;
        @AuraEnabled public Decimal total = 0;
        /** Tax rate of the unit, applied to the cost sheet's discount line. */
        @AuraEnabled public Decimal unitTaxPercentage = 0;
        @AuraEnabled public String currencyCode;
        @AuraEnabled public String distributionChannel;
    }

    /** One unit or car park being priced. */
    private class Material {
        Id recordId;
        Boolean isUnit;
        String name;
        String code;
        String salesOrg;
        String taxClassification;
        Tax_Master__c taxCondition;
        Boolean isDefaultParking = false;
        /** False for a default car park with no price of its own (included in the unit price). */
        Boolean charged = true;
    }

    public static Result price(Id opportunityId, Id unitId, List<Id> parkingIds, Date pricingDate, Decimal advisorDiscount,
                               String discountType) {
        if (unitId == null) {
            throw new PricingException('Select a unit to price.');
        }
        Date onDate = pricingDate == null ? Date.today() : pricingDate;
        Opportunity opp = [SELECT Id, CurrencyIsoCode, Channel_Partner__c FROM Opportunity WHERE Id = :opportunityId];

        Result result = new Result();
        result.currencyCode = opp.CurrencyIsoCode;
        result.distributionChannel = opp.Channel_Partner__c == null ? CHANNEL_DIRECT : CHANNEL_PARTNER;

        List<Material> materials = loadMaterials(unitId, parkingIds == null ? new List<Id>() : parkingIds);
        Map<String, Pricing_Master__c> conditions = loadConditions(materials, result, onDate);

        Map<String, String> conditionLabels = conditionLabels();
        Material unit = materials[0];
        for (Material m : materials) {
            if (!conditions.containsKey(key(m.recordId, LIST_PRICE))) {
                if (m.isDefaultParking) {
                    m.charged = false;
                    continue;
                }
                throw new PricingException('No ' + conditionLabels.get(LIST_PRICE) + ' (' + LIST_PRICE + ') from SAP is valid on '
                    + onDate.format() + ' for ' + m.name + ' in ' + result.currencyCode + ', distribution channel '
                    + result.distributionChannel + '. Prices are maintained in SAP and arrive in Pricing Master.');
            }
        }
        applyTaxConditions(materials, onDate);

        for (Material m : materials) {
            if (!m.charged) {
                Pricing_Element__c included = line(m, LIST_PRICE, 'Included with the unit', 0, null);
                result.lines.add(included);
                continue;
            }
            for (String type : LINE_ORDER) {
                Pricing_Master__c row = conditions.get(key(m.recordId, type));
                if (row != null) {
                    result.lines.add(line(m, type, conditionLabels.get(type), row.Amount__c, row.Id));
                }
            }
        }
        result.unitTaxPercentage = unit.taxCondition == null ? 0 : unit.taxCondition.Tax__c;

        Decimal discount = advisorDiscount == null ? 0 : advisorDiscount;
        if (discount < 0) {
            throw new PricingException('The discount cannot be negative.');
        }
        if (discount > 0) {
            Decimal unitNet = 0;
            for (Pricing_Element__c pe : result.lines) {
                if (pe.Material_Unit__c == unit.recordId && pe.Statistical__c != true) {
                    unitNet += pe.Amount__c;
                }
            }
            if (discount > unitNet) {
                throw new PricingException('The discount (' + discount.format() + ') is more than the unit\'s price ('
                    + unitNet.format() + ').');
            }
            String condition = discountType == CostSheetDiscount.TYPE_SPECIAL ? SPECIAL_DISCOUNT : ON_SPOT_DISCOUNT;
            result.lines.add(line(unit, condition, 'Discount', -discount, null));
        }

        Integer sequence = 1;
        for (Pricing_Element__c pe : result.lines) {
            pe.Sequence__c = sequence++;
            if (pe.Statistical__c != true) {
                result.netExcludingTax += pe.Amount__c;
                result.tax += pe.Tax_Amount__c == null ? 0 : pe.Tax_Amount__c;
            }
        }
        result.total = result.netExcludingTax + result.tax;
        return result;
    }

    /** True for the discount given on the cost sheet; false for one from Pricing Master (sheets made before those were ignored). */
    public static Boolean isCostSheetDiscount(Pricing_Element__c pe) {
        return pe.Pricing_Master__c == null && DISCOUNTS.contains(pe.Condition_Type__c);
    }

    /** Sets the cost sheet's discount line to this discount, with its tax at the line's rate. */
    public static void setDiscount(Pricing_Element__c discountLine, Decimal discount) {
        Decimal amount = -discount.abs();
        discountLine.Rate__c = amount;
        discountLine.Amount__c = amount;
        discountLine.Tax_Amount__c = taxOn(amount, discountLine.Tax_Percentage__c);
    }

    /** Tax on an amount at a percentage, to the cent. */
    public static Decimal taxOn(Decimal amount, Decimal percentage) {
        if (amount == null || percentage == null || percentage == 0) {
            return 0;
        }
        return (amount * percentage / 100).setScale(2, RoundingMode.HALF_UP);
    }

    private static Pricing_Element__c line(Material m, String type, String label, Decimal amount, Id pricingMasterId) {
        Boolean statistical = STATISTICAL.contains(type);
        Pricing_Element__c pe = new Pricing_Element__c(
            Line_Name__c = label + ' - ' + m.name,
            Condition_Type__c = type,
            Statistical__c = statistical,
            Material_Code__c = m.code,
            Pricing_Master__c = pricingMasterId,
            Quantity__c = 1,
            Rate__c = amount,
            Amount__c = amount,
            Unit__c = 'LS',
            Type__c = 'Agreement'
        );
        if (m.isUnit) {
            pe.Material_Unit__c = m.recordId;
        } else {
            pe.Parking__c = m.recordId;
        }
        if (!statistical && m.taxCondition != null) {
            pe.Tax_Master__c = m.taxCondition.Id;
            pe.Tax_Percentage__c = m.taxCondition.Tax__c;
            pe.Tax_Amount__c = taxOn(amount, m.taxCondition.Tax__c);
        } else {
            pe.Tax_Percentage__c = 0;
            pe.Tax_Amount__c = 0;
        }
        return pe;
    }

    private static List<Material> loadMaterials(Id unitId, List<Id> extraParkingIds) {
        List<Material> materials = new List<Material>();
        for (Unit__c u : [SELECT Id, Name, Unit_Name_Code__c, Material_Code__c, Sales_Organization__c, Material_Tax_Classification__c
                          FROM Unit__c WHERE Id = :unitId]) {
            Material m = new Material();
            m.recordId = u.Id;
            m.isUnit = true;
            m.name = String.isNotBlank(u.Unit_Name_Code__c) ? u.Unit_Name_Code__c : u.Name;
            m.code = u.Material_Code__c;
            m.salesOrg = u.Sales_Organization__c;
            m.taxClassification = u.Material_Tax_Classification__c;
            materials.add(m);
        }
        if (materials.isEmpty()) {
            throw new PricingException('The selected unit no longer exists.');
        }
        // The unit's default car parks first, then the additional ones in the order picked.
        List<Id> parkingIds = new List<Id>();
        Set<Id> defaults = new Set<Id>();
        for (Parking__c p : CarParkAllocation.defaultsOf(new Set<Id>{ unitId })) {
            parkingIds.add(p.Id);
            defaults.add(p.Id);
        }
        for (Id parkingId : extraParkingIds) {
            if (!defaults.contains(parkingId)) {
                parkingIds.add(parkingId);
            }
        }
        Map<Id, Parking__c> parkings = new Map<Id, Parking__c>([
            SELECT Id, Name, Material_Code__c, Sales_Organization__c, Material_Tax_Classification__c
            FROM Parking__c WHERE Id IN :parkingIds
        ]);
        for (Id parkingId : parkingIds) {
            Parking__c p = parkings.get(parkingId);
            if (p == null) {
                continue;
            }
            Material m = new Material();
            m.recordId = p.Id;
            m.isUnit = false;
            m.isDefaultParking = defaults.contains(p.Id);
            m.name = 'Car Park ' + (String.isNotBlank(p.Material_Code__c) ? p.Material_Code__c : p.Name);
            m.code = p.Material_Code__c;
            m.salesOrg = p.Sales_Organization__c;
            m.taxClassification = p.Material_Tax_Classification__c;
            materials.add(m);
        }
        return materials;
    }

    /** material id|condition type -> the condition row that applies. */
    private static Map<String, Pricing_Master__c> loadConditions(List<Material> materials, Result result, Date onDate) {
        Set<Id> unitIds = new Set<Id>();
        Set<Id> parkingIds = new Set<Id>();
        Map<Id, Material> byId = new Map<Id, Material>();
        for (Material m : materials) {
            (m.isUnit ? unitIds : parkingIds).add(m.recordId);
            byId.put(m.recordId, m);
        }
        Map<String, Pricing_Master__c> picked = new Map<String, Pricing_Master__c>();
        for (Pricing_Master__c row : [
            SELECT Id, Unit__c, Parking__c, Amount__c, CurrencyIsoCode, Condition_Type__c, Sales_Organization__c,
                   Distribution_Channel__c, Valid_From__c, Valid_To__c
            FROM Pricing_Master__c
            WHERE (Unit__c IN :unitIds OR Parking__c IN :parkingIds)
              AND Distribution_Channel__c = :result.distributionChannel
              AND CurrencyIsoCode = :result.currencyCode
              AND Amount__c != null
              AND (Valid_From__c = null OR Valid_From__c <= :onDate)
              AND (Valid_To__c = null OR Valid_To__c >= :onDate)
            ORDER BY Valid_From__c DESC NULLS LAST
        ]) {
            Material m = byId.get(row.Unit__c != null ? row.Unit__c : row.Parking__c);
            if (m == null || String.isBlank(row.Condition_Type__c)) {
                continue;
            }
            if (String.isNotBlank(m.salesOrg) && String.isNotBlank(row.Sales_Organization__c) && m.salesOrg != row.Sales_Organization__c) {
                continue;
            }
            String k = key(m.recordId, row.Condition_Type__c);
            if (!picked.containsKey(k)) {
                picked.put(k, row);
            }
        }
        return picked;
    }

    /**
     * Finds the tax condition of every charged material. Tax must be complete before a cost sheet can
     * be priced: any material without a classification or a valid tax condition stops pricing, and
     * the message lists every gap so they can be fixed in SAP in one go.
     */
    private static void applyTaxConditions(List<Material> materials, Date onDate) {
        List<String> missing = new List<String>();
        Set<String> classes = new Set<String>();
        for (Material m : materials) {
            if (!m.charged) {
                continue;
            }
            if (String.isBlank(m.taxClassification)) {
                missing.add(m.name + ' has no material tax classification (it comes from SAP with the inventory)');
            } else {
                classes.add(m.taxClassification);
            }
        }
        List<Tax_Master__c> taxRows = classes.isEmpty() ? new List<Tax_Master__c>() : [
            SELECT Id, Tax__c, Material_Tax_Classification__c, From_Date__c, To_Date__c
            FROM Tax_Master__c
            WHERE Active__c = true
              AND Customer_Tax_Classification__c = :CUSTOMER_TAX_CLASSIFICATION
              AND Material_Tax_Classification__c IN :classes
              AND (From_Date__c = null OR From_Date__c <= :onDate)
              AND (To_Date__c = null OR To_Date__c >= :onDate)
            ORDER BY From_Date__c DESC NULLS LAST
        ];
        for (Material m : materials) {
            if (!m.charged || String.isBlank(m.taxClassification)) {
                continue;
            }
            for (Tax_Master__c t : taxRows) {
                if (t.Material_Tax_Classification__c == m.taxClassification) {
                    m.taxCondition = t;
                    break;
                }
            }
            if (m.taxCondition == null) {
                missing.add('no SAP tax condition for material tax classification ' + m.taxClassification + ' (customer classification '
                    + CUSTOMER_TAX_CLASSIFICATION + ') is valid on ' + onDate.format() + ' for ' + m.name);
            }
        }
        if (!missing.isEmpty()) {
            throw new PricingException('Tax is not set up, so this cost sheet cannot be priced: ' + String.join(missing, '; ')
                + '. Please ask for the tax to be updated in SAP; it reaches Salesforce through the inventory and Tax Master '
                + 'interfaces. Then try again.');
        }
    }

    private static Map<String, String> conditionLabels() {
        Map<String, String> labels = new Map<String, String>();
        for (Schema.PicklistEntry e : Pricing_Element__c.Condition_Type__c.getDescribe().getPicklistValues()) {
            labels.put(e.getValue(), e.getLabel());
        }
        return labels;
    }

    private static String key(Id materialId, String conditionType) {
        return materialId + '|' + conditionType;
    }
}