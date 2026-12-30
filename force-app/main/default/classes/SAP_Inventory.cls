/**
 * Saves SAP material masters, which are units and car parks, into Salesforce in bulk.
 *
 * They arrive through SAPInventorySync, which pulls them from SAP for a date range. They are saved
 * here as create-or-update: a material that already exists is updated and a new one is created.
 * However many materials a call holds, saving them costs two queries and at most four DML
 * statements, so the initial transfer of the existing inventory runs the same code as the daily
 * changes.
 *
 * The material group tells them apart, and the material code is kept in Material_Code__c on both:
 *  - "Unit"     -> Unit__c.Material_Code__c
 *  - "Car Park" -> Parking__c.Material_Code__c
 * Both are unique and matched regardless of case.
 *
 * What SAP sends for a material (JSON names, camelCase):
 *   materialCode, materialGroup, materialDescription, plant, salesOrganization,
 *   distributionChannel, itemCategoryGroup, companyCode
 * A blank or missing value leaves the Salesforce value as it is.
 *
 * Distribution channels: a material can be extended to several (80 Direct, 81 Indirect).
 * distributionChannel takes one channel ("80") or a list (["80", "81"]), and "distributionChannels"
 * is read the same way. Either form is the material's full set of channels: it REPLACES the channels
 * the record has, and an empty list removes them all.
 */
