// One-off: files the account folders that were made before the "Channel Partner" and "Customer" folders existed under
// whichever of the two the account's record type calls for (SharePointAccountFolders). Every new account is filed as it
// is created, so this is only for the ones already in SharePoint.
//
// Safe to run again: an account whose folder is already in the right place is read and left alone, and an account that
// cannot be moved is reported without stopping the rest. Moving keeps the folder's item id, so no Document_Id__c,
// document link or sharing link has to be touched.
//
// Run it as an administrator:  SharePointAccountFolderBatch.run();
public without sharing class SharePointAccountFolderBatch implements Database.Batchable<sObject>, Database.AllowsCallouts, Database.Stateful {

    // Each account costs two callouts (read where it is, move it), and a chunk may also look the two folders up
    private static final Integer BATCH_SIZE = 20;

    public Integer moved = 0;
    public Integer alreadyFiled = 0;
    public Integer skipped = 0;
    public List<String> failures = new List<String>();

    public static Id run() {
        return Database.executeBatch(new SharePointAccountFolderBatch(), BATCH_SIZE);
    }

    // Every account that has a SharePoint folder; the record type decides whether it moves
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
        for (Account partner : scope) {
            try {
                String parentFolderId = SharePointAccountFolders.parentFolderFor(partner.RecordTypeId);
                if (parentFolderId == null) {
                    // Any other record type keeps its folder at the top of the library
                    skipped++;
                    continue;
                }
                if (parentFolderId == SharePointAccountFolders.parentOf(partner.Document_Id__c)) {
                    alreadyFiled++;
                    continue;
                }
                SharePointAccountFolders.move(partner.Document_Id__c, parentFolderId);
                moved++;
            } catch (Exception e) {
                failures.add(partner.Name + ': ' + e.getMessage());
            }
        }
    }

    public void finish(Database.BatchableContext bc) {
        System.debug(LoggingLevel.INFO, '>>> [AccountFolders] moved ' + moved + ', already filed ' + alreadyFiled
            + ', left at the top ' + skipped + ', failed ' + failures.size());
        for (String failure : failures) {
            System.debug(LoggingLevel.ERROR, '>>> [AccountFolders] ' + failure);
        }
    }
}