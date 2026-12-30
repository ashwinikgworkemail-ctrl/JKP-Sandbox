/**
 * Saves SAP tax conditions (the SAP Tax API, pulled by SAPTaxSync) on Tax_Master__c.
 *
 * A condition as SAP sends it (keys matched ignoring case), one per row of SAP's tax table
 * (Customer Tax Classification, Material Tax Classification, Description, Tax Rate, Valid From,
 * Valid To, Tax Code):
 *   { "customerTaxClassification": "8", "materialTaxClassification": "1",
 *     "description": "JKP_Taxable Taxable", "taxRate": 18.00, "validFrom": "01.01.2024",
 *     "validTo": "31.12.9999", "taxCode": "AE" }
 * Optional: "action": "DELETE" or "deletionFlag": true / "X" for a condition removed in SAP.
 *
 * The rate a sale is taxed at depends on the customer's tax classification (8 for JKP) and the
 * material's (the unit or car park's), so each pair is its own condition. A rate change comes as a
 * new condition with a later validFrom.
 *
 * How a condition is saved
 *  - It is matched on SAP_Condition_Key__c: both classifications and validFrom. A new key creates a
 *    tax master, a known one updates it; a key sent twice in one answer is saved once, the last one
 *    winning.
 *  - deletionFlag (true or "X") or action DELETE makes the tax master inactive; nothing is deleted.
 *  - validTo 31.12.9999 (SAP's "no end") is kept blank: Salesforce dates end in 4000.
 *  - Tax masters entered in Salesforce (no SAP Condition Key) are never touched.
 */
