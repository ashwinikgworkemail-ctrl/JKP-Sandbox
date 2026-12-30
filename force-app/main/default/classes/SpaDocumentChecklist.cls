/**
 * BRD SW 18 - 20: the SPA document checklist.
 *
 * The list comes from the Document Master: the master named "SPA Documents" for the applicant's Customer Type
 * (Buyer Type Individual or Company), with its Document categories as the items - Mandatory, in Sort Order. An
 * item with a Condition Field (a checkbox on the Account, e.g. Dual_Citizen__c) is listed only when that box is
 * ticked. These masters have no Case Type and no Record Type, so the case checklists and the SharePoint folder
 * set-up never pick them up.
 *
 * Every applicant on the booking has their own list. Files are collected on the Booking Form, sent to SharePoint in
 * pieces like every other upload (c/sharePointUploader), and kept in the applicant account's "My Documents" folder
 * (DocumentCreationHandler.MY_DOCUMENTS), one Sub Document per file tagged with its item (Document_Type__c). A file Customer Service returns (SW 20.5) stops counting
 * until a new one is uploaded.
 *
 * Items that share an Either-Of Group (e.g. NIC and Passport, group "Identity") are asked for as a choice: the
 * group is met once any one of them has a file.
 *
 * The same check gates Collect Documents for SPA (SW 18) and the CS approval (SW 20): nothing missing that is
 * mandatory, and every either-of group met.
 */
