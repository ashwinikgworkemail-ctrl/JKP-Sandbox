// One SharePoint folder per Project Update:
//   <project folder> / Construction Status / "<update name>"
// Folders are Document__c records, exactly as they are for the Document Master categories and for Project
// Configurations. CreateSharePointFoldersQueueable creates them in SharePoint inside the Parent Document's folder
// and writes the folder id back; the files uploaded into one are saved as its Sub Documents, which is what the
// Customer Portal's Construction Status page reads.
public without sharing class ProjectUpdateFolders {

    // The Document Master category every update folder is created inside
    public static final String PARENT_FOLDER = 'Construction Status';
    // Document names hold 80 characters
    private static final Integer MAX_NAME = 80;
    // A folder still missing in SharePoint this long after its Document was created counts as stalled
    private static final Integer STALLED_AFTER_SECONDS = 45;
    private static final Set<String> PENDING_JOB_STATUSES = new Set<String>{ 'Holding', 'Queued', 'Preparing', 'Processing' };

    // Lets a test make the folder step fail after the parent folders were inserted
    @TestVisible
    private static Boolean simulateFailure = false;
    // The Document ids of the last folder job queued in this transaction
    @TestVisible
    private static List<Id> lastQueued = new List<Id>();

    // Trigger entry point. A folder problem must never stop the update itself from being saved.
    public static void handleAfterInsert(Map<Id, Project_Updates__c> newUpdates) {
        Savepoint beforeFolders = Database.setSavepoint();
        try {
            createFolders(newUpdates.keySet());
        } catch (Exception e) {
            Database.rollback(beforeFolders);
            System.debug(LoggingLevel.ERROR, 'Project update folders were not created: ' + e.getMessage() + ' at line ' + e.getLineNumber());
        }
    }

    // Creates the missing folders of these updates and queues their creation in SharePoint.
    public static void createFolders(Set<Id> updateIds) {
        FolderPlan plan = planFolders(updateIds);
        enqueue(plan.documentIds, plan.parentStillPending);
    }

    // Creates a missing folder and queues again one whose SharePoint creation failed or was skipped. That only
    // happens while no folder job is pending, so SharePoint never receives the same folder twice.
    public static void ensureFolders(Set<Id> updateIds) {
        List<Id> documentIds = folderJobPending() ? new List<Id>() : stalledFolders(updateIds);
        FolderPlan plan = planFolders(updateIds);
        documentIds.addAll(plan.documentIds);
        enqueue(documentIds, plan.parentStillPending);
    }

    private class FolderPlan {
        List<Id> documentIds = new List<Id>();
        // An existing "Construction Status" Document whose SharePoint folder another job is still creating
        Boolean parentStillPending = false;
    }

    // Adds a Document__c for each update that has none yet, plus the project's "Construction Status" Document__c
    // when the project has none. The new Document ids come back with the parent folders first, so SharePoint creates
    // them before the folders that go inside them. A project whose own SharePoint folder does not exist yet is left
    // for later: ensureFolders adds its folders once it does.
    private static FolderPlan planFolders(Set<Id> updateIds) {
        FolderPlan plan = new FolderPlan();
        if (updateIds == null || updateIds.isEmpty()) {
            return plan;
        }
        Set<Id> withFolder = new Set<Id>();
        for (Document__c folder : [
            SELECT Project_Updates__c
            FROM Document__c
            WHERE Project_Updates__c IN :updateIds
            WITH SYSTEM_MODE
        ]) {
            withFolder.add(folder.Project_Updates__c);
        }

        List<Project_Updates__c> updates = new List<Project_Updates__c>();
        Set<Id> projectIds = new Set<Id>();
        for (Project_Updates__c record : [
            SELECT Id, Name, Name__c, Project__c, Project__r.Name, Project__r.Document_Id__c
            FROM Project_Updates__c
            WHERE Id IN :updateIds AND Project__c != null
            WITH SYSTEM_MODE
            ORDER BY Name
        ]) {
            if (!withFolder.contains(record.Id) && String.isNotBlank(record.Project__r.Document_Id__c)) {
                updates.add(record);
                projectIds.add(record.Project__c);
            }
        }
        if (updates.isEmpty()) {
            return plan;
        }

        // The oldest "Construction Status" that already exists in SharePoint, else the oldest one
        Map<Id, Document__c> parentByProject = new Map<Id, Document__c>();
        for (Document__c parent : [
            SELECT Id, Project__c, Document_Id__c
            FROM Document__c
            WHERE Project__c IN :projectIds AND Name = :PARENT_FOLDER
            WITH SYSTEM_MODE
            ORDER BY CreatedDate
        ]) {
            Document__c chosen = parentByProject.get(parent.Project__c);
            if (chosen == null || (String.isBlank(chosen.Document_Id__c) && String.isNotBlank(parent.Document_Id__c))) {
                parentByProject.put(parent.Project__c, parent);
            }
        }
        List<Document__c> newParents = new List<Document__c>();
        for (Id projectId : projectIds) {
            Document__c parent = parentByProject.get(projectId);
            if (parent == null) {
                parent = new Document__c(Name = PARENT_FOLDER, Project__c = projectId);
                parentByProject.put(projectId, parent);
                newParents.add(parent);
            } else if (String.isBlank(parent.Document_Id__c)) {
                plan.parentStillPending = true;
            }
        }
        Database.insert(newParents, AccessLevel.SYSTEM_MODE);
        if (simulateFailure) {
            throw new DmlException('Simulated folder failure');
        }

        // No Project__c on these, so they are listed inside Construction Status rather than beside it
        List<Document__c> folders = new List<Document__c>();
        for (Project_Updates__c record : updates) {
            folders.add(new Document__c(
                Name = folderName(record),
                Parent_Document__c = parentByProject.get(record.Project__c).Id,
                Project_Updates__c = record.Id
            ));
        }
        Database.insert(folders, AccessLevel.SYSTEM_MODE);

        for (Document__c parent : newParents) {
            plan.documentIds.add(parent.Id);
        }
        for (Document__c folder : folders) {
            plan.documentIds.add(folder.Id);
        }
        return plan;
    }

    // Folders of these updates that SharePoint never created, with a parent that failed the same way listed before
    // the folders inside it. A folder whose parent is still being created is left for that job.
    @TestVisible
    private static List<Id> stalledFolders(Set<Id> updateIds) {
        List<Id> documentIds = new List<Id>();
        Set<Id> queued = new Set<Id>();
        Datetime stalledBefore = System.now().addSeconds(-STALLED_AFTER_SECONDS);
        for (Document__c folder : [
            SELECT Id, Parent_Document__c, Parent_Document__r.Document_Id__c, Parent_Document__r.CreatedDate
            FROM Document__c
            WHERE Project_Updates__c IN :updateIds AND Document_Id__c = null AND CreatedDate < :stalledBefore
            WITH SYSTEM_MODE
            ORDER BY CreatedDate
        ]) {
            if (folder.Parent_Document__c == null) {
                continue;
            }
            Boolean parentReady = String.isNotBlank(folder.Parent_Document__r.Document_Id__c);
            Boolean parentStalled = !parentReady && folder.Parent_Document__r.CreatedDate < stalledBefore;
            if (parentStalled && queued.add(folder.Parent_Document__c)) {
                documentIds.add(folder.Parent_Document__c);
            }
            if ((parentReady || parentStalled) && queued.add(folder.Id)) {
                documentIds.add(folder.Id);
            }
        }
        return documentIds;
    }

    private static Boolean folderJobPending() {
        return [
            SELECT COUNT()
            FROM AsyncApexJob
            WHERE ApexClass.Name = 'CreateSharePointFoldersQueueable' AND Status IN :PENDING_JOB_STATUSES
            WITH SYSTEM_MODE
        ] > 0;
    }

    private static void enqueue(List<Id> documentIds, Boolean waitForParent) {
        // Enqueueing past the limit throws an uncatchable LimitException that would roll back the save
        if (documentIds.isEmpty() || Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
            return;
        }
        CreateSharePointFoldersQueueable job = new CreateSharePointFoldersQueueable(documentIds);
        if (waitForParent) {
            // Gives the job that is creating the parent folder a minute to finish first
            System.enqueueJob(job, 1);
        } else {
            System.enqueueJob(job);
        }
        lastQueued = documentIds;
    }

    // The update's own name, without the characters SharePoint does not accept. Project Updates carry both an
    // auto number (Name) and the typed Name__c; the typed one is what people recognise, the number keeps two
    // updates of the same month apart.
    public static String folderName(Project_Updates__c record) {
        String typed = String.isBlank(record.Name__c) ? '' : clean(record.Name__c);
        String reference = String.isBlank(record.Name) ? '' : clean(record.Name);
        String name = typed == '' ? reference : (reference == '' ? typed : typed + ' - ' + reference);
        // SharePoint refuses names that end in a dot or a space
        return name.left(MAX_NAME).replaceAll('[.\\s]+$', '');
    }

    private static String clean(String value) {
        return value.replaceAll('[\\\\/:*?"<>|#%]', '_').normalizeSpace();
    }
}