public without sharing class SAP_Tax {

    public class TaxCondition {
        public String action;
        public String taxCode;
        public String customerTaxClassification;
        public String materialTaxClassification;
        public String description;
        public Decimal taxRate;
        public Date validFrom;
        public Date validTo;
        public Boolean deleted = false;
        /** Why the condition could not be read, e.g. a bad date; null when it could. */
        public String error;
        /** The condition as SAP sent it, for the log. */
        public Map<String, Object> source;

        /** The key it is saved under; null while a part of it is missing. */
        public String key() {
            if (customerTaxClassification == null || materialTaxClassification == null || validFrom == null) {
                return null;
            }
            return String.join(new List<String>{
                customerTaxClassification, materialTaxClassification, String.valueOf(validFrom)
            }, '|').toUpperCase();
        }
    }

    public class ResultItem {
        public TaxCondition condition;
        public Boolean success = false;
        public String message;
        public Id recordId;

        ResultItem(TaxCondition condition) {
            this.condition = condition;
        }

        public String label() {
            if (condition == null) {
                return '(not a tax condition)';
            }
            return (condition.taxCode == null ? '' : condition.taxCode + ' ')
                + condition.customerTaxClassification + '/' + condition.materialTaxClassification
                + ' from ' + (condition.validFrom == null ? '?' : SAPCallout.format(condition.validFrom));
        }
    }

    /** One condition of SAP's answer. A value that cannot be read leaves the condition with an error. */
    public static TaxCondition read(Map<String, Object> item) {
        Map<String, Object> values = new Map<String, Object>();
        for (String key : item.keySet()) {
            values.put(key.toLowerCase(), item.get(key));
        }
        TaxCondition condition = new TaxCondition();
        condition.source = item;
        condition.action = text(values.get('action'));
        condition.taxCode = text(values.get('taxcode'));
        condition.customerTaxClassification = text(values.get('customertaxclassification'));
        condition.materialTaxClassification = text(values.get('materialtaxclassification'));
        condition.description = text(values.get('description'));

        Object flag = values.get('deletionflag');
        condition.deleted = flag == true || 'X'.equalsIgnoreCase(text(flag)) || 'true'.equalsIgnoreCase(text(flag))
            || 'DELETE'.equalsIgnoreCase(condition.action);

        try {
            String rate = text(values.get('taxrate'));
            condition.taxRate = rate == null ? null : Decimal.valueOf(rate.removeEnd('%').trim());
        } catch (Exception ex) {
            condition.error = 'taxRate must be a number.';
        }
        try {
            condition.validFrom = SAPCallout.parseDate(values.get('validfrom'));
            Date validTo = SAPCallout.parseDate(values.get('validto'));
            condition.validTo = validTo != null && validTo.year() > 4000 ? null : validTo;
        } catch (Exception ex) {
            condition.error = 'validFrom and validTo must be dates in dd.MM.yyyy or yyyy-MM-dd format.';
        }
        return condition;
    }

    /**
     * Saves the conditions, one result per condition in the same order (null entries are the items
     * that were not JSON objects). One bad condition does not stop the others.
     */
    public static List<ResultItem> save(List<TaxCondition> conditions) {
        List<ResultItem> results = new List<ResultItem>();
        Map<String, Integer> lastByKey = new Map<String, Integer>();
        for (Integer i = 0; i < conditions.size(); i++) {
            ResultItem result = new ResultItem(conditions[i]);
            results.add(result);
            String error = validate(conditions[i]);
            if (error != null) {
                result.message = error;
                continue;
            }
            lastByKey.put(conditions[i].key(), i);
        }

        Map<String, Tax_Master__c> existing = new Map<String, Tax_Master__c>();
        Set<String> keys = lastByKey.keySet();
        for (Tax_Master__c tax : [SELECT Id, SAP_Condition_Key__c FROM Tax_Master__c
                                  WHERE SAP_Condition_Key__c IN :keys WITH SYSTEM_MODE]) {
            existing.put(tax.SAP_Condition_Key__c.toUpperCase(), tax);
        }

        List<Tax_Master__c> records = new List<Tax_Master__c>();
        List<Integer> recordIndexes = new List<Integer>();
        for (Integer i = 0; i < conditions.size(); i++) {
            TaxCondition condition = conditions[i];
            if (results[i].message != null) {
                continue;
            }
            String key = condition.key();
            if (lastByKey.get(key) != i) {
                results[i].success = true;
                results[i].message = 'Superseded by a later entry for the same condition in this answer.';
                continue;
            }
            Tax_Master__c record = existing.get(key);
            if (condition.deleted && record == null) {
                results[i].success = true;
                results[i].message = 'Deleted in SAP and not in Salesforce: nothing to do.';
                continue;
            }
            records.add(toRecord(condition, key));
            recordIndexes.add(i);
        }

        if (!records.isEmpty()) {
            List<Database.UpsertResult> saved = Database.upsert(records, Tax_Master__c.SAP_Condition_Key__c,
                false, AccessLevel.SYSTEM_MODE);
            for (Integer i = 0; i < saved.size(); i++) {
                ResultItem result = results[recordIndexes[i]];
                result.recordId = saved[i].getId();
                result.success = saved[i].isSuccess();
                if (result.success) {
                    result.message = conditions[recordIndexes[i]].deleted ? 'Tax deactivated.'
                        : (saved[i].isCreated() ? 'Tax created.' : 'Tax updated.');
                } else {
                    List<String> messages = new List<String>();
                    for (Database.Error error : saved[i].getErrors()) {
                        messages.add(error.getMessage());
                    }
                    result.message = messages.isEmpty() ? 'Save failed.' : String.join(messages, '; ');
                }
            }
        }
        return results;
    }

    /**
     * A full load (loadType FULL) lists every condition SAP has: an SAP tax master it no longer lists
     * is made inactive. Returns how many were. Tax masters entered in Salesforce are left alone.
     */
    public static Integer deactivateMissing(Set<String> keysInAnswer) {
        List<Tax_Master__c> gone = new List<Tax_Master__c>();
        for (Tax_Master__c tax : [SELECT Id, SAP_Condition_Key__c FROM Tax_Master__c
                                  WHERE SAP_Condition_Key__c != null AND Active__c = true WITH SYSTEM_MODE]) {
            if (!keysInAnswer.contains(tax.SAP_Condition_Key__c.toUpperCase())) {
                gone.add(new Tax_Master__c(Id = tax.Id, Active__c = false));
            }
        }
        if (!gone.isEmpty()) {
            Database.update(gone, false, AccessLevel.SYSTEM_MODE);
        }
        return gone.size();
    }

    private static String validate(TaxCondition condition) {
        if (condition == null) {
            return 'Tax condition must be a JSON object.';
        }
        if (condition.error != null) {
            return condition.error;
        }
        if (condition.customerTaxClassification == null) {
            return 'customerTaxClassification is required.';
        }
        if (condition.materialTaxClassification == null) {
            return 'materialTaxClassification is required.';
        }
        if (condition.validFrom == null) {
            return 'validFrom is required.';
        }
        if (condition.validTo != null && condition.validTo < condition.validFrom) {
            return 'validTo must not be earlier than validFrom.';
        }
        if (condition.deleted) {
            return null;
        }
        if (condition.taxRate == null) {
            return 'taxRate is required.';
        }
        if (condition.taxRate < 0 || condition.taxRate > 100) {
            return 'taxRate must be between 0 and 100.';
        }
        return null;
    }

    private static Tax_Master__c toRecord(TaxCondition condition, String key) {
        Tax_Master__c record = new Tax_Master__c(SAP_Condition_Key__c = key);
        record.Active__c = !condition.deleted;
        if (condition.deleted) {
            return record;
        }
        record.Name = ((condition.taxCode == null ? 'Tax' : condition.taxCode) + ' ' + condition.customerTaxClassification
            + '/' + condition.materialTaxClassification + ' ' + condition.taxRate.stripTrailingZeros().toPlainString() + '%').abbreviate(80);
        record.Tax_Code__c = condition.taxCode;
        record.Description__c = condition.description == null ? null : condition.description.abbreviate(255);
        record.Tax__c = condition.taxRate;
        record.Customer_Tax_Classification__c = condition.customerTaxClassification;
        record.Material_Tax_Classification__c = condition.materialTaxClassification;
        record.From_Date__c = condition.validFrom;
        record.To_Date__c = condition.validTo;
        return record;
    }

    private static String text(Object value) {
        return value == null || String.isBlank(String.valueOf(value)) ? null : String.valueOf(value).trim();
    }
}