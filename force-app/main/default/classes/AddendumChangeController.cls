/**
 * The three Next Action screens of the Addendum lane that covers every change except adding a
 * co-purchaser (BRD OAD 02, 04, 06).
 *
 * One class, because it is one flow. What the first screen asks for follows the SUB TYPE - a car
 * park wants a count, a price change wants the two amounts, removing a co-purchaser wants to know
 * which joint owner - and every rule it applies is the same rule Case_OtherAddendum applies on the
 * save, so a closure from here and one typed into the Status picklist are held to one standard.
 */
public without sharing class AddendumChangeController {

    public class Folder {
        @AuraEnabled public Id documentId;
        @AuraEnabled public String name;
        @AuraEnabled public Boolean mandatory = false;
        @AuraEnabled public Integer fileCount = 0;
        @AuraEnabled public Boolean hasFile { get { return fileCount > 0; } }
    }

    public class Option {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        public Option(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    public class ChangeView {
        @AuraEnabled public Id caseId;
        @AuraEnabled public String openStep;
        @AuraEnabled public Boolean isOtherAddendumLane = false;
        @AuraEnabled public String caseNumber;
        @AuraEnabled public String subType;
        @AuraEnabled public String customer;
        @AuraEnabled public String unitName;
        @AuraEnabled public String projectName;
        @AuraEnabled public String bookingName;
        @AuraEnabled public Boolean hasBooking = false;

        // what this sub type asks for
        @AuraEnabled public Boolean changesThePrice = false;
        @AuraEnabled public Boolean isAboutCarParks = false;
        @AuraEnabled public Boolean removesAParty = false;

        @AuraEnabled public String changeSummary;
        @AuraEnabled public Decimal amountBefore;
        @AuraEnabled public Decimal amountAfter;
        @AuraEnabled public Decimal carParkCount;
        @AuraEnabled public Id applicantToRemove;
        @AuraEnabled public Id approvedBy;
        @AuraEnabled public String approvedByName;
        @AuraEnabled public Date approvedOn;

        @AuraEnabled public Date signingDate;
        @AuraEnabled public Date uploadDate;
        @AuraEnabled public String complianceOutcome;
        @AuraEnabled public List<Option> jointOwners = new List<Option>();
        @AuraEnabled public List<Folder> folders = new List<Folder>();
    }

    private static final List<String> SEQUENCE = new List<String>{
        Case_OtherAddendum.TASK_VERIFY_DOCS,
        Case_OtherAddendum.TASK_CONFIRM,
        Case_OtherAddendum.TASK_SIGNING
    };

    // ====================================================================================
    // LOADING
    // ====================================================================================
    @AuraEnabled
    public static ChangeView load(String recordId) {
        Id caseId = resolveCaseId(recordId);
        if (caseId == null) {
            throw problem('This screen could not work out which ticket it belongs to.');
        }
        List<Case> cases = [
            SELECT Id, CaseNumber, Type, Sub_Type__c, Opportunity__c, Opportunity__r.Name,
                   Unit__r.Unit_Name_Code__c, Project__r.Name, Name__c, Account.Name,
                   Compliance_Outcome__c, Signing_Date__c, Upload_Date__c,
                   Addendum_Change_Summary__c, Amount_Before_Addendum__c, Amount_After_Addendum__c,
                   Car_Park_Count__c, Applicant_To_Remove__c,
                   Revised_Amount_Approved_By__c, Revised_Amount_Approved_By__r.Name,
                   Revised_Amount_Approved_On__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        if (cases.isEmpty()) {
            throw problem('That ticket could not be read.');
        }
        Case record = cases[0];

        ChangeView view = new ChangeView();
        view.caseId      = record.Id;
        view.caseNumber  = record.CaseNumber;
        view.subType     = record.Sub_Type__c;
        view.hasBooking  = record.Opportunity__c != null;
        view.bookingName = record.Opportunity__r == null ? null : record.Opportunity__r.Name;
        view.unitName    = record.Unit__r == null ? null : record.Unit__r.Unit_Name_Code__c;
        view.projectName = record.Project__r == null ? null : record.Project__r.Name;
        view.customer    = Case_OtherAddendum.customerName(record);

        view.isOtherAddendumLane = Case_OtherAddendum.isOtherAddendum(record);
        view.changesThePrice = Case_OtherAddendum.changesThePrice(record);
        String subType = record.Sub_Type__c == null ? '' : record.Sub_Type__c.toLowerCase().trim();
        view.isAboutCarParks = subType == 'adding car park' || subType == 'removing car park';
        view.removesAParty   = subType == 'removing co-purchaser';

        view.changeSummary  = record.Addendum_Change_Summary__c;
        view.amountBefore   = record.Amount_Before_Addendum__c;
        view.amountAfter    = record.Amount_After_Addendum__c;
        view.carParkCount   = record.Car_Park_Count__c;
        view.applicantToRemove = record.Applicant_To_Remove__c;
        view.approvedBy     = record.Revised_Amount_Approved_By__c;
        view.approvedByName = record.Revised_Amount_Approved_By__r == null
            ? null : record.Revised_Amount_Approved_By__r.Name;
        view.approvedOn     = record.Revised_Amount_Approved_On__c;
        view.signingDate    = record.Signing_Date__c;
        view.uploadDate     = record.Upload_Date__c;
        view.complianceOutcome = record.Compliance_Outcome__c;

        if (view.removesAParty && record.Opportunity__c != null) {
            view.jointOwners = jointOwnersOf(record.Opportunity__c);
        }
        view.folders = foldersOf(record);
        if (view.isOtherAddendumLane) {
            fillOpenStep(view, record.Id);
        }
        return view;
    }

    /**
     * The joint owners who may be removed: everybody on the booking EXCEPT the primary owner.
     * Removing the primary owner is not an addendum - it is a Deed of Assignment - so they are
     * never offered.
     */
    private static List<Option> jointOwnersOf(Id bookingId) {
        List<Option> owners = new List<Option>();
        for (Applicant__c party : [
            SELECT Id, Account__r.Name, Contact__r.Name, IsPrimary__c FROM Applicant__c
            WHERE Opportunity__c = :bookingId AND IsPrimary__c = false
            WITH SYSTEM_MODE ORDER BY CreatedDate
        ]) {
            String name = party.Account__r == null ? null : party.Account__r.Name;
            if (String.isBlank(name) && party.Contact__r != null) {
                name = party.Contact__r.Name;
            }
            owners.add(new Option(String.isBlank(name) ? 'Joint owner' : name,
                                  String.valueOf(party.Id)));
        }
        return owners;
    }

    @AuraEnabled
    public static List<Folder> refreshFolders(String recordId) {
        Id caseId = resolveCaseId(recordId);
        List<Case> cases = [
            SELECT Id, Type, Sub_Type__c, New_Buyer_Type__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        return cases.isEmpty() ? new List<Folder>() : foldersOf(cases[0]);
    }

    private static List<Folder> foldersOf(Case record) {
        Map<String, Boolean> mandatoryByName = new Map<String, Boolean>();
        Map<Id, List<Document_Category__c>> checklists =
            DocumentCreationHandler.checklistsFor(new List<SObject>{ record });
        for (Document_Category__c category : checklists.get(record.Id)) {
            mandatoryByName.put(category.Name, category.Mandatory__c == true);
        }

        List<Folder> folders = new List<Folder>();
        Map<Id, Folder> byId = new Map<Id, Folder>();
        for (Document__c doc : [
            SELECT Id, Name FROM Document__c
            WHERE Case__c = :record.Id WITH SYSTEM_MODE ORDER BY CreatedDate, Name
        ]) {
            Folder folder = new Folder();
            folder.documentId = doc.Id;
            folder.name = doc.Name;
            folder.mandatory = mandatoryByName.get(doc.Name) == true;
            folders.add(folder);
            byId.put(doc.Id, folder);
        }
        if (byId.isEmpty()) {
            return folders;
        }
        for (AggregateResult row : [
            SELECT Document__c held, COUNT(Id) howMany FROM Sub_Document__c
            WHERE Document__c IN :byId.keySet() WITH SYSTEM_MODE GROUP BY Document__c
        ]) {
            byId.get((Id) row.get('held')).fileCount = (Integer) row.get('howMany');
        }
        return folders;
    }

    private static void fillOpenStep(ChangeView view, Id caseId) {
        Map<String, Task> openBySubject = new Map<String, Task>();
        for (Task open : [
            SELECT Id, Subject, Owner.Name FROM Task
            WHERE WhatId = :caseId AND Subject IN :SEQUENCE
              AND Status != 'Closed' AND Status != 'Completed'
            WITH SYSTEM_MODE ORDER BY CreatedDate
        ]) {
            if (!openBySubject.containsKey(open.Subject)) {
                openBySubject.put(open.Subject, open);
            }
        }
        for (String step : SEQUENCE) {
            if (openBySubject.containsKey(step)) {
                view.openStep = step;
                return;
            }
        }
    }

    // ====================================================================================
    // STEP 1 - VERIFY & UPLOAD ADDENDUM DOCUMENTS (OAD 02)
    // ====================================================================================
    @AuraEnabled
    public static Id saveDetails(String recordId, Map<String, Object> details) {
        Id caseId = resolveCaseId(recordId);
        Database.update(caseFrom(caseId, details), AccessLevel.SYSTEM_MODE);
        return caseId;
    }

    @AuraEnabled
    public static Id saveAndCloseVerifyTask(String recordId, Map<String, Object> details) {
        Id caseId = resolveCaseId(recordId);
        Savepoint before = Database.setSavepoint();
        try {
            Database.update(caseFrom(caseId, details), AccessLevel.SYSTEM_MODE);
            closeOpenTask(caseId, Case_OtherAddendum.TASK_VERIFY_DOCS, null);
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    private static Case caseFrom(Id caseId, Map<String, Object> details) {
        Case record = new Case(Id = caseId);
        if (details.containsKey('changeSummary')) {
            Object given = details.get('changeSummary');
            record.Addendum_Change_Summary__c = given == null ? null : String.valueOf(given);
        }
        if (details.containsKey('amountBefore')) {
            record.Amount_Before_Addendum__c = asDecimal(details.get('amountBefore'));
        }
        if (details.containsKey('amountAfter')) {
            record.Amount_After_Addendum__c = asDecimal(details.get('amountAfter'));
        }
        if (details.containsKey('carParkCount')) {
            record.Car_Park_Count__c = asDecimal(details.get('carParkCount'));
        }
        if (details.containsKey('applicantToRemove')) {
            Object given = details.get('applicantToRemove');
            record.Applicant_To_Remove__c = given == null || String.isBlank(String.valueOf(given))
                ? null : (Id) String.valueOf(given);
        }
        if (details.containsKey('approvedBy')) {
            Object given = details.get('approvedBy');
            record.Revised_Amount_Approved_By__c =
                given == null || String.isBlank(String.valueOf(given))
                    ? null : (Id) String.valueOf(given);
        }
        if (details.containsKey('approvedOn')) {
            record.Revised_Amount_Approved_On__c = asDate(details.get('approvedOn'));
        }
        return record;
    }

    // ====================================================================================
    // STEP 2 - CONFIRM ADDENDUM DRAFT (OAD 04)
    // ====================================================================================
    @AuraEnabled
    public static Id confirmAddendum(String recordId, Map<String, Object> approval, String remarks, String dgpId) {
        Id caseId = resolveCaseId(recordId);
        // OAD 04 with the team's CLM addendum: the generated PDF is filed in Confirmed Addendum first -
        // callouts before anything is written - and the lane emails that same PDF as the task closes.
        CaseClmDocuments.Filing filing;
        if (String.isNotBlank(dgpId)) {
            try {
                filing = CaseClmDocuments.prepare(caseId, dgpId, CaseClmDocuments.FOLDER_ADDENDUM);
            } catch (Exception e) {
                throw problem(plainly(e));
            }
        }
        Savepoint before = Database.setSavepoint();
        try {
            // OAD 04.3: Legal may record the approval of the revised amount here, where they are
            // the ones being stopped by its absence.
            if (approval != null && !approval.isEmpty()) {
                Database.update(caseFrom(caseId, approval), AccessLevel.SYSTEM_MODE);
            }
            if (filing != null) {
                CaseClmDocuments.commitFiling(filing);
            }
            closeOpenTask(caseId, Case_OtherAddendum.TASK_CONFIRM, remarks);
            if (filing != null) {
                CaseClmDocuments.failIfRefused(caseId);
                CaseClmDocuments.discardGenerated(caseId, dgpId);
            }
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    // ====================================================================================
    // STEP 3 - SIGNING (OAD 06)
    // ====================================================================================
    @AuraEnabled
    public static Id recordSigning(String recordId, String signingDate, String uploadDate) {
        Id caseId = resolveCaseId(recordId);
        Savepoint before = Database.setSavepoint();
        try {
            Database.update(new Case(
                Id = caseId,
                Signing_Date__c = asDate(signingDate),
                Upload_Date__c  = asDate(uploadDate)
            ), AccessLevel.SYSTEM_MODE);
            closeOpenTask(caseId, Case_OtherAddendum.TASK_SIGNING, null);
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    // ====================================================================================
    // SHARED
    // ====================================================================================
    private static void closeOpenTask(Id caseId, String subject, String remarks) {
        List<Task> open = [
            SELECT Id, Status, Description FROM Task
            WHERE WhatId = :caseId AND Subject = :subject
              AND Status != 'Closed' AND Status != 'Completed'
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC
        ];
        if (open.isEmpty()) {
            throw problem('There is no open "' + subject + '" task on this ticket. It may already '
                + 'have been closed by somebody else - refresh the ticket to see where it has got to.');
        }
        String note = String.isBlank(remarks) ? null
            : '\n\n--- Closed ' + Date.today().format() + ' by ' + UserInfo.getName() + ' ---\n'
              + remarks.trim();
        for (Task t : open) {
            t.Status = 'Completed';
            if (note != null) {
                t.Description = (String.isBlank(t.Description) ? '' : t.Description) + note;
            }
        }
        Database.update(open, AccessLevel.SYSTEM_MODE);
    }

    public static Id resolveCaseId(String recordId) {
        if (String.isBlank(recordId)) {
            return null;
        }
        Id given = (Id) recordId;
        if (given.getSObjectType() == Task.SObjectType) {
            List<Task> tasks = [SELECT WhatId FROM Task WHERE Id = :given WITH SYSTEM_MODE LIMIT 1];
            return tasks.isEmpty() ? null : tasks[0].WhatId;
        }
        return given;
    }

    private static Decimal asDecimal(Object given) {
        if (given == null || String.isBlank(String.valueOf(given))) {
            return null;
        }
        try {
            return Decimal.valueOf(String.valueOf(given));
        } catch (Exception notANumber) {
            throw problem('"' + given + '" is not a number this screen can read.');
        }
    }

    private static Date asDate(Object given) {
        if (given == null || String.isBlank(String.valueOf(given))) {
            return null;
        }
        try {
            return Date.valueOf(String.valueOf(given).trim().left(10));
        } catch (Exception notADate) {
            throw problem('"' + given + '" is not a date this screen can read.');
        }
    }

    private static String plainly(Exception thrown) {
        String message = thrown.getMessage();
        if (String.isBlank(message)) {
            return 'That step could not be completed.';
        }
        if (message.contains('FIELD_CUSTOM_VALIDATION_EXCEPTION,')) {
            message = message.substringAfter('FIELD_CUSTOM_VALIDATION_EXCEPTION,');
        } else if (message.contains('first error:')) {
            message = message.substringAfter('first error:');
        }
        message = message.trim();
        if (message.endsWith(': []')) {
            message = message.removeEnd(': []').trim();
        }
        return message;
    }

    private static AuraHandledException problem(String message) {
        AuraHandledException toThrow = new AuraHandledException(message);
        toThrow.setMessage(message);
        return toThrow;
    }
}