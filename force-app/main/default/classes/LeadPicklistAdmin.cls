// Adds picklist values to one of the lead scoring fields from the Lead Assignment Admin Panel, so an administrator
// does not have to go to Setup. Apex cannot change a field on its own - its Metadata namespace only covers Custom
// Metadata, Layouts and OmniInteractionAccessConfig - so this calls the org's own Tooling API through the JKP_Org_API
// named credential. The call runs as that credential's integration user, which is why the panel asks the person's own
// permission first: anyone who could not do this in Setup cannot do it here either.
//
// Several values go in one call on purpose: the whole value set is replaced on every write, so a row at a time would
// be both slower and a way to lose somebody else's value.
//
// Nothing else has to happen afterwards. LeadAssignmentAdminController.getLeadScoreConfigs reads the field's live
// picklist values, so a value added here shows up in the score list straight away with a score of 0.
public with sharing class LeadPicklistAdmin {

    private static final String CREDENTIAL = 'callout:JKP_Org_API';
    private static final String API_VERSION = 'v62.0';
    // Not called LEAD: Apex ignores case in identifiers, so that name would hide the Lead sObject itself and
    // Lead.SObjectType would stop compiling
    private static final String LEAD_TABLE = 'Lead';

    // What the panel says. The text lives here rather than in a Custom Label, as the rest of this build does.
    @TestVisible private static final String NOT_ALLOWED = 'You need the Customize Application permission to add a picklist value.';
    @TestVisible private static final String UNKNOWN_FIELD = 'That field is not one of the lead scoring fields.';
    @TestVisible private static final String NOTHING_TO_ADD = 'Fill in at least one row before saving.';
    @TestVisible private static final String BLANK_VALUE = 'Both a label and an API name are needed.';
    @TestVisible private static final String TOO_LONG = 'A picklist value can be at most 255 characters.';
    @TestVisible private static final String ALREADY_ON_FIELD = 'Already on this field. Give it a score below instead.';
    @TestVisible private static final String TWICE_IN_LIST = 'The same value is in another row.';
    @TestVisible private static final String SWITCHED_OFF = 'On this field already, but switched off.';
    @TestVisible private static final String NOT_THERE = 'That value is no longer on the field. Reload the page and try again.';
    @TestVisible private static final String ADDED_ONE = 'Added "{0}". Give it a score below and save.';
    @TestVisible private static final String ADDED_MANY = 'Added {0} values. Give them a score below and save.';
    @TestVisible private static final String ADDED_NONE = 'Nothing was added.';
    @TestVisible private static final String REACTIVATED = 'Switched {0} value(s) back on. Give them a score below and save.';
    @TestVisible private static final String FIELD_NOT_FOUND = 'That field could not be found in this org.';
    @TestVisible private static final String CALL_FAILED = 'Salesforce refused the change ({0}). Please try again, or add the value in Setup.';
    @TestVisible private static final String NO_CONNECTION = 'Could not reach the Salesforce API ({0}). An administrator needs to finish setting up the JKP Org API named credential.';

    // One row of the panel's add box
    public class NewValue {
        @AuraEnabled public String label { get; set; }
        @AuraEnabled public String valueName { get; set; }
    }

    // How one row turned out, so the panel can mark each row rather than give one verdict for the lot
    public class RowOutcome {
        @AuraEnabled public String label;
        @AuraEnabled public String valueName;
        @AuraEnabled public Boolean added = false;
        @AuraEnabled public Boolean canReactivate = false;
        @AuraEnabled public String problem;
    }

    public class BulkResult {
        @AuraEnabled public Integer addedCount = 0;
        @AuraEnabled public String message;
        @AuraEnabled public List<RowOutcome> rows = new List<RowOutcome>();
        // The values that are on the field but switched off, which the panel offers to switch back on
        @AuraEnabled public List<String> reactivatable = new List<String>();
    }

    // =====================================================================================================
    // WHAT THE PANEL CALLS
    // =====================================================================================================

    // Whether to offer the add box at all; the server checks again before it changes anything
    @AuraEnabled(cacheable=true)
    public static Boolean canAddValues() {
        return mayChangePicklists();
    }

    @AuraEnabled
    public static BulkResult addValues(String fieldApiName, List<NewValue> newValues) {
        String field = checked(fieldApiName);
        if (newValues == null || newValues.isEmpty()) {
            throw error(NOTHING_TO_ADD);
        }

        BulkResult answer = new BulkResult();
        // Everything that can be judged from the field itself is judged before any callout: it costs nothing and it
        // still answers while the named credential is being set up
        Set<String> taken = onTheField(field);
        Set<String> inThisSave = new Set<String>();
        List<RowOutcome> worthSending = new List<RowOutcome>();

        for (NewValue row : newValues) {
            String name = trimmed(row.valueName);
            String shown = trimmed(row.label);
            if (String.isBlank(name) && String.isBlank(shown)) {
                // an empty row is simply ignored, so a spare row never stops a save
                continue;
            }
            RowOutcome outcome = new RowOutcome();
            outcome.label = shown;
            outcome.valueName = name;
            answer.rows.add(outcome);

            if (String.isBlank(name) || String.isBlank(shown)) {
                outcome.problem = BLANK_VALUE;
            } else if (name.length() > 255 || shown.length() > 255) {
                outcome.problem = TOO_LONG;
            } else if (taken.contains(name.toLowerCase()) || taken.contains(shown.toLowerCase())) {
                outcome.problem = ALREADY_ON_FIELD;
            } else if (inThisSave.contains(name.toLowerCase()) || inThisSave.contains(shown.toLowerCase())) {
                outcome.problem = TWICE_IN_LIST;
            } else {
                inThisSave.add(name.toLowerCase());
                inThisSave.add(shown.toLowerCase());
                worthSending.add(outcome);
            }
        }

        if (answer.rows.isEmpty()) {
            throw error(NOTHING_TO_ADD);
        }
        if (worthSending.isEmpty()) {
            // nothing survived the checks, so the field is never read or written
            answer.message = ADDED_NONE;
            return answer;
        }

        // One read and one write for the whole set
        String fieldId = fieldIdOf(field);
        Map<String, Object> metadata = metadataOf(fieldId);
        List<Object> values = valuesOf(metadata);

        for (RowOutcome outcome : worthSending) {
            Map<String, Object> existing = valueNamed(values, outcome.valueName);
            if (existing != null) {
                // Somebody added it between the describe and now, or it is there but switched off
                if (isOn(existing)) {
                    outcome.problem = ALREADY_ON_FIELD;
                } else {
                    outcome.problem = SWITCHED_OFF;
                    outcome.canReactivate = true;
                    answer.reactivatable.add((String) existing.get('valueName'));
                }
                continue;
            }
            values.add(new Map<String, Object>{
                'valueName' => outcome.valueName, 'label' => outcome.label, 'default' => false, 'isActive' => true
            });
            outcome.added = true;
            answer.addedCount++;
        }

        if (answer.addedCount > 0) {
            save(fieldId, metadata);
        }
        answer.message = messageFor(answer);
        return answer;
    }

    // Switches values that are on the field but off back on, in one write
    @AuraEnabled
    public static BulkResult reactivateValues(String fieldApiName, List<String> valueNames) {
        String field = checked(fieldApiName);
        if (valueNames == null || valueNames.isEmpty()) {
            throw error(NOTHING_TO_ADD);
        }

        String fieldId = fieldIdOf(field);
        Map<String, Object> metadata = metadataOf(fieldId);
        List<Object> values = valuesOf(metadata);

        BulkResult answer = new BulkResult();
        for (String wanted : valueNames) {
            String name = trimmed(wanted);
            RowOutcome outcome = new RowOutcome();
            outcome.valueName = name;
            answer.rows.add(outcome);

            Map<String, Object> existing = valueNamed(values, name);
            if (existing == null) {
                outcome.problem = NOT_THERE;
                continue;
            }
            outcome.label = (String) existing.get('label');
            if (isOn(existing)) {
                outcome.problem = ALREADY_ON_FIELD;
                continue;
            }
            existing.put('isActive', true);
            outcome.added = true;
            answer.addedCount++;
        }

        if (answer.addedCount > 0) {
            save(fieldId, metadata);
            answer.message = String.format(REACTIVATED, new List<Object>{ String.valueOf(answer.addedCount) });
        } else {
            answer.message = ADDED_NONE;
        }
        return answer;
    }

    private static String messageFor(BulkResult answer) {
        if (answer.addedCount == 0) {
            return ADDED_NONE;
        }
        if (answer.addedCount == 1) {
            for (RowOutcome outcome : answer.rows) {
                if (outcome.added) {
                    return String.format(ADDED_ONE, new List<Object>{ outcome.label });
                }
            }
        }
        return String.format(ADDED_MANY, new List<Object>{ String.valueOf(answer.addedCount) });
    }

    // =====================================================================================================
    // WHO MAY DO IT, AND TO WHAT
    // =====================================================================================================

    // Tests set this, because the user running them need not be the one whose permission is in question
    @TestVisible private static Boolean allowedInTest = null;

    // The callout runs as the named credential's integration user, so the person's own permission is what limits this:
    // somebody who could not add the value in Setup cannot add it here.
    @TestVisible
    private static Boolean mayChangePicklists() {
        if (allowedInTest != null) {
            return allowedInTest;
        }
        return [
            SELECT COUNT() FROM PermissionSetAssignment
            WHERE AssigneeId = :UserInfo.getUserId()
              AND PermissionSet.PermissionsCustomizeApplication = true
            WITH SYSTEM_MODE
        ] > 0;
    }

    // Only the fields the panel scores, so this can never be turned on another field
    @TestVisible
    private static String checked(String fieldApiName) {
        if (!mayChangePicklists()) {
            throw error(NOT_ALLOWED);
        }
        String wanted = trimmed(fieldApiName);
        for (Lead_Score_Field__mdt scored : [
            SELECT Field_API_Name__c FROM Lead_Score_Field__mdt WHERE Active__c = true WITH SYSTEM_MODE
        ]) {
            if (wanted.equalsIgnoreCase(trimmed(scored.Field_API_Name__c))) {
                return trimmed(scored.Field_API_Name__c);
            }
        }
        throw error(UNKNOWN_FIELD);
    }

    // Tests set this, so they do not depend on the values a particular org's field happens to carry
    @TestVisible private static Set<String> onTheFieldInTest = null;

    // Every value and label the field offers today, lower-cased
    private static Set<String> onTheField(String fieldApiName) {
        if (onTheFieldInTest != null) {
            return onTheFieldInTest;
        }
        Set<String> taken = new Set<String>();
        Schema.SObjectField field = Lead.SObjectType.getDescribe().fields.getMap().get(fieldApiName);
        if (field == null) {
            return taken;
        }
        for (Schema.PicklistEntry entry : field.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                taken.add(entry.getValue().toLowerCase());
                taken.add(entry.getLabel().toLowerCase());
            }
        }
        return taken;
    }

    // =====================================================================================================
    // THE ORG'S OWN TOOLING API
    // =====================================================================================================

    // The field's Tooling id, which its address needs
    private static String fieldIdOf(String fieldApiName) {
        String soql = 'SELECT Id FROM CustomField WHERE TableEnumOrId = \'' + LEAD_TABLE
            + '\' AND DeveloperName = \'' + fieldApiName.removeEnd('__c') + '\'';
        Map<String, Object> body = send('GET',
            '/services/data/' + API_VERSION + '/tooling/query/?q=' + EncodingUtil.urlEncode(soql, 'UTF-8'), null);
        List<Object> records = (List<Object>) body.get('records');
        if (records == null || records.isEmpty()) {
            throw error(FIELD_NOT_FOUND);
        }
        return (String) ((Map<String, Object>) records[0]).get('Id');
    }

    private static Map<String, Object> metadataOf(String fieldId) {
        Map<String, Object> body = send('GET',
            '/services/data/' + API_VERSION + '/tooling/sobjects/CustomField/' + fieldId, null);
        return (Map<String, Object>) body.get('Metadata');
    }

    // The whole value set is written back at once, so it is read immediately before this and never held across a screen:
    // two administrators saving at the same moment would otherwise wipe each other's values.
    private static void save(String fieldId, Map<String, Object> metadata) {
        String payload = JSON.serialize(new Map<String, Object>{ 'Metadata' => withoutNulls(metadata) });
        send('PATCH', '/services/data/' + API_VERSION + '/tooling/sobjects/CustomField/' + fieldId, payload);
    }

    private static Map<String, Object> send(String method, String path, String body) {
        HttpRequest req = new HttpRequest();
        req.setMethod(method);
        req.setEndpoint(CREDENTIAL + path);
        req.setHeader('Content-Type', 'application/json');
        req.setTimeout(60000);
        if (body != null) {
            req.setBody(body);
        }
        HttpResponse res;
        try {
            res = new Http().send(req);
        } catch (Exception e) {
            // No credential, no principal access, or the endpoint is not allowed: all of them land here
            throw error(String.format(NO_CONNECTION, new List<Object>{ e.getMessage() }));
        }
        if (res.getStatusCode() < 200 || res.getStatusCode() >= 300) {
            throw error(String.format(CALL_FAILED, new List<Object>{ reasonFrom(res) }));
        }
        if (String.isBlank(res.getBody())) {
            return new Map<String, Object>();
        }
        return (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
    }

    // Salesforce answers an error as a list of {message, errorCode}; anything else falls back to the status
    private static String reasonFrom(HttpResponse res) {
        try {
            Object parsed = JSON.deserializeUntyped(res.getBody());
            if (parsed instanceof List<Object>) {
                List<Object> errors = (List<Object>) parsed;
                if (!errors.isEmpty()) {
                    Object message = ((Map<String, Object>) errors[0]).get('message');
                    if (message != null) {
                        return String.valueOf(message);
                    }
                }
            }
        } catch (Exception ignored) {
            // the status on its own still tells the person something went wrong
        }
        return 'HTTP ' + res.getStatusCode();
    }

    // =====================================================================================================
    // THE VALUE SET
    // =====================================================================================================

    @TestVisible
    private static List<Object> valuesOf(Map<String, Object> metadata) {
        Map<String, Object> valueSet = metadata == null ? null : (Map<String, Object>) metadata.get('valueSet');
        Map<String, Object> definition = valueSet == null
            ? null : (Map<String, Object>) valueSet.get('valueSetDefinition');
        List<Object> values = definition == null ? null : (List<Object>) definition.get('value');
        if (values == null) {
            // A field that takes its values from a Global Value Set has none of its own; it is changed in that set
            throw error(UNKNOWN_FIELD);
        }
        return values;
    }

    private static Map<String, Object> valueNamed(List<Object> values, String name) {
        for (Object item : values) {
            Map<String, Object> value = (Map<String, Object>) item;
            if (name.equalsIgnoreCase(String.valueOf(value.get('valueName')))) {
                return value;
            }
        }
        return null;
    }

    // Salesforce leaves isActive null for a value that is on, and false for one that is switched off
    private static Boolean isOn(Map<String, Object> value) {
        Object flag = value.get('isActive');
        return flag == null || (Boolean) flag;
    }

    // The Tooling API refuses a body that carries nulls ("Cannot deserialize instance of complexvalue from VALUE_NULL"),
    // so every empty property is dropped before the field goes back. Dropping a null isActive is safe: a value with no
    // isActive is an active one.
    @TestVisible
    private static Object withoutNulls(Object value) {
        if (value instanceof Map<String, Object>) {
            Map<String, Object> kept = new Map<String, Object>();
            for (String key : ((Map<String, Object>) value).keySet()) {
                Object item = ((Map<String, Object>) value).get(key);
                if (item != null) {
                    kept.put(key, withoutNulls(item));
                }
            }
            return kept;
        }
        if (value instanceof List<Object>) {
            List<Object> kept = new List<Object>();
            for (Object item : (List<Object>) value) {
                if (item != null) {
                    kept.add(withoutNulls(item));
                }
            }
            return kept;
        }
        return value;
    }

    private static String trimmed(String value) {
        return value == null ? '' : value.trim();
    }

    private static AuraHandledException error(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }
}