// Creates the Document records of new accounts, projects and opportunities. Without sharing because the SharePoint job
// that calls it runs as whoever created the record, which can be a portal partner adding an executive: partners have
// no sharing access to Document categories or to the new account, and the Documents would silently not be created.
public without sharing class DocumentCreationHandler {

    // Record types (lower case) whose records get Documents: those a Document Master with categories names in its
    // Record Type, for example "Channel partner" for Channel Partner accounts
    public static Set<String> recordTypesWithDocuments() {
        Set<String> names = new Set<String>();
        for (Document_Category__c category : new Categories().withRecordType()) {
            names.add(category.Document_Master__r.Record_Type__c.toLowerCase());
        }
        return names;
    }

    // The one folder a customer keeps on their account rather than on each booking
    public static final String MY_DOCUMENTS = 'My Documents';

    /**
     * The customer's "My Documents" on each of these accounts: kept once in the account's own SharePoint folder, and
     * shown on the account page and on every booking of the account, so a customer with three bookings has one
     * My Documents, not three. Only this folder is shared with the bookings; the account's other folders stay on the
     * account (see accountFolders).
     */
    public static List<Document__c> accountLevelDocuments(Set<Id> accountIds) {
        List<Document__c> mine = new List<Document__c>();
        for (Document__c doc : accountFolders(accountIds)) {
            if (doc.Name != null && doc.Name.equalsIgnoreCase(MY_DOCUMENTS)) {
                mine.add(doc);
            }
        }
        return mine;
    }

    /**
     * Every top-level folder on these accounts: the categories of the Document Master for the account's record type.
     * A Document that also points at an opportunity, a case, a lead or a parent folder belongs to that record instead
     * (a converted lead's documents carry both the account and the opportunity), so it is not one of these.
     */
    public static List<Document__c> accountFolders(Set<Id> accountIds) {
        if (accountIds == null || accountIds.isEmpty()) {
            return new List<Document__c>();
        }
        return [
            SELECT Id, Name, Status__c, Document_Id__c, Account__c, Opportunity__c
            FROM Document__c
            WHERE Account__c IN :accountIds
              AND Opportunity__c = null AND Case__c = null AND Lead__c = null AND Parent_Document__c = null
            WITH SYSTEM_MODE
            ORDER BY CreatedDate, Name
        ];
    }

    // The categories, by name, of the Document Master for this record type (in any capitalisation)
    public static List<Document_Category__c> categoriesForRecordType(String recordTypeName) {
        List<Document_Category__c> categories = new List<Document_Category__c>();
        if (String.isBlank(recordTypeName)) {
            return categories;
        }
        for (Document_Category__c category : new Categories().withRecordType()) {
            if (category.Document_Master__r.Record_Type__c.equalsIgnoreCase(recordTypeName.trim())) {
                categories.add(category);
            }
        }
        return categories;
    }

    // Reads every category whoever runs it: the Partner Portal's guest user registers channel partners but has no
    // sharing access to Document categories
    private without sharing class Categories {
        List<Document_Category__c> withRecordType() {
            return [
                SELECT Id, Name, Document_Master__r.Record_Type__c
                FROM Document_Category__c
                WHERE Document_Master__r.Record_Type__c != null
                WITH SYSTEM_MODE
                ORDER BY Name
            ];
        }
    }

    /**
     * Which documents each of these cases has to collect, by case id.
     *
     * Shared so that the one answer serves both the folders made when a case is raised and the
     * folders added later when what the case must collect changes - see CaseBuyerDetails.
     */
    public static Map<Id, List<Document_Category__c>> checklistsFor(List<SObject> records) {
        return new CaseChecklists().forCases(records);
    }

    /**
     * Works out which documents each case has to collect.
     *
     * A case's checklist is the Document Master whose Case Type matches the case. Two things narrow
     * it further, each falling back to a master that leaves the field blank:
     *   - the SUB TYPE, where one case type covers several changes that ask for different papers.
     *     An Addendum is adding a car park, adding a co-purchaser or a price change, and only the
     *     co-purchaser list is the one in BRD ACP 02 (OAD 02.4 asks for the same per-type split).
     *   - the BUYER TYPE, where a type keeps one list for a person and another for a company, as a
     *     Deed of Assignment does; the NEW buyer's type picks between them (BRD DOA 03.1, 03.4).
     *
     * A category naming a Condition Field is only asked for when that checkbox is ticked on the case,
     * so a dual citizenship certificate is never demanded of someone who holds one passport
     * (BRD DOA 03.5).
     *
     * Without sharing because the caller runs as whoever created the case, who need not have sharing
     * access to Document Masters - and a case with no folders is worse than useless.
     */
    private without sharing class CaseChecklists {

        Map<Id, List<Document_Category__c>> forCases(List<SObject> records) {
            Map<Id, List<Document_Category__c>> result = new Map<Id, List<Document_Category__c>>();
            Set<Id> caseIds = new Set<Id>();
            for (SObject record : records) {
                if (record.getSObjectType() == Case.SObjectType) {
                    caseIds.add(record.Id);
                    result.put(record.Id, new List<Document_Category__c>());
                }
            }
            if (caseIds.isEmpty()) {
                return result;
            }

            // Keyed by case type, then by sub type, then by buyer type. The empty string holds a
            // master that applies whatever that field is - so a case type with one list for
            // everything still needs only one master.
            Map<String, Map<String, Map<String, List<Document_Category__c>>>> checklists =
                new Map<String, Map<String, Map<String, List<Document_Category__c>>>>();
            Set<String> conditionFields = new Set<String>();
            for (Document_Master__c master : [
                SELECT Case_Type__c, Case_Sub_Type__c, Buyer_Type__c,
                       (SELECT Name, Sort_Order__c, Condition_Field__c, Mandatory__c
                        FROM Document_Categories__r ORDER BY Sort_Order__c NULLS LAST, Name)
                FROM Document_Master__c
                WHERE Case_Type__c != null
                WITH SYSTEM_MODE
            ]) {
                String type = master.Case_Type__c.toLowerCase();
                String subType = master.Case_Sub_Type__c == null ? '' : master.Case_Sub_Type__c.toLowerCase();
                String buyer = master.Buyer_Type__c == null ? '' : master.Buyer_Type__c.toLowerCase();
                if (!checklists.containsKey(type)) {
                    checklists.put(type, new Map<String, Map<String, List<Document_Category__c>>>());
                }
                if (!checklists.get(type).containsKey(subType)) {
                    checklists.get(type).put(subType, new Map<String, List<Document_Category__c>>());
                }
                checklists.get(type).get(subType).put(buyer, master.Document_Categories__r);
                for (Document_Category__c category : master.Document_Categories__r) {
                    if (String.isNotBlank(category.Condition_Field__c)) {
                        conditionFields.add(category.Condition_Field__c.trim());
                    }
                }
            }
            if (checklists.isEmpty()) {
                return result;
            }

            // Ask for the condition fields by name, and only the ones that actually exist, so a
            // condition left pointing at a deleted field cannot break every case in the org.
            Map<String, Schema.SObjectField> caseFields = Schema.SObjectType.Case.fields.getMap();
            List<String> columns = new List<String>{ 'Id', 'Type', 'Sub_Type__c', 'New_Buyer_Type__c' };
            Set<String> usable = new Set<String>();
            for (String field : conditionFields) {
                if (caseFields.containsKey(field.toLowerCase()) && !columns.contains(field)) {
                    columns.add(field);
                    usable.add(field);
                }
            }

            String soql = 'SELECT ' + String.join(columns, ', ') + ' FROM Case WHERE Id IN :caseIds';
            for (Case record : (List<Case>) Database.query(soql, AccessLevel.SYSTEM_MODE)) {
                if (String.isBlank(record.Type)) {
                    continue;
                }
                Map<String, Map<String, List<Document_Category__c>>> bySubType =
                    checklists.get(record.Type.toLowerCase());
                if (bySubType == null) {
                    continue;
                }
                String subType = record.Sub_Type__c == null ? '' : record.Sub_Type__c.toLowerCase();
                Map<String, List<Document_Category__c>> byBuyer = bySubType.containsKey(subType)
                    ? bySubType.get(subType)
                    : bySubType.get('');
                if (byBuyer == null) {
                    continue;
                }
                String buyer = record.New_Buyer_Type__c == null
                    ? '' : record.New_Buyer_Type__c.toLowerCase();
                List<Document_Category__c> chosen = byBuyer.containsKey(buyer)
                    ? byBuyer.get(buyer)
                    : byBuyer.get('');
                if (chosen == null) {
                    continue;
                }
                for (Document_Category__c category : chosen) {
                    String condition = category.Condition_Field__c == null
                        ? null : category.Condition_Field__c.trim();
                    if (String.isNotBlank(condition)) {
                        if (!usable.contains(condition) || record.get(condition) != true) {
                            continue;
                        }
                    }
                    result.get(record.Id).add(category);
                }
            }
            return result;
        }
    }

    public void CreateDocuments(List<SObject> sObjectList){
        try {
            System.debug('sObjectList==>'+sObjectList); 
            List<Document__c> documentsToInsert = new List<Document__c>();
            List<String> docIds = new List<String>();
            Map<String,List<Document_Category__c>> getAllData = new Map<String,List<Document_Category__c>>();
            // Categories left without a master (it was deleted) are skipped
            List<Document_Category__c> getAllDocumentCategorys  = [SELECT Id, Name, Document_Master__r.Name, Document_Master__c, Document_Master__r.Record_Type__c FROM Document_Category__c WHERE Document_Master__c != null WITH SYSTEM_MODE ORDER BY Name];
            for(Document_Category__c docCat : getAllDocumentCategorys){
                // Keyed by the master's Record Type when it has one, otherwise by its Name - in lower case, because the
                // Record Type picklist ("Channel partner") need not match the record type's own name ("Channel Partner")
                String key = (docCat.Document_Master__r.Record_Type__c != null
                    ? docCat.Document_Master__r.Record_Type__c
                    : docCat.Document_Master__r.Name).toLowerCase();
                if(!getAllData.containsKey(key)) {
                    getAllData.put(key, new List<Document_Category__c>());
                }
                getAllData.get(key).add(docCat);
            }
            System.debug('getAllData==>'+getAllData);

            // Resolved once for every case in the list, rather than a query per record inside the loop.
            Map<Id, List<Document_Category__c>> caseCategories = new CaseChecklists().forCases(sObjectList);

            for (SObject record : sObjectList){
                String recordName = record.getSObjectType().getDescribe().getLabel(); 
                System.debug('recordName==>'+recordName);
                // Accounts take their categories from a master that names their record type (the branch below); a master
                // named "Account" without a Record Type is not used for them
                if (recordName != 'Account' && recordName != 'Case' && getAllData.containsKey(recordName.toLowerCase())){
                    System.debug('Inside if condition in DocumentCreationHandler');
                    List<Document_Category__c> relatedCategories = getAllData.get(recordName.toLowerCase());
                    for (Document_Category__c category : relatedCategories) {
                        Document__c newDoc = new Document__c();
                        newDoc.Name = category.Name;
                        if(recordName == 'Project'){
                            newDoc.Project__c = record.Id;
                        }
                        else if(recordName == 'Opportunity'){
                            // JKP Opportunity has no record types, so its documents come from a Document Master named "Opportunity"
                            newDoc.Opportunity__c = record.Id;
                        }
                        // else if(recordName == 'Unit'){
                        //     newDoc.Unit__c = record.Id;   
                        // }
                        // else if(recordName == 'Project'){
                        //     newDoc.Project__c = record.Id;
                        // }
                        documentsToInsert.add(newDoc);
                    }
                }
                else if (recordName == 'Case') {
                    // A case's document set is chosen by its Type and, where the checklist differs for a
                    // person and a company, by the new buyer's type too. BRD DOA 03 keeps a separate list
                    // for each, and it is the NEW buyer's type that decides.
                    for (Document_Category__c category : caseCategories.get(record.Id)) {
                        Document__c newDoc = new Document__c();
                        newDoc.Name = category.Name;
                        newDoc.Case__c = record.Id;
                        documentsToInsert.add(newDoc);
                    }
                }
                else if(recordName == 'Account'){
                    Account acc = (Account) record;
                    Account acc1 = [SELECT Id,Name, RecordTypeId FROM Account WHERE Id = :acc.Id WITH SYSTEM_MODE LIMIT 1];
                    String recordType = Schema.SObjectType.Account.getRecordTypeInfosById().get(acc1.RecordTypeId).getName().toLowerCase();
                    System.debug('recordType==>'+recordType);
                    if (getAllData.containsKey(recordType)){
                        // One folder per category per account: a category the account already has a folder for
                        // (made earlier, or by the My Documents move) is not made again
                        Set<String> existing = new Set<String>();
                        for (Document__c held : accountFolders(new Set<Id>{ acc.Id })) {
                            existing.add(held.Name.toLowerCase());
                        }
                        List<Document_Category__c> relatedCategories = getAllData.get(recordType);
                        for (Document_Category__c category : relatedCategories) {
                            if (existing.contains(category.Name.toLowerCase())) {
                                continue;
                            }
                            Document__c newDoc = new Document__c();
                            newDoc.Name = category.Name;
                            newDoc.Account__c = record.Id;  
                            documentsToInsert.add(newDoc);
                        }
                    }
                }
                else if(recordName == 'Project') {
                    Project__c proj = (Project__c) record;
                    Project__c proj1 = [SELECT Id,Name FROM Project__c WHERE Id = :proj.Id WITH SYSTEM_MODE LIMIT 1];
                    Document__c newDoc = new Document__c();
                    newDoc.Name = proj1.Name;
                    newDoc.Project__c = record.Id;  
                    documentsToInsert.add(newDoc);
                     // ---- ADDED: also create documents from Document Category records for Project ----
                    if (getAllData.containsKey('project')) {
                        List<Document_Category__c> relatedCategories = getAllData.get('project');
                        for (Document_Category__c category : relatedCategories) {
                            Document__c catDoc = new Document__c();
                            catDoc.Name = category.Name;
                            catDoc.Project__c = record.Id;
                            documentsToInsert.add(catDoc);
                        }
                    }
                    // ---- END ADDED ----
                }
                // else if(recordName == 'Document'){
                //     Document__c doc = (Document__c) record;
                //     Document__c docRec = [SELECT Id,Name,Account__c,Account__r.Name, Account__r.RecordTypeId FROM Document__c WHERE Id = :doc.Id LIMIT 1];
                //     String recordType = Schema.SObjectType.Account.getRecordTypeInfosById().get(docRec.Account__r.RecordTypeId).getName();
                //     System.debug('recordType==>'+recordType);
                //     if (getAllData.containsKey(recordType)){
                //         List<Document_Category__c> relatedCategories = getAllData.get(recordType);
                //         for (Document_Category__c category : relatedCategories) {
                //             if(recordType == 'Customer'){
                //                 Document__c newDoc = new Document__c();
                //                 newDoc.Name = category.Name;
                //                 newDoc.Parent_Document__c = record.Id;
                //                 documentsToInsert.add(newDoc);
                //             }
                //         }
                //     }
                // }               
                System.debug('documentsToInsert==>'+documentsToInsert);
            }
            Database.insert(documentsToInsert, AccessLevel.SYSTEM_MODE);
            for(Document__c doc : documentsToInsert){
                docIds.add(doc.Id);
            }
            
            if(docIds.size() > 0){
                if(CreateSharePointFoldersQueueable.deferChildJobs){
                    // Running inside CreateSharePointFoldersQueueable.execute, where only one job may be
                    // enqueued - hand the ids back so they join that job's chain instead.
                    for(String newDocId : docIds){
                        CreateSharePointFoldersQueueable.deferredDocIds.add(Id.valueOf(newDocId));
                    }
                } else {
                    System.enqueueJob(new CreateSharePointFoldersQueueable(docIds));
                }
            }
            
        } catch (Exception e) {
            System.debug('Error in Creating Documents: ' + e.getMessage() + ' at line: ' + e.getLineNumber());
        } 
    }
}