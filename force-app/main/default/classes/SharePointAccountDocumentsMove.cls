// One-off: moves each customer's own folders (the categories of the Document Master for their record type, today
// "My Documents") from their bookings to their account, for customers set up before those folders were kept on the
// account. A customer with three bookings had three My Documents folders in SharePoint; afterwards they have one, in
// their account folder, and the account and every booking show that one (DocumentCreationHandler.accountLevelDocuments).
//
// For each customer account that has a SharePoint folder, and for each of those categories:
//   1. the account's folder: the one its Document already points at, else a folder of that name already in the
//      account folder, else a new one; a Document is made for it when the account has none
//   2. everything in each booking's folder of that name is moved into it. A moved file keeps its item id, so the
//      Sub Documents' links go on working; a name already taken is given a number by SharePoint
//   3. the Sub Documents follow their files, and the emptied booking folders and their Documents are deleted
// An account with no booking folders still gets its account folder, so its next booking finds it there.
//
// Safe to run again: an account already moved finds its folder and nothing left to move. An account that fails is
// reported and the rest go on; whatever it had already moved is in the account folder and is still found by item id,
// and a second run finishes it.
//
// Run it as an administrator:  SharePointAccountDocumentsMove.run();
public without sharing class SharePointAccountDocumentsMove implements Database.Batchable<SObject>, Database.AllowsCallouts, Database.Stateful {

    // One account per chunk: its callouts all come before its saves, which Apex requires within a transaction
    private static final Integer BATCH_SIZE = 1;

    public class MoveException extends Exception {}

    public Integer accounts = 0;
    public Integer filesMoved = 0;
    public Integer foldersRemoved = 0;
    public List<String> failures = new List<String>();

    public static Id run() {
        return Database.executeBatch(new SharePointAccountDocumentsMove(), BATCH_SIZE);
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        return Database.getQueryLocator([
            SELECT Id, Name, RecordTypeId, Document_Id__c
            FROM Account
            WHERE Document_Id__c != null AND RecordTypeId != null
            WITH SYSTEM_MODE
            ORDER BY Name
        ]);
    }

    public void execute(Database.BatchableContext bc, List<Account> scope) {
        for (Account customer : scope) {
            try {
                Result result = moveFor(customer);
                if (result != null) {
                    accounts++;
                    filesMoved += result.filesMoved;
                    foldersRemoved += result.foldersRemoved;
                }
            } catch (Exception e) {
                failures.add(customer.Name + ' (' + customer.Id + '): ' + e.getMessage());
            }
        }
    }

    public void finish(Database.BatchableContext bc) {
        System.debug(LoggingLevel.INFO, '>>> [AccountDocuments] accounts ' + accounts + ', files moved ' + filesMoved
            + ', booking folders removed ' + foldersRemoved + ', failed ' + failures.size());
        for (String failure : failures) {
            System.debug(LoggingLevel.ERROR, '>>> [AccountDocuments] ' + failure);
        }
    }

    public class Result {
        public Integer filesMoved = 0;
        public Integer foldersRemoved = 0;
    }

    // Null when the account's record type keeps no folders on the account
    @TestVisible
    private static Result moveFor(Account customer) {
        Schema.RecordTypeInfo type = Account.SObjectType.getDescribe().getRecordTypeInfosById().get(customer.RecordTypeId);
        List<Document_Category__c> categories = type == null
            ? new List<Document_Category__c>()
            : DocumentCreationHandler.categoriesForRecordType(type.getName());
        if (categories.isEmpty() || String.isBlank(customer.Document_Id__c)) {
            return null;
        }
        Set<String> names = new Set<String>();
        for (Document_Category__c category : categories) {
            names.add(category.Name);
        }

        Map<String, Document__c> accountDocByKey = new Map<String, Document__c>();
        for (Document__c doc : DocumentCreationHandler.accountFolders(new Set<Id>{ customer.Id })) {
            if (!accountDocByKey.containsKey(doc.Name.toLowerCase())) {
                accountDocByKey.put(doc.Name.toLowerCase(), doc);
            }
        }
        List<Document__c> bookingDocs = [
            SELECT Id, Name, Document_Id__c,
                   (SELECT Id, Name, Item_Id__c FROM Sub_Documents__r)
            FROM Document__c
            WHERE Opportunity__r.AccountId = :customer.Id AND Name IN :names
              AND Case__c = null AND Parent_Document__c = null
            WITH SYSTEM_MODE
        ];

        // ---- SharePoint first: Apex allows no callout after a save in the same transaction ----
        Result result = new Result();
        List<Document__c> accountDocsToSave = new List<Document__c>();
        Map<String, Document__c> targetByKey = new Map<String, Document__c>();
        Map<String, String> newNameByItemId = new Map<String, String>();
        for (Document_Category__c category : categories) {
            String key = category.Name.toLowerCase();
            if (targetByKey.containsKey(key)) {
                continue;
            }
            Document__c target = accountDocByKey.get(key);
            if (target == null || String.isBlank(target.Document_Id__c)) {
                String folderId = childFolder(customer.Document_Id__c, category.Name);
                if (folderId == null) {
                    folderId = createFolder(customer.Document_Id__c, category.Name);
                }
                if (target == null) {
                    target = new Document__c(Name = category.Name, Account__c = customer.Id);
                }
                target.Document_Id__c = folderId;
                accountDocsToSave.add(target);
            }
            targetByKey.put(key, target);

            for (Document__c booking : bookingDocs) {
                if (booking.Name.toLowerCase() != key || String.isBlank(booking.Document_Id__c)
                        || booking.Document_Id__c == target.Document_Id__c) {
                    continue;
                }
                for (Map<String, Object> item : children(booking.Document_Id__c)) {
                    String itemId = (String) item.get('id');
                    newNameByItemId.put(itemId, moveItem(itemId, target.Document_Id__c));
                    result.filesMoved++;
                }
                // Empty now: everything in it, tracked in Salesforce or not, was moved above
                deleteItem(booking.Document_Id__c);
                result.foldersRemoved++;
            }
        }

        // ---- then the records ----
        if (!accountDocsToSave.isEmpty()) {
            Database.upsert(accountDocsToSave, AccessLevel.SYSTEM_MODE);
        }
        List<Sub_Document__c> filesToSave = new List<Sub_Document__c>();
        for (Document__c booking : bookingDocs) {
            Document__c target = targetByKey.get(booking.Name.toLowerCase());
            for (Sub_Document__c file : booking.Sub_Documents__r) {
                file.Document__c = target.Id;
                String movedName = file.Item_Id__c == null ? null : newNameByItemId.get(file.Item_Id__c);
                if (String.isNotBlank(movedName)) {
                    file.Name = movedName.left(80);
                }
                filesToSave.add(file);
            }
        }
        if (!filesToSave.isEmpty()) {
            Database.update(filesToSave, AccessLevel.SYSTEM_MODE);
        }
        if (!bookingDocs.isEmpty()) {
            Database.delete(bookingDocs, AccessLevel.SYSTEM_MODE);
        }
        return result;
    }

    // ---------- Graph ----------

    // The folder of this name directly inside the parent, or null when there is none
    private static String childFolder(String parentId, String name) {
        HttpResponse res = send('GET', SharePointService.itemsUrl() + parentId + ':/' + encode(SharePointDocumentManagerController.folderName(name))
            + '?$select=id,folder', null);
        if (res.getStatusCode() == 404) {
            return null;
        }
        Map<String, Object> item = check(res, 'look up the folder "' + name + '"');
        return item.get('folder') == null ? null : (String) item.get('id');
    }

    private static String createFolder(String parentId, String name) {
        return (String) check(send('POST', SharePointService.itemsUrl() + parentId + '/children', new Map<String, Object>{
            'name' => SharePointDocumentManagerController.folderName(name),
            'folder' => new Map<String, Object>(),
            '@microsoft.graph.conflictBehavior' => 'fail'
        }), 'create the folder "' + name + '"').get('id');
    }

    // Every item in a folder, page by page
    private static List<Map<String, Object>> children(String folderId) {
        List<Map<String, Object>> items = new List<Map<String, Object>>();
        String address = SharePointService.itemsUrl() + folderId + '/children?$select=id,name&$top=200';
        while (String.isNotBlank(address)) {
            Map<String, Object> page = check(send('GET', address, null), 'read a booking folder');
            for (Object entry : (List<Object>) page.get('value')) {
                items.add((Map<String, Object>) entry);
            }
            address = SharePointService.followLink((String) page.get('@odata.nextLink'));
        }
        return items;
    }

    // Moves an item into the folder and returns the name it has there
    private static String moveItem(String itemId, String folderId) {
        return (String) check(send('PATCH', SharePointService.itemsUrl() + encode(itemId), new Map<String, Object>{
            'parentReference' => new Map<String, Object>{ 'id' => folderId },
            '@microsoft.graph.conflictBehavior' => 'rename'
        }), 'move a file').get('name');
    }

    // To the site's recycle bin; one already gone is fine
    private static void deleteItem(String itemId) {
        HttpResponse res = send('DELETE', SharePointService.itemsUrl() + encode(itemId), null);
        if (res.getStatusCode() != 204 && res.getStatusCode() != 404) {
            check(res, 'remove an emptied booking folder');
        }
    }

    private static HttpResponse send(String method, String endpoint, Map<String, Object> body) {
        HttpRequest req = SharePointService.request(method, endpoint);
        if (body != null) {
            req.setBody(JSON.serialize(body));
        }
        return new Http().send(req);
    }

    // A plain exception, not an AuraHandledException: this runs in a batch, where Apex refuses to throw that one
    private static Map<String, Object> check(HttpResponse res, String what) {
        if (res.getStatusCode() < 200 || res.getStatusCode() >= 300) {
            throw new MoveException('Could not ' + what + ' in SharePoint (HTTP ' + res.getStatusCode() + ')');
        }
        String body = res.getBody();
        return String.isBlank(body) ? new Map<String, Object>() : (Map<String, Object>) JSON.deserializeUntyped(body);
    }

    private static String encode(String value) {
        return EncodingUtil.urlEncode(value, 'UTF-8').replace('+', '%20');
    }
}