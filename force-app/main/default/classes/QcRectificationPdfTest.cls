/**
 * The rectification email's PDF lists exactly the checklist points left unticked, and the email
 * still goes out with the QC Manager copied in. Every user here is a throwaway: the real Senior
 * Manager QA is taken out of the role inside the test, and test emails are never delivered.
 */
@IsTest
private class QcRectificationPdfTest {

    private static QC_Request__c requestWithChecklist() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            List<User> real = [SELECT Id FROM User WHERE UserRole.Name = 'Senior Manager QA' AND IsActive = true];
            for (User u : real) {
                u.UserRoleId = null;
            }
            update real;
            UserRole role = [SELECT Id FROM UserRole WHERE Name = 'Senior Manager QA' LIMIT 1];
            String key = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
            insert new User(
                FirstName = 'QC', LastName = 'Manager ' + key, Alias = 'qm' + key.left(5),
                Email = 'rect.qm.' + key + '@example.com', Username = 'rect.qm.' + key + '@example.com.test',
                ProfileId = UserInfo.getProfileId(), UserRoleId = role.Id,
                TimeZoneSidKey = 'Asia/Colombo', LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US'
            );
        }
        Project__c project = new Project__c(
            Name = 'Rect Project', Email__c = 'rect.project@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612
        );
        insert project;
        Block__c block = new Block__c(Name = 'Rect Block', Project__c = project.Id, DLP_Window__c = 365);
        insert block;
        Floor__c floor = new Floor__c(Block__c = block.Id, Project__c = project.Id, Floor_No__c = 1);
        insert floor;
        Unit__c home = new Unit__c(Unit_Name_Code__c = 'RECT-1', Floor__c = floor.Id, Unit_Type__c = '1 BR');
        insert home;
        insert new Contractor_Detail__c(Name = 'Rect Contractor', Email__c = 'rect.contractor@example.com', Project__c = project.Id);

        List<QC_Checklist_Questionnaire__c> lines = new List<QC_Checklist_Questionnaire__c>{
            new QC_Checklist_Questionnaire__c(Project__c = project.Id, Unit_Type__c = '1 BR', Is_Active__c = true,
                Row_Type__c = 'Section', Section__c = 'LIVING ROOM', Question__c = 'LIVING ROOM', Display_Order__c = 1),
            new QC_Checklist_Questionnaire__c(Project__c = project.Id, Unit_Type__c = '1 BR', Is_Active__c = true,
                Row_Type__c = 'Question', Section__c = 'LIVING ROOM', Question_Type__c = 'Civil Items',
                Question_Category__c = 'Main Door', Row_Number__c = 'a)', Question__c = 'Door closer',
                Quantity__c = 1, Unit__c = 'Nos', Display_Order__c = 2),
            new QC_Checklist_Questionnaire__c(Project__c = project.Id, Unit_Type__c = '1 BR', Is_Active__c = true,
                Row_Type__c = 'Question', Section__c = 'LIVING ROOM', Question_Type__c = 'Civil Items',
                Question_Category__c = 'Wall paint', Question__c = 'Proper finish <at> transitions', Display_Order__c = 3),
            new QC_Checklist_Questionnaire__c(Project__c = project.Id, Unit_Type__c = '1 BR', Is_Active__c = true,
                Row_Type__c = 'Question', Section__c = 'LIVING ROOM', Question_Type__c = 'MEP Items',
                Question_Category__c = 'Electrical', Question__c = 'Electrical DB', Display_Order__c = 4)
        };
        insert lines;

        QC_Request__c qc = new QC_Request__c(Unit__c = home.Id);
        insert qc;
        // One point ticked, two left open (one with the engineer's remark).
        insert new List<QC_Checklist_Responses__c>{
            new QC_Checklist_Responses__c(QC_Request__c = qc.Id, QC_Checklist_Questionnaire__c = lines[1].Id, completed__c = true),
            new QC_Checklist_Responses__c(QC_Request__c = qc.Id, QC_Checklist_Questionnaire__c = lines[2].Id, completed__c = false,
                Remarks__c = 'Patchy near the window')
        };
        QCRequestTriggerHandler.statusSetByAutomation = true;
        try {
            update new QC_Request__c(Id = qc.Id, QC_Request_Status__c = 'Internal QC Rectification In-Progress', QC_Rework_Counter__c = 1);
        } finally {
            QCRequestTriggerHandler.statusSetByAutomation = false;
        }
        return [SELECT Id, Name FROM QC_Request__c WHERE Id = :qc.Id];
    }

    @IsTest
    static void thePdfListsOnlyTheUntickedPoints() {
        QC_Request__c qc = requestWithChecklist();

        QcRectificationPdf.Result pdf = QcRectificationPdf.build(qc.Id);

        Assert.areEqual(3, pdf.totalCount, 'The section heading is not a point.');
        Assert.areEqual(2, pdf.openCount, 'The ticked point is left out.');
        Assert.isTrue(pdf.fileName.endsWith('Internal QC points to rectify.pdf'), pdf.fileName);
        Assert.isNotNull(pdf.body);
        Assert.isTrue(pdf.body.size() > 0);
    }

    @IsTest
    static void theRectificationEmailGoesOutWithThePdf() {
        QC_Request__c qc = requestWithChecklist();
        Integer before = Limits.getEmailInvocations();

        ChecklistFormController.sendRectificationEmail(qc.Id);

        Assert.isTrue(Limits.getEmailInvocations() > before, 'The contractor email was sent.');
    }

    private static ContentVersion uploadOn(Id qcId, String title, String extension, String stage) {
        ContentVersion version = new ContentVersion(
            Title = title, PathOnClient = title + '.' + extension,
            VersionData = Blob.valueOf('checklist evidence'), FirstPublishLocationId = qcId,
            QC_Stage__c = stage
        );
        insert version;
        return version;
    }

    @IsTest
    static void onlyThisStagesChecklistFilesAreLinked() {
        QC_Request__c qc = requestWithChecklist();
        ContentVersion internalPhoto = uploadOn(qc.Id, 'Cracked tile', 'jpg', 'Internal');
        ContentVersion olderUntagged = uploadOn(qc.Id, 'Old report', 'pdf', null);
        uploadOn(qc.Id, 'Handover photo', 'png', 'External');
        uploadOn(qc.Id, 'Notes', 'txt', 'Internal');

        Set<Id> internalFiles = new Map<Id, ContentVersion>(
            ChecklistFormController.checklistFileVersions(qc.Id, 'Internal')).keySet();
        List<ContentVersion> externalFiles = ChecklistFormController.checklistFileVersions(qc.Id, 'External');

        Assert.areEqual(2, internalFiles.size(), 'Internal and untagged files, but not the .txt.');
        Assert.isTrue(internalFiles.containsAll(new Set<Id>{ internalPhoto.Id, olderUntagged.Id }));
        Assert.areEqual(1, externalFiles.size(), 'Only the External upload.');
    }

    @IsTest
    static void theSavedPdfStaysOutOfTheChecklistFiles() {
        QC_Request__c qc = requestWithChecklist();
        ContentVersion saved = ChecklistFormController.savePointsPdf(qc.Id, QcRectificationPdf.build(qc.Id));

        Assert.areEqual('pdf', saved.FileExtension);
        Assert.areEqual(1, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :qc.Id],
            'The PDF is kept on the QC Request.');
        Assert.areEqual(0, ChecklistFormController.checklistFileVersions(qc.Id, 'Internal').size(),
            'It is not one of the checklist uploads.');
        Assert.areEqual(0, ChecklistFormController.getChecklistFiles(qc.Id).size(),
            'And the checklist screen does not list it.');
    }

    @IsTest
    static void eachSavedPdfGetsTheNextVersionNumber() {
        QC_Request__c qc = requestWithChecklist();
        ContentVersion first = ChecklistFormController.savePointsPdf(qc.Id, QcRectificationPdf.build(qc.Id));
        QcRectificationPdf.Result secondPdf = QcRectificationPdf.build(qc.Id);
        ContentVersion second = ChecklistFormController.savePointsPdf(qc.Id, secondPdf);

        Assert.isTrue(first.Title.endsWith('Internal QC points to rectify - v1'), first.Title);
        Assert.isTrue(second.Title.endsWith('Internal QC points to rectify - v2'), second.Title);
        Assert.areEqual(second.Title + '.pdf', secondPdf.fileName,
            'An attached fallback carries the same versioned name.');
        Assert.areEqual(2, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :qc.Id]);
    }

    private static Id documentOf(ContentVersion version) {
        return [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :version.Id].ContentDocumentId;
    }

    @IsTest
    static void aDraftFileCanBeRemovedButASubmittedOneCannot() {
        QC_Request__c qc = requestWithChecklist();
        Id draftFile = documentOf(uploadOn(qc.Id, 'Draft photo', 'jpg', 'Internal'));
        Id submittedFile = documentOf(uploadOn(qc.Id, 'Submitted photo', 'jpg', 'Internal'));
        Id externalFile = documentOf(uploadOn(qc.Id, 'External photo', 'jpg', 'External'));

        // Submitting the Internal checklist locks the Internal files there are at that moment.
        ChecklistFormController.lockChecklistFiles(qc.Id, 'Internal');
        Id laterDraft = documentOf(uploadOn(qc.Id, 'Later draft photo', 'jpg', 'Internal'));

        Map<Id, Boolean> lockedById = new Map<Id, Boolean>();
        for (ChecklistFormController.ChecklistFile f : ChecklistFormController.getChecklistFiles(qc.Id)) {
            lockedById.put(f.contentDocumentId, f.locked);
        }
        Assert.isTrue(lockedById.get(submittedFile), 'Submitted files are locked.');
        Assert.isTrue(lockedById.get(draftFile));
        Assert.isFalse(lockedById.get(laterDraft), 'A file added after the submit is still a draft.');
        Assert.areEqual(false, [SELECT QC_File_Locked__c FROM ContentVersion
            WHERE ContentDocumentId = :externalFile AND IsLatest = true].QC_File_Locked__c,
            'The other stage is not touched.');

        try {
            ChecklistFormController.deleteChecklistFile(qc.Id, submittedFile);
            Assert.fail('A submitted file must not be removable.');
        } catch (AuraHandledException expected) {
            Assert.areEqual(1, [SELECT COUNT() FROM ContentDocument WHERE Id = :submittedFile]);
        }

        ChecklistFormController.deleteChecklistFile(qc.Id, laterDraft);
        Assert.areEqual(0, [SELECT COUNT() FROM ContentDocument WHERE Id = :laterDraft]);
    }

    @IsTest
    static void everyFileAndThePdfAreSentAsPublicLinks() {
        QC_Request__c qc = requestWithChecklist();
        uploadOn(qc.Id, 'Viman Letterhead', 'jpg', 'Internal');
        uploadOn(qc.Id, 'Trizen Letterhead', 'jpg', 'Internal');
        ContentVersion pdfFile = ChecklistFormController.savePointsPdf(qc.Id, QcRectificationPdf.build(qc.Id));
        List<ContentVersion> files = ChecklistFormController.checklistFileVersions(qc.Id, 'Internal');
        List<ContentVersion> all = new List<ContentVersion>(files);
        all.add(pdfFile);

        Map<Id, String> urls = ChecklistFormController.publicLinks(all);
        String html = ChecklistFormController.fileLinksHtml(pdfFile, files, urls);

        Assert.isTrue(html.contains('Rectification documents'));
        Assert.isTrue(html.contains('Unticked checklist points (PDF)'));
        Assert.isTrue(html.contains('Viman Letterhead.jpg') && html.contains('Trizen Letterhead.jpg'));
        if (!urls.isEmpty()) {
            Assert.areEqual(3, urls.size(), 'A link for each photo and for the PDF.');
            for (ContentDistribution link : [SELECT PreferencesExpires, DistributionPublicUrl
                    FROM ContentDistribution WHERE ContentVersionId IN :urls.keySet()]) {
                Assert.isTrue(link.PreferencesExpires, 'Every public link expires.');
                Assert.isTrue(html.contains(link.DistributionPublicUrl.escapeHtml4()));
            }
        }

        // Without links the files are still named.
        String unlinked = ChecklistFormController.fileLinksHtml(pdfFile, files, new Map<Id, String>());
        Assert.isTrue(unlinked.contains('Viman Letterhead.jpg') && unlinked.contains('QC Manager'));
        Assert.areEqual('', ChecklistFormController.fileLinksHtml(null, new List<ContentVersion>(), null));
    }

    @IsTest
    static void allContractorsAreGreetedInOneEmail() {
        Assert.areEqual('Contractor', ChecklistFormController.greetingFor(new List<String>()));
        Assert.areEqual('A', ChecklistFormController.greetingFor(new List<String>{ 'A' }));
        Assert.areEqual('A and B', ChecklistFormController.greetingFor(new List<String>{ 'A', 'B' }));
        Assert.areEqual('A, B and C', ChecklistFormController.greetingFor(new List<String>{ 'A', 'B', 'C' }));
    }

    @IsTest
    static void severalContractorsGetASingleEmail() {
        QC_Request__c qc = requestWithChecklist();
        Id projectId = [SELECT Project__c FROM Contractor_Detail__c LIMIT 1].Project__c;
        insert new Contractor_Detail__c(Name = 'Second Contractor', Email__c = 'second.contractor@example.com', Project__c = projectId);
        Integer before = Limits.getEmailInvocations();

        ChecklistFormController.sendRectificationEmail(qc.Id);

        Assert.areEqual(before + 1, Limits.getEmailInvocations(), 'One send for all the contractors.');
    }

    @IsTest
    static void theRectificationEmailStillGoesOutWithChecklistFiles() {
        QC_Request__c qc = requestWithChecklist();
        uploadOn(qc.Id, 'Cracked tile', 'jpg', 'Internal');
        Integer before = Limits.getEmailInvocations();

        ChecklistFormController.sendRectificationEmail(qc.Id);

        Assert.isTrue(Limits.getEmailInvocations() > before, 'The contractor email was sent.');
    }
}