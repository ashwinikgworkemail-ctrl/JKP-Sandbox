public with sharing class Utility {

    public class AddressRequest {
        @InvocableVariable(required=false)
        public String street;

        @InvocableVariable(required=false)
        public String city;

        @InvocableVariable(required=false)
        public String stateCode;

        @InvocableVariable(required=false)
        public String postalCode;

        @InvocableVariable(required=false)
        public String countryCode;
    }
    public class AddressResponse {
    @InvocableVariable
    public String formattedAddress;
    }

    @InvocableMethod( label='Format Project Address'
        description='Converts country and state codes into their Salesforce labels and formats the complete address.'
    )
    public static List<AddressResponse> formatProjectAddress(List<AddressRequest> requests) {
        List<AddressResponse> responses = new List<AddressResponse>();

        for (AddressRequest req : requests) {
            List<String> addressParts = new List<String>();
            if (!String.isBlank(req.street)) {
                addressParts.add(req.street.trim());
            }
            if (!String.isBlank(req.city)) {
                addressParts.add(req.city.trim());
            }
            if (!String.isBlank(req.stateCode)) {
                String stateLabel = getStateLabel( req.stateCode, req.countryCode, Project__c.Project_Location__StateCode__s, Project__c.Project_Location__CountryCode__s );
                addressParts.add(String.isBlank(stateLabel)? req.stateCode : stateLabel );
            }
            if (!String.isBlank(req.postalCode)) {
                addressParts.add(req.postalCode.trim());
            }
            if (!String.isBlank(req.countryCode)) {
                String countryLabel = getLabelFromCode(req.countryCode, Project__c.Project_Location__CountryCode__s );
                addressParts.add(  String.isBlank(countryLabel) ? req.countryCode : countryLabel);
            }
            AddressResponse response = new AddressResponse();
            response.formattedAddress = String.join( addressParts, ', '  );
            responses.add(response);
        }

        return responses;
    }

    public class PicklistOption {
        @AuraEnabled public String label;
        @AuraEnabled public String value;

        public PicklistOption(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    @AuraEnabled(cacheable=true)
    public static List<PicklistOption> getPicklistValues( String objectApiName, String fieldApiName ) {
        List<PicklistOption> options = new List<PicklistOption>();
        Map<String, Schema.SObjectType> globalDescribe = Schema.getGlobalDescribe();
        if (!globalDescribe.containsKey(objectApiName)) {
            throw new AuraHandledException(
                'Invalid Object API Name: ' + objectApiName
            );
        }
        Schema.SObjectType sObjectType = globalDescribe.get(objectApiName);
        Map<String, Schema.SObjectField> fieldMap = sObjectType.getDescribe().fields.getMap();
        if (!fieldMap.containsKey(fieldApiName)) {
            throw new AuraHandledException(
                'Invalid Field API Name: ' + fieldApiName
            );
        }
        Schema.DescribeFieldResult fieldDescribe =  fieldMap.get(fieldApiName).getDescribe();
        if (fieldDescribe.getType() != Schema.DisplayType.Picklist) {
            throw new AuraHandledException(
                fieldApiName + ' is not a Picklist field.'
            );
        }

        for (Schema.PicklistEntry entry : fieldDescribe.getPicklistValues()) {
            if (entry.isActive()) {
                options.add( new PicklistOption( entry.getLabel(), entry.getValue() ) );
            }
        }

        return options;
    }

    private static List<Utility.PicklistOption> getReferAndEarnFilterOptions() {
        List<Utility.PicklistOption> options = new List<Utility.PicklistOption>();
        String labelValue = System.Label.Refer_and_Earn_Filter_Options;
        if (String.isBlank(labelValue)) {
            return options;
        }

        Set<String> seenValues = new Set<String>();
        for (String rawOption : labelValue.split(',')) {
            String option = rawOption.trim();
            if (String.isBlank(option) || !seenValues.add(option)) {
                continue;
            }
            options.add(new Utility.PicklistOption(option, option));
        }
        return options;
    }

    private static String resolveLabelFromCode(String code, Schema.DescribeFieldResult fieldDesc) {
        if (String.isBlank(code)) return null;
        
        String trimmed = code.trim();
        
        for (Schema.PicklistEntry entry : fieldDesc.getPicklistValues()) {
            if (entry.getValue() == trimmed) {
                return entry.getLabel(); // return full name
            }
        }
        return null;
    }

    private class PicklistEntryWrapper {
        public String label;
        public String value;
        public String validFor;
    }

    public static String getStateLabel(String stateCode, String countryCode, SObjectField stateApiName, SObjectField countryApiName) {
        if (String.isBlank(stateCode)) return null;
        String trimmedState = stateCode.trim();

        // No country: fall back to the old behaviour
        if (String.isBlank(countryCode)) {
            return getLabelFromCode(trimmedState, stateApiName);
        }

        // 1. Find the country's position in the controlling (country) picklist
        List<Schema.PicklistEntry> countryEntries =
            countryApiName.getDescribe().getPicklistValues();
        Integer countryIndex = -1;
        for (Integer i = 0; i < countryEntries.size(); i++) {
            if (countryEntries[i].getValue() == countryCode.trim()) {
                countryIndex = i;
                break;
            }
        }
        if (countryIndex == -1) return null;

        // 2. Read validFor from each state entry (only available via JSON)
        List<Schema.PicklistEntry> stateEntries =
            stateApiName.getDescribe().getPicklistValues();
        List<PicklistEntryWrapper> wrappers = (List<PicklistEntryWrapper>)
            JSON.deserialize(JSON.serialize(stateEntries), List<PicklistEntryWrapper>.class);

        // 3. Return the state whose code matches AND which is valid for this country
        for (PicklistEntryWrapper w : wrappers) {
            if (w.value == trimmedState && isValidForIndex(w.validFor, countryIndex)) {
                return w.label;
            }
        }
        return null;
    }

    private static Boolean isValidForIndex(String validFor, Integer index) {
        if (String.isBlank(validFor)) return false;
        Blob bits = EncodingUtil.base64Decode(validFor);
        Integer byteIndex = index / 8;
        if (byteIndex >= bits.size()) return false;

        String hex = EncodingUtil.convertToHex(bits);
        String hexChars = '0123456789abcdef';
        Integer byteValue =
            hexChars.indexOf(hex.substring(byteIndex * 2, byteIndex * 2 + 1)) * 16 +
            hexChars.indexOf(hex.substring(byteIndex * 2 + 1, byteIndex * 2 + 2));

        // Bits are numbered from the most significant bit of each byte
        return Math.mod(byteValue >> (7 - Math.mod(index, 8)), 2) == 1;
    }

    public static String getLabelFromCode(String code, SObjectField fieldApiName) {
        return resolveLabelFromCode(code, fieldApiName.getDescribe());
    }

    // Label (lower case) -> value, per field, read once per transaction.
    private static Map<String, Map<String, String>> valueByLabelCache = new Map<String, Map<String, String>>();

    /**
     * The API value of a field's active picklist entry with this label (case is ignored), built on
     * getPicklistValues above. Code that needs a status names it by its label (Unit__c.Status__c
     * 'Available' is SAP's Z0), so when SAP changes a code only the picklist changes, not the code.
     * Throws if no active entry has the label: writing or filtering on a null status would fail silently.
     */
    public static String getPicklistValueByLabel(SObjectField field, String label) {
        Schema.DescribeFieldResult describe = field.getDescribe();
        String objectName = String.valueOf(describe.getSObjectType());
        String key = objectName + '.' + describe.getName();
        if (!valueByLabelCache.containsKey(key)) {
            Map<String, String> valueByLabel = new Map<String, String>();
            for (PicklistOption option : getPicklistValues(objectName, describe.getName())) {
                valueByLabel.put(option.label.toLowerCase(), option.value);
            }
            valueByLabelCache.put(key, valueByLabel);
        }
        String value = label == null ? null : valueByLabelCache.get(key).get(label.trim().toLowerCase());
        if (value == null) {
            throw new PicklistValueException(describe.getLabel() + ' (' + key + ') has no active value labelled "' + label + '".');
        }
        return value;
    }

    public class PicklistValueException extends Exception {}

    public static Boolean isWithinBusinessHours() {
        List<BusinessHours> defaultHours = [SELECT Id FROM BusinessHours  WHERE IsDefault = true LIMIT 1 ];
        if (defaultHours.isEmpty()) {
            System.debug( LoggingLevel.ERROR, 'No default Business Hours configuration found.');
            return false;
        }
        return BusinessHours.isWithin(defaultHours[0].Id, System.now() );
    }
}