// The two folders at the top of the SharePoint Documents library that every account folder is filed under: a channel
// partner's folder under "Channel Partner", a customer's under "Customer". The account's record type decides, so the
// filing never has to be kept in step by hand. An account of any other record type, or of none, keeps its folder at the
// top of the library, which is where every account folder sat before this.
//
// The two folders are found by name and made the first time they are needed. No setting holds their ids on purpose: a
// name at the top of a library is enough to find one, and a stored id would go stale the moment somebody deleted and
// re-made the folder in SharePoint.
//
// Moving a folder keeps its item id, so every Document_Id__c, Document / Sub Document link and sharing link that
// already points at it goes on working (SharePointAccountFolderBatch files the folders made before this).
public without sharing class SharePointAccountFolders {

    public static final String CHANNEL_PARTNER_FOLDER = 'Channel Partner';
    public static final String CUSTOMER_FOLDER = 'Customer';

    // The account record types the two folders stand for
    private static final String RT_CHANNEL_PARTNER = 'Channel_Partner';
    private static final String RT_CUSTOMER = 'Customer';

    public class FolderException extends Exception {}

    // One lookup per folder per transaction
    @TestVisible
    private static final Map<String, String> ID_BY_NAME = new Map<String, String>();

    // =====================================================================================================
    // WHERE AN ACCOUNT'S FOLDER BELONGS
    // =====================================================================================================

    // The folder this account's own folder belongs in, or null to leave it at the top of the library
    public static String parentFolderFor(Id recordTypeId) {
        String name = folderNameFor(recordTypeId);
        return name == null ? null : folderId(name);
    }

    // Whether an account of this record type is filed under one of the two folders. Asking SharePoint nothing, it is
    // also what decides that such an account is given a folder in the first place (AccountTriggerHandler).
    public static Boolean isFiled(Id recordTypeId) {
        return folderNameFor(recordTypeId) != null;
    }

    // Which of the two folders a record type stands for, without asking SharePoint anything
    @TestVisible
    private static String folderNameFor(Id recordTypeId) {
        if (recordTypeId == null) {
            return null;
        }
        Schema.RecordTypeInfo info = Account.SObjectType.getDescribe().getRecordTypeInfosById().get(recordTypeId);
        if (info == null) {
            return null;
        }
        String developerName = info.getDeveloperName();
        if (developerName == RT_CHANNEL_PARTNER) {
            return CHANNEL_PARTNER_FOLDER;
        }
        return developerName == RT_CUSTOMER ? CUSTOMER_FOLDER : null;
    }

    // Both folders, made if they are not there yet, by name. Run once per org to put them in place before anything
    // else uses them.
    public static Map<String, String> ensureFolders() {
        return new Map<String, String>{
            CHANNEL_PARTNER_FOLDER => folderId(CHANNEL_PARTNER_FOLDER),
            CUSTOMER_FOLDER => folderId(CUSTOMER_FOLDER)
        };
    }

    // =====================================================================================================
    // THE FOLDERS THEMSELVES
    // =====================================================================================================

    private static String folderId(String name) {
        if (ID_BY_NAME.containsKey(name)) {
            return ID_BY_NAME.get(name);
        }
        String id = existingFolderId(name);
        if (id == null) {
            id = createTopFolder(name);
        }
        ID_BY_NAME.put(name, id);
        return id;
    }

    // The folder by its path at the top of the library, or null when it is not there yet
    private static String existingFolderId(String name) {
        HttpResponse res = new Http().send(SharePointService.request('GET',
            SharePointService.driveBaseUrl() + '/root:/' + encode(name) + '?$select=id'));
        if (res.getStatusCode() == 404) {
            return null;
        }
        if (!isOk(res)) {
            throw new FolderException(failed('look up', name, res));
        }
        return idOf(res);
    }

    // conflictBehavior is "fail" rather than "rename" on purpose: if two jobs ask for the folder at the same moment the
    // loser reads the winner's folder instead of leaving a "Channel Partner 1" behind.
    private static String createTopFolder(String name) {
        HttpRequest req = SharePointService.request('POST', SharePointService.rootChildrenUrl());
        req.setBody(JSON.serialize(new Map<String, Object>{
            'name' => name,
            'folder' => new Map<String, Object>(),
            '@microsoft.graph.conflictBehavior' => 'fail'
        }));
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() == 409) {
            return existingFolderId(name);
        }
        if (!isOk(res)) {
            throw new FolderException(failed('create', name, res));
        }
        return idOf(res);
    }

    // =====================================================================================================
    // MOVING A FOLDER THAT IS ALREADY THERE
    // =====================================================================================================

    // The folder an item sits in today, or null when SharePoint does not say
    // The folder's current name, so a rename can be skipped when it has already been applied.
    public static String nameOf(String itemId) {
        HttpResponse res = new Http().send(SharePointService.request('GET',
            SharePointService.itemsUrl() + encode(itemId) + '?$select=name'));
        if (!isOk(res)) {
            throw new FolderException(failed('read', itemId, res));
        }
        return (String) ((Map<String, Object>) JSON.deserializeUntyped(res.getBody())).get('name');
    }

    public static String parentOf(String itemId) {
        HttpResponse res = new Http().send(SharePointService.request('GET',
            SharePointService.itemsUrl() + encode(itemId) + '?$select=parentReference'));
        if (!isOk(res)) {
            throw new FolderException(failed('read', itemId, res));
        }
        Map<String, Object> parent =
            (Map<String, Object>) ((Map<String, Object>) JSON.deserializeUntyped(res.getBody())).get('parentReference');
        return parent == null ? null : (String) parent.get('id');
    }

    // Files an existing folder under a new parent. The item keeps its id, so nothing that points at it has to change.
    // A name already taken in the new parent is renamed rather than failing the move.
    // Renames a folder in place. Used to mark the outgoing customer's folder after a Deed of
    // Assignment, so the two bookings are told apart in SharePoint without anything being moved.
    public static void rename(String itemId, String newName) {
        HttpRequest req = SharePointService.request('PATCH', SharePointService.itemsUrl() + encode(itemId));
        req.setBody(JSON.serialize(new Map<String, Object>{
            'name' => newName,
            '@microsoft.graph.conflictBehavior' => 'rename'
        }));
        HttpResponse res = new Http().send(req);
        if (!isOk(res)) {
            throw new FolderException(failed('rename', itemId, res));
        }
    }

    public static void move(String itemId, String parentFolderId) {
        HttpRequest req = SharePointService.request('PATCH', SharePointService.itemsUrl() + encode(itemId));
        req.setBody(JSON.serialize(new Map<String, Object>{
            'parentReference' => new Map<String, Object>{ 'id' => parentFolderId },
            '@microsoft.graph.conflictBehavior' => 'rename'
        }));
        HttpResponse res = new Http().send(req);
        if (!isOk(res)) {
            throw new FolderException(failed('move', itemId, res));
        }
    }

    // =====================================================================================================
    // SHARED
    // =====================================================================================================

    private static Boolean isOk(HttpResponse res) {
        return res.getStatusCode() >= 200 && res.getStatusCode() < 300;
    }

    private static String idOf(HttpResponse res) {
        return (String) ((Map<String, Object>) JSON.deserializeUntyped(res.getBody())).get('id');
    }

    // A plain exception, not an AuraHandledException: these run inside a job, and Apex refuses to throw that one
    // outside a Visualforce or Aura request
    private static String failed(String what, String name, HttpResponse res) {
        return 'Could not ' + what + ' the SharePoint folder "' + name + '" (HTTP ' + res.getStatusCode() + ')';
    }

    private static String encode(String value) {
        return EncodingUtil.urlEncode(value, 'UTF-8').replace('+', '%20');
    }
}