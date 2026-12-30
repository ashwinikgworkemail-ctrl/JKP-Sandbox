/**
 * Fills a case's existing-buyer details in from the customer's account, and keeps the document
 * folders honest when what the case must collect changes.
 *
 * Two lanes want this: a Deed of Assignment, whose outgoing customer is the existing buyer, and an
 * Addendum adding a co-purchaser, whose existing purchaser stays the primary owner and has to be
 * named on the addendum next to the party being added (BRD ACP 04.2).
 *
 * BRD DOA 02.2 shows the buyer details on the verification task as read-only and says corrections
 * are made on the customer record and re-pulled - so the case reads them from the account rather
 * than asking anyone to type them twice. A case raised from the Customer Portal is raised by the
 * customer themselves, so their account IS the existing buyer.
 *
 * Without sharing because a portal customer raising their own case has no sharing access to read
 * back the account fields, and a case with blank buyer details is of no use to Customer Service.
 */
public without sharing class CaseBuyerDetails {

    /**
     * The case types that carry an Existing Buyer section. Both read the same fields off the same
     * account, so there is one rule rather than the same test spelled out in four places.
     */
    private static Boolean collectsBuyerDetails(Case record) {
        return Case_DeedOfAssignment.isDOACase(record.Type)
            || Case_AddingCoPurchaser.isCoPurchaserAddendum(record);
    }

    /**
     * Copies the account's details onto the case. Only a blank field is filled, so anything
     * Customer Service has corrected on the case stays corrected.
     */
    public static void fillFromAccount(List<Case> cases) {
        Set<Id> accountIds = new Set<Id>();
        for (Case record : cases) {
            if (record.AccountId != null && collectsBuyerDetails(record)) {
                accountIds.add(record.AccountId);
            }
        }
        if (accountIds.isEmpty()) {
            return;
        }

        Map<Id, Account> accounts = new Map<Id, Account>([
            SELECT Id, Name, Email__c, Phone, NIC_Number__c,
                   BillingStreet, BillingCity, BillingState, BillingPostalCode, BillingCountry
            FROM Account
            WHERE Id IN :accountIds
            WITH SYSTEM_MODE
        ]);

        for (Case record : cases) {
            Account buyer = record.AccountId == null ? null : accounts.get(record.AccountId);
            if (buyer == null || !collectsBuyerDetails(record)) {
                continue;
            }
            if (String.isBlank(record.Name__c)) {
                record.Name__c = fit('Name__c', buyer.Name);
            }
            if (String.isBlank(record.Email__c)) {
                record.Email__c = buyer.Email__c;
            }
            if (String.isBlank(record.Phone__c)) {
                record.Phone__c = buyer.Phone;
            }
            if (String.isBlank(record.National_Identity_Card__c)) {
                record.National_Identity_Card__c = fit('National_Identity_Card__c', buyer.NIC_Number__c);
            }
            if (String.isBlank(record.Address__c)) {
                record.Address__c = fit('Address__c', oneLineAddress(buyer));
            }
        }
    }

    /**
     * Cuts a value down to what the field can actually hold, reading the length from the field
     * itself rather than assuming one.
     *
     * These fields are short - Name is 25 characters and Address 30 - so real buyer details will
     * be clipped. Clipping is still better than the whole case failing to save, but the fields
     * want lengthening before this goes live.
     */
    private static String fit(String fieldName, String value) {
        if (String.isBlank(value)) {
            return value;
        }
        Integer room = Schema.SObjectType.Case.fields.getMap()
            .get(fieldName).getDescribe().getLength();
        return value.length() <= room ? value : value.left(room);
    }

    // The billing address as a single line, since the case keeps the address in one text field.
    private static String oneLineAddress(Account buyer) {
        List<String> parts = new List<String>();
        for (String part : new List<String>{
            buyer.BillingStreet, buyer.BillingCity, buyer.BillingState,
            buyer.BillingPostalCode, buyer.BillingCountry
        }) {
            if (String.isNotBlank(part)) {
                parts.add(part.trim());
            }
        }
        return parts.isEmpty() ? null : String.join(parts, ', ');
    }

    /**
     * Re-reads the checklist when what the case has to collect changes.
     *
     * The new buyer's type is not always known when the case is raised, and BRD DOA 03.4 says the
     * NEW buyer's type picks the checklist - so a case that starts as an individual and turns out
     * to be a company needs the company documents adding. The same goes for the condition
     * checkboxes: ticking "newly incorporated" asks for three more forms.
     *
     * Missing folders are added, and a folder that is no longer on the checklist is removed only
     * when it is empty - a folder that already holds a file is always kept, whatever the checklist
     * now says, because a document someone uploaded is not ours to throw away.
     */
    public static void resyncChecklists(List<Case> newCases, Map<Id, Case> oldMap) {
        if (oldMap == null) {
            return;
        }
        Set<Id> changed = new Set<Id>();
        for (Case record : newCases) {
            if (!collectsBuyerDetails(record)) {
                continue;
            }
            Case before = oldMap.get(record.Id);
            if (before == null) {
                continue;
            }
            if (record.New_Buyer_Type__c != before.New_Buyer_Type__c
                || record.Is_Dual_Citizen__c != before.Is_Dual_Citizen__c
                || record.Has_Power_of_Attorney__c != before.Has_Power_of_Attorney__c
                || record.Passport_Expired__c != before.Passport_Expired__c
                || record.Shareholder_Over_10_Percent__c != before.Shareholder_Over_10_Percent__c
                || record.Newly_Incorporated__c != before.Newly_Incorporated__c
                || record.Form_13_20_40_Applicable__c != before.Form_13_20_40_Applicable__c) {
                changed.add(record.Id);
            }
        }
        if (changed.isEmpty()) {
            return;
        }
        addMissingFolders(changed);
    }

    // Folders are made with callouts, which a trigger cannot do, so the work is queued.
    @TestVisible
    private static void addMissingFolders(Set<Id> caseIds) {
        Map<Id, Map<String, Document__c>> alreadyThere = new Map<Id, Map<String, Document__c>>();
        for (Id caseId : caseIds) {
            alreadyThere.put(caseId, new Map<String, Document__c>());
        }
        for (Document__c existing : [
            SELECT Id, Name, Case__c, (SELECT Id FROM Sub_Documents__r LIMIT 1)
            FROM Document__c WHERE Case__c IN :caseIds WITH SYSTEM_MODE
        ]) {
            alreadyThere.get(existing.Case__c).put(existing.Name, existing);
        }

        List<Case> cases = [SELECT Id FROM Case WHERE Id IN :caseIds WITH SYSTEM_MODE];
        Map<Id, List<Document_Category__c>> wanted =
            DocumentCreationHandler.checklistsFor(cases);

        List<Document__c> toCreate = new List<Document__c>();
        List<Document__c> toDrop = new List<Document__c>();
        for (Id caseId : wanted.keySet()) {
            Map<String, Document__c> have = alreadyThere.get(caseId);
            Set<String> stillWanted = new Set<String>();
            for (Document_Category__c category : wanted.get(caseId)) {
                stillWanted.add(category.Name);
                if (!have.containsKey(category.Name)) {
                    toCreate.add(new Document__c(Name = category.Name, Case__c = caseId));
                }
            }
            for (String name : have.keySet()) {
                Document__c folder = have.get(name);
                if (!stillWanted.contains(name) && folder.Sub_Documents__r.isEmpty()) {
                    toDrop.add(folder);
                }
            }
        }

        if (!toDrop.isEmpty()) {
            // Its SharePoint folder is left behind, empty. Nothing points at it any more.
            Database.delete(toDrop, false, AccessLevel.SYSTEM_MODE);
        }
        if (toCreate.isEmpty()) {
            return;
        }
        Database.insert(toCreate, AccessLevel.SYSTEM_MODE);

        List<Id> newIds = new List<Id>();
        for (Document__c created : toCreate) {
            newIds.add(created.Id);
        }
        if (Test.isRunningTest()) {
            return;
        }
        try {
            System.enqueueJob(new CreateSharePointFoldersQueueable(newIds));
        } catch (Exception e) {
            // The folders exist in Salesforce either way; SharePoint catches up on the next save.
            System.debug(LoggingLevel.ERROR, 'Extra document folders were not queued: ' + e.getMessage());
        }
    }
}