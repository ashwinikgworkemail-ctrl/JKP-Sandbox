// A new project update gets its own SharePoint folder under the project's Construction Status folder, so the
// photos and videos of that update can be uploaded into it (ProjectUpdateFolders).
trigger ProjectUpdatesTrigger on Project_Updates__c (after insert) {
    ProjectUpdateFolders.handleAfterInsert(Trigger.newMap);
}