public without sharing class SAP_Inventory {

    public class MaterialMaster {
        public String materialCode;
        public String materialGroup;
        public String materialDescription;
        public String plant;
        public String salesOrganization;
        /** The full set of channels; null when SAP sent none, which leaves the record's channels as they are. */
        public List<String> distributionChannels;
        public String itemCategoryGroup;
        public String companyCode;
        /** The material as SAP sent it, kept in the failure log for reprocessing. */
        public Map<String, Object> source;
    }

    /** What happened to one material master, in the order they were given. */
    public class ResultItem {
        public MaterialMaster material;
        public Boolean success = false;
        public String message;
        public Id recordId;

        public ResultItem(MaterialMaster material) {
            this.material = material;
        }

        public String materialCode() {
            return material == null ? null : material.materialCode;
        }

        public void succeed(String message, Id recordId) {
            this.success = true;
            this.message = message;
            this.recordId = recordId;
        }

        public void fail(String message, Id recordId) {
            this.success = false;
            this.message = message;
            this.recordId = recordId;
        }
    }

    /** A record to save, and the result it reports to. */
    private class Pending {
        SObject record;
        ResultItem result;
        Boolean isNew;

        Pending(SObject record, ResultItem result, Boolean isNew) {
            this.record = record;
            this.result = result;
            this.isNew = isNew;
        }
    }

    /**
     * One material master from SAP's JSON. Names are matched regardless of case. A distribution
     * channel can be a single value or a list.
     */
    public static MaterialMaster read(Map<String, Object> item) {
        Map<String, Object> values = new Map<String, Object>();
        for (String key : item.keySet()) {
            values.put(key.toLowerCase(), item.get(key));
        }
        MaterialMaster material = new MaterialMaster();
        material.source = item;
        material.materialCode = text(values.get('materialcode'));
        material.materialGroup = text(values.get('materialgroup'));
        material.materialDescription = text(values.get('materialdescription'));
        material.plant = text(values.get('plant'));
        material.salesOrganization = text(values.get('salesorganization'));
        material.itemCategoryGroup = text(values.get('itemcategorygroup'));
        material.companyCode = text(values.get('companycode'));
        for (String key : new List<String>{ 'distributionchannel', 'distributionchannels' }) {
            if (values.containsKey(key)) {
                material.distributionChannels = addChannels(material.distributionChannels, values.get(key));
            }
        }
        return material;
    }

    /**
     * Creates or updates a unit or car park for every material master. Bad records fail on their
     * own; the rest are saved. If the same material appears more than once, the last one is saved,
     * with the channels of all of them: a date-range pull can return a material once per change.
     */
    public static List<ResultItem> saveMaterialMasters(List<MaterialMaster> materials) {
        List<ResultItem> results = new List<ResultItem>();
        if (materials == null || materials.isEmpty()) {
            return results;
        }

        // The last occurrence of each material, by its kind and code in lower case.
        Map<String, ResultItem> latestByKey = new Map<String, ResultItem>();
        Set<String> unitCodes = new Set<String>();
        Set<String> parkingCodes = new Set<String>();
        for (MaterialMaster material : materials) {
            ResultItem result = new ResultItem(material);
            results.add(result);

            String error = validate(material);
            if (error != null) {
                result.fail(error, null);
                continue;
            }

            String code = material.materialCode.trim().toLowerCase();
            String key = (isUnit(material) ? 'Unit|' : 'Car Park|') + code;
            ResultItem earlier = latestByKey.put(key, result);
            if (earlier != null) {
                if (earlier.material.distributionChannels != null) {
                    material.distributionChannels = addChannels(material.distributionChannels, earlier.material.distributionChannels);
                }
                earlier.succeed('Skipped: a later record for the same material in this answer was saved instead.', null);
            }
            (isUnit(material) ? unitCodes : parkingCodes).add(code);
        }

        Map<String, Unit__c> unitsByCode = queryUnits(unitCodes);
        Map<String, Parking__c> parkingsByCode = queryParkings(parkingCodes);

        List<Pending> units = new List<Pending>();
        List<Pending> parkings = new List<Pending>();
        for (ResultItem result : latestByKey.values()) {
            MaterialMaster material = result.material;
            String code = material.materialCode.trim();

            if (isUnit(material)) {
                Unit__c existing = unitsByCode.get(code.toLowerCase());
                Unit__c unit = existing == null ? new Unit__c(Material_Code__c = code) : new Unit__c(Id = existing.Id);
                mapCommon(unit, material);
                units.add(new Pending(unit, result, existing == null));
            } else {
                Parking__c existing = parkingsByCode.get(code.toLowerCase());
                Parking__c parking = existing == null ? new Parking__c(Material_Code__c = code) : new Parking__c(Id = existing.Id);
                mapCommon(parking, material);
                parkings.add(new Pending(parking, result, existing == null));
            }
        }

        save(units, 'Unit');
        save(parkings, 'Car Park');
        return results;
    }

    private static String validate(MaterialMaster material) {
        if (material == null) {
            return 'Material record is empty.';
        }
        if (String.isBlank(material.materialCode)) {
            return 'materialCode is required.';
        }
        if (String.isBlank(material.materialGroup)) {
            return 'materialGroup is required.';
        }
        if (!isUnit(material) && !isCarPark(material)) {
            return 'Unsupported materialGroup: ' + material.materialGroup.trim() + '.';
        }
        return null;
    }

    private static Boolean isUnit(MaterialMaster material) {
        return 'Unit'.equalsIgnoreCase(material.materialGroup.trim());
    }

    private static Boolean isCarPark(MaterialMaster material) {
        return 'Car Park'.equalsIgnoreCase(material.materialGroup.trim());
    }

    // Keyed in lower case: both codes are unique regardless of case, so "b212tz1" from SAP is the
    // record saved as "B212TZ1".
    private static Map<String, Unit__c> queryUnits(Set<String> codes) {
        Map<String, Unit__c> byCode = new Map<String, Unit__c>();
        if (codes.isEmpty()) {
            return byCode;
        }
        for (Unit__c unit : [SELECT Id, Material_Code__c FROM Unit__c WHERE Material_Code__c IN :codes WITH SYSTEM_MODE]) {
            byCode.put(unit.Material_Code__c.toLowerCase(), unit);
        }
        return byCode;
    }

    private static Map<String, Parking__c> queryParkings(Set<String> codes) {
        Map<String, Parking__c> byCode = new Map<String, Parking__c>();
        if (codes.isEmpty()) {
            return byCode;
        }
        for (Parking__c parking : [SELECT Id, Material_Code__c FROM Parking__c WHERE Material_Code__c IN :codes WITH SYSTEM_MODE]) {
            byCode.put(parking.Material_Code__c.toLowerCase(), parking);
        }
        return byCode;
    }

    private static void mapCommon(SObject record, MaterialMaster material) {
        setIfPresent(record, 'Description__c', material.materialDescription);
        setIfPresent(record, 'Plant__c', material.plant);
        setIfPresent(record, 'Sales_Organization__c', material.salesOrganization);
        setIfPresent(record, 'Item_Category_Group__c', material.itemCategoryGroup);
        setIfPresent(record, 'Company_Code__c', material.companyCode);
        if (material.distributionChannels != null) {
            record.put('Distribution_Channel__c', joinChannels(material.distributionChannels));
        }
    }

    /**
     * The channels plus those in value, which is one channel or a list of them. Blank entries are
     * skipped. A blank single value is nothing sent: the channels stay as they were (null if none).
     */
    private static List<String> addChannels(List<String> channels, Object value) {
        if (!(value instanceof List<Object>) && text(value) == null) {
            return channels;
        }
        List<String> result = channels == null ? new List<String>() : channels;
        List<Object> values = value instanceof List<Object> ? (List<Object>) value : new List<Object>{ value };
        for (Object channel : values) {
            String code = text(channel);
            if (code != null && !result.contains(code)) {
                result.add(code);
            }
        }
        return result;
    }

    /** Sorted and ";"-separated, as a multi-select picklist keeps them; null for none. */
    private static String joinChannels(List<String> channels) {
        if (channels.isEmpty()) {
            return null;
        }
        List<String> sorted = new List<String>(channels);
        sorted.sort();
        return String.join(sorted, ';');
    }

    private static String text(Object value) {
        return value == null || String.isBlank(String.valueOf(value)) ? null : String.valueOf(value).trim();
    }

    private static void setIfPresent(SObject record, String fieldName, String value) {
        if (String.isNotBlank(value)) {
            record.put(fieldName, value.trim());
        }
    }

    private static void save(List<Pending> pending, String kind) {
        List<Pending> toInsert = new List<Pending>();
        List<Pending> toUpdate = new List<Pending>();
        for (Pending p : pending) {
            (p.isNew ? toInsert : toUpdate).add(p);
        }
        apply(toInsert, Database.insert(records(toInsert), false, AccessLevel.SYSTEM_MODE), kind + ' created.');
        apply(toUpdate, Database.update(records(toUpdate), false, AccessLevel.SYSTEM_MODE), kind + ' updated.');
    }

    private static List<SObject> records(List<Pending> pending) {
        List<SObject> records = new List<SObject>();
        for (Pending p : pending) {
            records.add(p.record);
        }
        return records;
    }

    private static void apply(List<Pending> pending, List<Database.SaveResult> saveResults, String successMessage) {
        for (Integer i = 0; i < saveResults.size(); i++) {
            Database.SaveResult saved = saveResults[i];
            ResultItem result = pending[i].result;
            if (saved.isSuccess()) {
                result.succeed(successMessage, saved.getId());
                continue;
            }
            List<String> messages = new List<String>();
            for (Database.Error error : saved.getErrors()) {
                messages.add(error.getMessage() + (error.getFields().isEmpty() ? '' : ' ' + error.getFields()));
            }
            result.fail(messages.isEmpty() ? 'Save failed.' : String.join(messages, '; '), pending[i].record.Id);
        }
    }
}