/**
 * Keeps a case's Type and its record type in step.
 *
 * On screen the record type sets Type by itself, because each Case record type restricts Type to
 * its own single value and makes it the default. A record type's picklist default does not reach an
 * API insert, though, so a case raised through the REST ticket endpoint or a portal arrives with
 * the right Type and no record type - or, if a caller sets the record type alone, with no Type.
 *
 * Everything downstream reads Type: the Deed of Assignment engine gates on it, and the Document
 * Master picks a case's document folders by it. So the two must never disagree, whichever door the
 * case came in through.
 *
 * Only a blank side is ever filled in. A value someone has set is left exactly as they set it.
 */
public with sharing class CaseRecordTypeSync {

    // Each record type is named exactly as the Type value it stands for, so the describe gives the
    // mapping both ways and no query is needed.
    private static final Map<String, Schema.RecordTypeInfo> BY_NAME =
        Case.SObjectType.getDescribe().getRecordTypeInfosByName();
    private static final Map<Id, Schema.RecordTypeInfo> BY_ID =
        Case.SObjectType.getDescribe().getRecordTypeInfosById();

    public static void reconcile(List<Case> cases) {
        for (Case record : cases) {
            Schema.RecordTypeInfo current =
                record.RecordTypeId == null ? null : BY_ID.get(record.RecordTypeId);
            Boolean hasRecordType = current != null && !current.isMaster();
            Boolean hasType = String.isNotBlank(record.Type);

            if (hasType && !hasRecordType) {
                // A Type no record type covers - one of the retired values such as
                // "Other Addendum" - leaves the case on Master, which is the honest answer.
                Schema.RecordTypeInfo wanted = BY_NAME.get(record.Type.trim());
                if (wanted != null && wanted.isActive() && !wanted.isMaster()) {
                    record.RecordTypeId = wanted.getRecordTypeId();
                }
            } else if (hasRecordType && !hasType) {
                record.Type = current.getName();
            }

            // A Deed of Assignment collects a different set of documents for a person and for a
            // company, and the picklist default only applies on screen. Without this, a case
            // raised through the API or a portal gets no document folders at all.
            if (String.isBlank(record.New_Buyer_Type__c)
                    && Case_DeedOfAssignment.isDOACase(record.Type)) {
                record.New_Buyer_Type__c = 'Individual';
            }
        }
    }
}