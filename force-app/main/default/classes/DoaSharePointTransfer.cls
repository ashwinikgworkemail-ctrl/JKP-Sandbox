/**
 * The SharePoint side of a Deed of Assignment transfer.
 *
 * The new buyer gets a folder tree of their own - account folder, an opportunity folder inside it,
 * and a folder for each of the documents the transfer cloned. Nothing is moved or shared: two
 * records pointing at one folder would mean deleting either reaches into the other booking's files.
 *
 * The outgoing booking's own folder is left exactly where it is, with its files intact, and only
 * its name is marked so the two bookings are told apart in the library at a glance. The customer's
 * ACCOUNT folder is never renamed - they may still hold other units under it.
 *
 * The opportunity folder is created here rather than through CreateSharePointFoldersQueueable
 * because that path also runs DocumentCreationHandler, which would raise a fresh set of Documents
 * on top of the ones the transfer has just cloned.
 */
public without sharing class DoaSharePointTransfer implements Queueable, Database.AllowsCallouts {

    public class TransferException extends Exception {}

    /**
     * Creates one folder and fails like any ordinary exception.
     *
     * SharePointDocumentManagerController.createFolder raises AuraHandledException, which a
     * Queueable may not throw at all - the job dies with "Can only throw this exception type from
     * VisualForce or Aura context" and the real Graph error is never seen. That is exactly how the
     * first run of this failed. Same request, same name cleaning, catchable exception.
     */
    private static String makeFolder(String parentFolderId, String name) {
        String endpoint = String.isBlank(parentFolderId)
            ? SharePointService.rootChildrenUrl()
            : SharePointService.itemsUrl() + parentFolderId + '/children';
        HttpRequest req = SharePointService.request('POST', endpoint);
        req.setBody(JSON.serialize(new Map<String, Object>{
            'name' => SharePointDocumentManagerController.folderName(name),
            'folder' => new Map<String, Object>(),
            '@microsoft.graph.conflictBehavior' => 'rename'
        }));
        HttpResponse res = new Http().send(req);
        if (res.getStatusCode() < 200 || res.getStatusCode() >= 300) {
            throw new TransferException('SharePoint refused the folder "' + name + '" (HTTP '
                + res.getStatusCode() + ') ' + res.getBody());
        }
        return (String) ((Map<String, Object>) JSON.deserializeUntyped(res.getBody())).get('id');
    }

    @TestVisible
    private static final String CANCELLED_SUFFIX = ' - Cancelled';

    private final Id newOppId;
    private final Id outgoingOppId;

    public DoaSharePointTransfer(Id newOppId, Id outgoingOppId) {
        this.newOppId = newOppId;
        this.outgoingOppId = outgoingOppId;
    }

    public void execute(QueueableContext context) {
        buildNewTree(newOppId);
        markOutgoing(outgoingOppId);
    }

    @TestVisible
    private static void buildNewTree(Id newOppId) {
        List<Opportunity> opps = [
            SELECT Id, Name, Document_Id__c, AccountId, Account.Name, Account.RecordTypeId,
                   Account.Document_Id__c
            FROM Opportunity WHERE Id = :newOppId WITH SYSTEM_MODE LIMIT 1
        ];
        if (opps.isEmpty() || opps[0].AccountId == null) {
            return;
        }
        Opportunity opp = opps[0];

        try {
            // 1. the new buyer's own account folder, under Channel Partner or Customer by record type
            String accountFolderId = opp.Account.Document_Id__c;
            if (String.isBlank(accountFolderId)) {
                accountFolderId = makeFolder(
                    SharePointAccountFolders.parentFolderFor(opp.Account.RecordTypeId), opp.Account.Name);
                Database.update(new Account(Id = opp.AccountId, Document_Id__c = accountFolderId),
                                AccessLevel.SYSTEM_MODE);
            }

            // 2. the opportunity folder inside it
            String oppFolderId = opp.Document_Id__c;
            if (String.isBlank(oppFolderId)) {
                oppFolderId = makeFolder(accountFolderId, opp.Name);
                Database.update(new Opportunity(Id = newOppId, Document_Id__c = oppFolderId),
                                AccessLevel.SYSTEM_MODE);
            }

            // 3. a folder for each document the transfer cloned, inside the opportunity folder
            List<Document__c> waiting = [
                SELECT Id, Name FROM Document__c
                WHERE Opportunity__c = :newOppId AND Document_Id__c = null WITH SYSTEM_MODE
            ];
            List<Document__c> made = new List<Document__c>();
            for (Document__c doc : waiting) {
                doc.Document_Id__c = makeFolder(oppFolderId, doc.Name);
                made.add(doc);
            }
            if (!made.isEmpty()) {
                Database.update(made, AccessLevel.SYSTEM_MODE);
            }
        } catch (Exception e) {
            // A folder that cannot be made must not lose the records that were cloned, so this is
            // reported rather than thrown: the booking is correct, only its folders are missing.
            System.debug(LoggingLevel.ERROR, 'DOA SharePoint transfer failed for ' + newOppId
                + ': ' + e.getMessage());
        }
    }

    // Only the cancelled booking's own folder is marked. The account folder above it is left alone:
    // the customer may still hold other units, and marking those Cancelled would be a lie.
    @TestVisible
    private static void markOutgoing(Id outgoingOppId) {
        if (outgoingOppId == null) {
            return;
        }
        List<Opportunity> opps = [
            SELECT Id, Name, Document_Id__c FROM Opportunity
            WHERE Id = :outgoingOppId WITH SYSTEM_MODE LIMIT 1
        ];
        if (opps.isEmpty() || String.isBlank(opps[0].Document_Id__c)) {
            return;
        }
        try {
            String current = SharePointAccountFolders.nameOf(opps[0].Document_Id__c);
            if (String.isBlank(current) || current.endsWith(CANCELLED_SUFFIX)) {
                return;                      // already marked, so a retry changes nothing
            }
            SharePointAccountFolders.rename(opps[0].Document_Id__c, current + CANCELLED_SUFFIX);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Could not mark the cancelled booking folder for '
                + outgoingOppId + ': ' + e.getMessage());
        }
    }
}