public without sharing class SpaDocumentChecklist {

    public static final String MASTER_NAME = 'SPA Documents';

    public class FileView {
        @AuraEnabled public Id id;
        @AuraEnabled public String name;
        @AuraEnabled public Boolean returned;
        @AuraEnabled public String returnReason;
        @AuraEnabled public Datetime uploadedOn;
    }

    public class Item {
        @AuraEnabled public String key;          // accountId|item name
        @AuraEnabled public String name;
        @AuraEnabled public Boolean mandatory;
        @AuraEnabled public Boolean present;     // at least one file not returned
        @AuraEnabled public Boolean returned;    // its files were all returned
        @AuraEnabled public String oneOfLabel;   // either-of group, as people read it: "NIC or Passport"
        @AuraEnabled public Boolean oneOfMet;    // some item of its group has a file
        @AuraEnabled public List<FileView> files = new List<FileView>();
        public String oneOfGroup;
    }

    public class ApplicantList {
        @AuraEnabled public Id accountId;
        @AuraEnabled public String accountName;
        @AuraEnabled public String customerType;
        @AuraEnabled public Boolean noList;      // no master for this customer type
        @AuraEnabled public List<Item> items = new List<Item>();
    }

    /** Every applicant's checklist on each booking (primary first). */
    public static Map<Id, List<ApplicantList>> forBookings(Set<Id> opportunityIds) {
        Map<Id, List<ApplicantList>> result = new Map<Id, List<ApplicantList>>();
        Map<Id, List<Id>> accountsByOpp = new Map<Id, List<Id>>();
        Set<Id> accountIds = new Set<Id>();
        for (Applicant__c a : [
            SELECT Opportunity__c, Account__c FROM Applicant__c
            WHERE Opportunity__c IN :opportunityIds AND Account__c != null
            ORDER BY IsPrimary__c DESC, CreatedDate ASC
        ]) {
            if (!accountsByOpp.containsKey(a.Opportunity__c)) {
                accountsByOpp.put(a.Opportunity__c, new List<Id>());
            }
            if (!accountsByOpp.get(a.Opportunity__c).contains(a.Account__c)) {
                accountsByOpp.get(a.Opportunity__c).add(a.Account__c);
            }
            accountIds.add(a.Account__c);
        }
        // A booking with no applicant rows yet: the booking's own account
        for (Opportunity opp : [SELECT Id, AccountId FROM Opportunity WHERE Id IN :opportunityIds AND AccountId != null]) {
            if (!accountsByOpp.containsKey(opp.Id)) {
                accountsByOpp.put(opp.Id, new List<Id>{ opp.AccountId });
                accountIds.add(opp.AccountId);
            }
        }
        Map<Id, ApplicantList> byAccount = forAccounts(accountIds);
        for (Id oppId : opportunityIds) {
            List<ApplicantList> lists = new List<ApplicantList>();
            if (accountsByOpp.containsKey(oppId)) {
                for (Id accountId : accountsByOpp.get(oppId)) {
                    if (byAccount.containsKey(accountId)) {
                        lists.add(byAccount.get(accountId));
                    }
                }
            }
            result.put(oppId, lists);
        }
        return result;
    }

    /** What is still missing on each booking, as "Name: item, item" - empty when complete. */
    public static Map<Id, List<String>> missing(Set<Id> opportunityIds) {
        Map<Id, List<String>> result = new Map<Id, List<String>>();
        Map<Id, List<ApplicantList>> lists = forBookings(opportunityIds);
        for (Id oppId : lists.keySet()) {
            List<String> gaps = new List<String>();
            for (ApplicantList applicant : lists.get(oppId)) {
                if (applicant.noList) {
                    gaps.add(applicant.accountName + ': no SPA document list for Customer Type "'
                        + (String.isBlank(applicant.customerType) ? 'blank' : applicant.customerType)
                        + '" - set the Customer Type on the account');
                    continue;
                }
                List<String> items = new List<String>();
                Set<String> groupsReturned = new Set<String>();
                for (Item i : applicant.items) {
                    if (i.oneOfGroup != null && i.returned) {
                        groupsReturned.add(i.oneOfGroup);
                    }
                }
                Set<String> groupsListed = new Set<String>();
                for (Item i : applicant.items) {
                    if (i.mandatory && !i.present) {
                        items.add(i.name + (i.returned ? ' (returned by CS)' : ''));
                    } else if (i.oneOfGroup != null && !i.oneOfMet && groupsListed.add(i.oneOfGroup)) {
                        items.add(i.oneOfLabel + (groupsReturned.contains(i.oneOfGroup) ? ' (returned by CS)' : ''));
                    }
                }
                if (!items.isEmpty()) {
                    gaps.add(applicant.accountName + ': ' + String.join(items, ', '));
                }
            }
            result.put(oppId, gaps);
        }
        return result;
    }

    /** Each account's checklist, with the files already in its My Documents. */
    public static Map<Id, ApplicantList> forAccounts(Set<Id> accountIds) {
        Map<Id, ApplicantList> result = new Map<Id, ApplicantList>();
        if (accountIds == null || accountIds.isEmpty()) {
            return result;
        }
        Map<String, List<Document_category__c>> byType = mastersByType();
        Set<String> conditionFields = new Set<String>();
        for (List<Document_category__c> items : byType.values()) {
            for (Document_category__c c : items) {
                if (String.isNotBlank(c.Condition_Field__c)) {
                    conditionFields.add(conditionField(c.Condition_Field__c));
                }
            }
        }
        Map<String, Schema.SObjectField> accountFields = Schema.SObjectType.Account.fields.getMap();
        List<String> columns = new List<String>{ 'Id', 'Name', 'Customer_Type__c' };
        Set<String> usable = new Set<String>();
        for (String f : conditionFields) {
            if (accountFields.containsKey(f.toLowerCase()) && !columns.contains(f)) {
                columns.add(f);
                usable.add(f);
            }
        }
        List<Account> accounts = (List<Account>) Database.query(
            'SELECT ' + String.join(columns, ', ') + ' FROM Account WHERE Id IN :accountIds', AccessLevel.SYSTEM_MODE);

        Map<Id, Map<String, List<FileView>>> filesByAccount = filesByAccount(accountIds);
        for (Account acc : accounts) {
            ApplicantList checklist = new ApplicantList();
            checklist.accountId = acc.Id;
            checklist.accountName = acc.Name;
            checklist.customerType = acc.Customer_Type__c;
            List<Document_category__c> master = String.isBlank(acc.Customer_Type__c) ? null : byType.get(acc.Customer_Type__c.toLowerCase());
            checklist.noList = master == null;
            Map<String, List<FileView>> files = filesByAccount.containsKey(acc.Id) ? filesByAccount.get(acc.Id) : new Map<String, List<FileView>>();
            if (master != null) {
                for (Document_category__c c : master) {
                    if (String.isNotBlank(c.Condition_Field__c) && !conditionMet(acc, c.Condition_Field__c, usable)) {
                        continue;
                    }
                    Item i = new Item();
                    i.key = acc.Id + '|' + c.Name;
                    i.name = c.Name;
                    i.mandatory = c.Mandatory__c == true;
                    i.files = files.containsKey(c.Name.toLowerCase()) ? files.get(c.Name.toLowerCase()) : new List<FileView>();
                    i.present = false;
                    for (FileView f : i.files) {
                        if (f.returned != true) {
                            i.present = true;
                        }
                    }
                    i.returned = !i.present && !i.files.isEmpty();
                    i.oneOfGroup = String.isBlank(c.Either_Of_Group__c) ? null : c.Either_Of_Group__c.trim().toLowerCase();
                    checklist.items.add(i);
                }
                markEitherOfGroups(checklist.items);
            }
            result.put(acc.Id, checklist);
        }
        return result;
    }

    /** Is this item on the account's list? Guards the upload. */
    public static Boolean isItemFor(Id accountId, String itemName) {
        ApplicantList checklist = forAccounts(new Set<Id>{ accountId }).get(accountId);
        if (checklist == null || String.isBlank(itemName)) {
            return false;
        }
        for (Item i : checklist.items) {
            if (i.name.equalsIgnoreCase(itemName.trim())) {
                return true;
            }
        }
        return false;
    }

    /**
     * The account's My Documents folder (Document__c) a checklist file is uploaded into. The browser sends the file
     * to SharePoint in pieces (c/sharePointUploader), so there is no size limit beyond the SharePoint setting's.
     */
    public static Id myDocumentsFolder(Id accountId) {
        List<Document__c> folders = DocumentCreationHandler.accountLevelDocuments(new Set<Id>{ accountId });
        Document__c folder = folders.isEmpty() ? null : folders[0];
        if (folder == null || String.isBlank(folder.Document_Id__c)) {
            throw new ChecklistException('The customer\'s My Documents folder is not ready in SharePoint yet. Try again in a minute; if it persists, ask an administrator.');
        }
        return folder.Id;
    }

    /** Records an uploaded file (its Sub Document in the account's My Documents) against its checklist item. */
    public static void tag(Id subDocumentId, Id accountId, String itemName) {
        Id folderId = myDocumentsFolder(accountId);
        List<Sub_Document__c> files = [SELECT Id, Document__c FROM Sub_Document__c WHERE Id = :subDocumentId LIMIT 1];
        if (files.isEmpty() || files[0].Document__c != folderId) {
            throw new ChecklistException('The uploaded file is not in this customer\'s My Documents.');
        }
        update new Sub_Document__c(Id = subDocumentId, Document_Type__c = itemName.trim().left(255));
    }

    /** SW 20.5: CS returns these items (keys accountId|item): their current files stop counting. */
    public static void returnItems(List<String> keys, String reason) {
        if (keys == null || keys.isEmpty()) {
            return;
        }
        Map<Id, Set<String>> itemsByAccount = new Map<Id, Set<String>>();
        for (String key : keys) {
            List<String> parts = key.split('\\|', 2);
            if (parts.size() != 2) {
                continue;
            }
            Id accountId = Id.valueOf(parts[0]);
            if (!itemsByAccount.containsKey(accountId)) {
                itemsByAccount.put(accountId, new Set<String>());
            }
            itemsByAccount.get(accountId).add(parts[1].toLowerCase());
        }
        Set<Id> folderIds = new Map<Id, Document__c>(DocumentCreationHandler.accountLevelDocuments(itemsByAccount.keySet())).keySet();
        List<Sub_Document__c> toReturn = new List<Sub_Document__c>();
        for (Sub_Document__c f : [
            SELECT Id, Document_Type__c, Document__r.Account__c FROM Sub_Document__c
            WHERE Document__c IN :folderIds AND Document_Type__c != null AND Returned__c = false
        ]) {
            Set<String> items = itemsByAccount.get(f.Document__r.Account__c);
            if (items != null && items.contains(f.Document_Type__c.toLowerCase())) {
                toReturn.add(new Sub_Document__c(Id = f.Id, Returned__c = true,
                    Return_Reason__c = String.isBlank(reason) ? null : reason.left(255)));
            }
        }
        if (!toReturn.isEmpty()) {
            update toReturn;
        }
    }

    // ------------------------------------------------------------ helpers

    /** Either-of groups: the label ("NIC or Passport") and whether any item of the group has a file. */
    private static void markEitherOfGroups(List<Item> items) {
        Map<String, List<Item>> byGroup = new Map<String, List<Item>>();
        for (Item i : items) {
            if (i.oneOfGroup != null) {
                if (!byGroup.containsKey(i.oneOfGroup)) {
                    byGroup.put(i.oneOfGroup, new List<Item>());
                }
                byGroup.get(i.oneOfGroup).add(i);
            }
        }
        for (List<Item> members : byGroup.values()) {
            List<String> names = new List<String>();
            Boolean met = false;
            for (Item i : members) {
                names.add(i.name);
                met = met || i.present;
            }
            String label = names.size() == 1 ? names[0] : String.join(names, ' or ');
            for (Item i : members) {
                i.oneOfLabel = label;
                i.oneOfMet = met;
            }
        }
    }

    /*
     * A conditional item's Condition Field is either a checkbox on the account (Is_Dual_Citizen__c) or a
     * multi-select picklist and one of its values (SPA_Conditions__c: Dual Citizen). The item is on the
     * customer's list only when the box is ticked or the value is among the ones ticked. A condition naming a
     * field that does not exist keeps the item off the list rather than breaking the checklist.
     */
    @TestVisible
    private static String conditionField(String condition) {
        String c = condition.trim();
        return c.contains(':') ? c.substringBefore(':').trim() : c;
    }

    @TestVisible
    private static Boolean conditionMet(SObject record, String condition, Set<String> usable) {
        String field = conditionField(condition);
        if (!usable.contains(field)) {
            return false;
        }
        Object current = record.get(field);
        if (!condition.contains(':')) {
            return current == true;
        }
        String wanted = condition.substringAfter(':').trim();
        if (current == null || String.isBlank(wanted)) {
            return false;
        }
        for (String ticked : String.valueOf(current).split(';')) {
            if (ticked.trim().equalsIgnoreCase(wanted)) {
                return true;
            }
        }
        return false;
    }

    private static Map<String, List<Document_category__c>> mastersByType() {
        Map<String, List<Document_category__c>> result = new Map<String, List<Document_category__c>>();
        for (Document_Master__c master : [
            SELECT Buyer_Type__c,
                   (SELECT Name, Mandatory__c, Sort_Order__c, Condition_Field__c, Either_Of_Group__c
                    FROM Document_Categories__r ORDER BY Sort_Order__c NULLS LAST, Name)
            FROM Document_Master__c
            WHERE Name LIKE :MASTER_NAME + '%' AND Case_Type__c = null AND Record_Type__c = null AND Buyer_Type__c != null
            ORDER BY CreatedDate DESC
        ]) {
            String type = master.Buyer_Type__c.toLowerCase();
            if (!result.containsKey(type)) {   // the newest master per type is the current version
                result.put(type, master.Document_Categories__r);
            }
        }
        return result;
    }

    private static Map<Id, Map<String, List<FileView>>> filesByAccount(Set<Id> accountIds) {
        Map<Id, Map<String, List<FileView>>> result = new Map<Id, Map<String, List<FileView>>>();
        Set<Id> folderIds = new Map<Id, Document__c>(DocumentCreationHandler.accountLevelDocuments(accountIds)).keySet();
        for (Sub_Document__c f : [
            SELECT Id, Name, Document_Type__c, Returned__c, Return_Reason__c, Document__r.Account__c, CreatedDate
            FROM Sub_Document__c WHERE Document__c IN :folderIds AND Document_Type__c != null
            ORDER BY CreatedDate ASC
        ]) {
            Id accountId = f.Document__r.Account__c;
            String type = f.Document_Type__c.toLowerCase();
            if (!result.containsKey(accountId)) {
                result.put(accountId, new Map<String, List<FileView>>());
            }
            if (!result.get(accountId).containsKey(type)) {
                result.get(accountId).put(type, new List<FileView>());
            }
            FileView v = new FileView();
            v.id = f.Id;
            v.name = f.Name;
            v.returned = f.Returned__c;
            v.returnReason = f.Return_Reason__c;
            v.uploadedOn = f.CreatedDate;
            result.get(accountId).get(type).add(v);
        }
        return result;
    }

    public class ChecklistException extends Exception {}
}