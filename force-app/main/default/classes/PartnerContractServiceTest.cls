// The agent contracts of a channel partner (PartnerContractService with ContractTrigger, PartnerContractTaskTrigger and
// PartnerContractChangeTrigger): generating a contract with its CLM document (ReferralAgreementLetter, saveGeneratedDraft)
// and the rules (who, when, which project, the commission %), the draft and its verification by the CP Manager and the
// Head of Sales, sending it for signature, the offline signature recorded by the CP Executive (Not Signed: the CP Manager
// generates the next draft), and completion with the signed scan and the contract dates, which makes the partner Exclusive.
@isTest
private class PartnerContractServiceTest {

    // A Budget Aligned value the org accepts (the picklist differs between the sandboxes)
    private static String budgetAligned() {
        String fallback;
        for (Schema.PicklistEntry entry : Lead.Budget_Aligned__c.getDescribe().getPicklistValues()) {
            if (!entry.isActive()) {
                continue;
            }
            if (entry.getValue().containsIgnoreCase('Matching')) {
                return entry.getValue();
            }
            fallback = fallback == null ? entry.getValue() : fallback;
        }
        return fallback;
    }

    // The account owner, whose manager is the CP Manager; the Head of Sales; the CP Executive
    private class People {
        User owner;
        User cpManager;
        User headOfSales;
        User cpExecutive;
    }

    private static People people() {
        People team = new People();
        Id adminProfileId = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1].Id;
        // The profile of the org's own CP Executive (the user the settings name), so renaming that profile does not break the tests
        Partner_Portal_Setting__mdt orgSetting = Partner_Portal_Setting__mdt.getInstance('Default');
        List<User> orgExecutive = orgSetting == null || String.isBlank(orgSetting.CP_Executive_Username__c) ? new List<User>() :
            [SELECT ProfileId FROM User WHERE Username = :orgSetting.CP_Executive_Username__c LIMIT 1];
        Id cpExecutiveProfileId = orgExecutive.isEmpty() ? adminProfileId : orgExecutive[0].ProfileId;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            team.cpManager = newUser(adminProfileId, 'ctmgr', null);
            team.headOfSales = newUser(adminProfileId, 'cthos', null);
            team.headOfSales.UserRoleId = roleId('Chief_Commercial_Officer');
            team.cpExecutive = newUser(cpExecutiveProfileId, 'ctexe', null);
            team.cpExecutive.UserRoleId = roleId('Executive_Partnerships');
            insert new List<User>{ team.cpManager, team.headOfSales, team.cpExecutive };
            team.owner = newUser(adminProfileId, 'ctown', team.cpManager.Id);
            insert team.owner;
        }
        PartnerContractService.setting = (Partner_Portal_Setting__mdt) JSON.deserialize(JSON.serialize(new Map<String, Object>{
            'DeveloperName' => 'Default',
            'Contract_Ready_Email_Template__c' => 'Partner_Contract_Ready',
            'Contract_Term_Months__c' => 12,
            'Contract_Signed_Category__c' => 'Signed Document'
        }), Partner_Portal_Setting__mdt.class);
        return team;
    }

    // The org's role of that name, or one made for the test when the org has none
    private static Id roleId(String developerName) {
        List<UserRole> found = [SELECT Id FROM UserRole WHERE DeveloperName = :developerName LIMIT 1];
        if (!found.isEmpty()) {
            return found[0].Id;
        }
        UserRole role = new UserRole(Name = developerName, DeveloperName = developerName);
        insert role;
        return role.Id;
    }

    private static User newUser(Id profileId, String alias, Id managerId) {
        return new User(
            ProfileId = profileId,
            ManagerId = managerId,
            LastName = 'Contract Test ' + alias,
            Alias = alias,
            Email = alias + '@contract-test.example.com',
            Username = alias + '.' + UserInfo.getOrganizationId() + '@contract-test.example.com',
            TimeZoneSidKey = 'Asia/Colombo',
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
    }

    // A channel head on temporary access, with the contact who signs
    private static Account partnerOf(People team) {
        Account partner = new Account(Name = 'Contract Test Realty', RecordTypeId = partnerPortalRegistrationController.partnerRecordTypeId(),
            OwnerId = team.owner.Id, Document_Id__c = 'test-folder', Partner_Type__c = 'Temporary',
            Temporary_Access_Start_Date__c = Date.today().addDays(-20), Temporary_Access_End_Date__c = Date.today().addDays(10));
        insert partner;
        insert new Contact(AccountId = partner.Id, FirstName = 'Kamal', LastName = 'Perera', Email = 'kamal@contract-test.example.com');
        return partner;
    }

    private static Contract contractOf(Id contractId) {
        return [
            SELECT Id, AccountId, OwnerId, Status, Contract_Stage__c, Draft_Version__c, ContractTerm, CustomerSignedId, CustomerSignedDate,
                Draft_Document_Id__c, Signed_Document_Id__c, Verification_Task_Id__c, Head_Of_Sales_Task_Id__c, Signed_On__c, StartDate,
                Project__c, Commission_Current_Rate__c, Commission_Exceed_Rate__c
            FROM Contract WHERE Id = :contractId
        ];
    }

    // A project whose approved Commission Setup in force today gives channel partners 3% (4% beyond their target)
    private static Project__c projectWithCommission(String name) {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project(name);
        Commission_Config__c config = CommissionTestData.insertApproved(project.Id, Date.today().addDays(-30), Date.today().addDays(300));
        CommissionTriggerHandler.bypass = true;
        Commission_Rate__c partnerRate = [SELECT Id FROM Commission_Rate__c WHERE Config__c = :config.Id AND Designation__c = 'CP_External'];
        update new Commission_Rate__c(Id = partnerRate.Id, Current_Rate__c = 3, Exceed_Rate__c = 4, Target__c = 10,
            Target_Basis__c = 'Units', Target_Period__c = 'Configuration Period');
        CommissionTriggerHandler.bypass = false;
        return project;
    }

    // The test rule (1 conversion or 3 completed site visits), and three completed site visits of the partner's leads in
    // its access period, at the project: the partner qualifies for its first contract, for that project
    private static void qualifyByVisits(Account partner, Id projectId) {
        PartnerTemporaryAccess.setting = (Partner_Portal_Setting__mdt) JSON.deserialize(JSON.serialize(new Map<String, Object>{
            'DeveloperName' => 'Default',
            'Exclusive_Converted_Leads__c' => 1,
            'Exclusive_Site_Visits__c' => 3,
            'Completed_Visit_Status__c' => 'Completed',
            'Denial_Grace_Days__c' => 2
        }), Partner_Portal_Setting__mdt.class);
        List<Lead> leads = new List<Lead>();
        for (Integer i = 0; i < 3; i++) {
            leads.add(new Lead(LastName = 'Buyer ' + i, Company = 'Buyer ' + i, Email = 'buyer' + i + '@contract-test.example.com',
                Phone = '077456781' + i, LeadSource = 'Channel Partner', Lead_Sub_Source__c = 'Channel Partner', Channel_Partner__c = partner.Id,
                Budget_Aligned__c = budgetAligned(), Project__c = projectId, Status = 'New'));
        }
        insert leads;
        List<Visit__c> visits = new List<Visit__c>();
        for (Lead record : leads) {
            Test.setCreatedDate(record.Id, Datetime.now().addDays(-10));
            visits.add(new Visit__c(Lead__c = record.Id, Project__c = projectId, Status__c = 'Completed', Visit_Date__c = Date.today().addDays(-5)));
        }
        insert visits;
    }

    // The document CLM generated on the partner account (ReferralAgreementLetter): a file in Salesforce Files
    private static Id clmDocument() {
        ContentVersion file = new ContentVersion(Title = 'Referral_Agreement-Contract Test', PathOnClient = 'Referral_Agreement.pdf',
            VersionData = Blob.valueOf('%PDF agent contract'));
        insert file;
        return [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :file.Id].ContentDocumentId;
    }

    // Create Contract on the partner account (ReferralAgreementLetter): the generated document saved as the contract
    private static Contract generated(Account partner, Id projectId) {
        Contract saved = PartnerContractService.saveGeneratedDraft(partner.Id, projectId, clmDocument());
        return contractOf(saved.Id);
    }

    // Why generating the contract was refused, or null when it was saved
    private static String generationError(Account partner, Id projectId, User generatedBy) {
        Id document = clmDocument();
        try {
            System.runAs(generatedBy) {
                PartnerContractService.saveGeneratedDraft(partner.Id, projectId, document);
            }
            return null;
        } catch (PartnerContractService.ContractException e) {
            return e.getMessage();
        } catch (DmlException e) {
            return e.getDmlMessage(0);
        }
    }

    // A partner that qualified (three site visits at the project), with its first contract generated
    private static Contract firstContract(Account partner) {
        Project__c project = projectWithCommission('Contract Test Heights');
        qualifyByVisits(partner, project.Id);
        return generated(partner, null);
    }

    // The draft PDF of the contract as the SharePoint job saves it (ContractDocumentService): a Sub Document in the
    // contract's Contract Generated Document folder, named by Draft_Document_Id__c
    private static Id withDraftPdf(Id contractId) {
        Document__c folder = new Document__c(Name = 'Contract Generated Document', Contract__c = contractId, Document_Id__c = 'DRAFT-FOLDER');
        insert folder;
        Sub_Document__c pdf = new Sub_Document__c(Name = 'Agent Contract - Draft.pdf', Document__c = folder.Id);
        insert pdf;
        update new Contract(Id = contractId, Draft_Document_Id__c = pdf.Id);
        return pdf.Id;
    }

    // The contract drafted for the partner, its PDF saved, and verified by the CP Manager and the Head of Sales: Sent for
    // Signature
    private static Contract sentContract(People team, Account partner) {
        Contract draft = firstContract(partner);
        withDraftPdf(draft.Id);
        System.runAs(team.cpManager) {
            update new Task(Id = draft.Verification_Task_Id__c, Status = 'Completed');
        }
        System.runAs(team.headOfSales) {
            update new Task(Id = draft.Head_Of_Sales_Task_Id__c, Status = 'Completed');
        }
        return contractOf(draft.Id);
    }

    // The error that refuses the change, or null when it is saved
    private static String errorOf(Contract change, User changedBy) {
        try {
            System.runAs(changedBy) {
                update change;
            }
            return null;
        } catch (DmlException e) {
            return e.getDmlMessage(0);
        }
    }

    // A first contract: the Contract (Draft, owned by the CP Executive, signed by the partner's contact, for the project of
    // the partner's first completed site visit, with that project's commission %), its PDF, and the verification tasks of
    // the CP Manager and the Head of Sales; a temporary partner gets no second contract. The contract is Sent for
    // Signature only once both have closed their task.
    @isTest
    static void draftsVerifiesAndSendsTheContractForSignature() {
        People team = people();
        Account partner = partnerOf(team);
        Id contactId = [SELECT Id FROM Contact WHERE AccountId = :partner.Id].Id;

        Project__c project = projectWithCommission('Contract Test Heights');
        qualifyByVisits(partner, project.Id);

        Test.startTest();
        Contract draft = generated(partner, null);
        String again = generationError(partner, project.Id, new User(Id = UserInfo.getUserId()));
        Id pdfId = withDraftPdf(draft.Id);
        Task managerTask = [SELECT OwnerId, Status, Subject, Description FROM Task WHERE Id = :draft.Verification_Task_Id__c];
        Task headOfSalesTask = [SELECT OwnerId, Status FROM Task WHERE Id = :draft.Head_Of_Sales_Task_Id__c];
        System.runAs(team.cpManager) {
            update new Task(Id = draft.Verification_Task_Id__c, Status = 'Completed');
        }
        Contract afterManager = contractOf(draft.Id);
        String headOfSalesStatus = [SELECT Status FROM Task WHERE Id = :draft.Head_Of_Sales_Task_Id__c].Status;
        System.runAs(team.headOfSales) {
            update new Task(Id = draft.Head_Of_Sales_Task_Id__c, Status = 'Completed');
        }
        Test.stopTest();

        System.assertEquals('Draft', afterManager.Contract_Stage__c, 'Waits for the Head of Sales');
        System.assertNotEquals('Completed', headOfSalesStatus, 'Nothing is closed for the Head of Sales');
        System.assertEquals(String.format(PartnerContractService.PARTNER_CONTRACT_ADDITIONAL_NEEDS_EXCLUSIVE,
            new List<Object>{ 'Contract Test Realty' }), again, 'A second contract only once the partner is Exclusive');
        System.assertEquals(project.Id, draft.Project__c, 'The project of the first completed site visit');
        System.assertEquals(3, draft.Commission_Current_Rate__c, 'The project\'s channel partner rate');
        System.assertEquals(4, draft.Commission_Exceed_Rate__c);
        System.assertEquals('Draft', draft.Contract_Stage__c);
        System.assertEquals('Draft', draft.Status);
        System.assertEquals(1, draft.Draft_Version__c);
        System.assertEquals(12, draft.ContractTerm);
        System.assertEquals(team.cpExecutive.Id, draft.OwnerId, 'The CP Executive of the settings');
        System.assertEquals(contactId, draft.CustomerSignedId, 'The partner who signs');
        System.assert(draft.Draft_Document_Id__c != null && draft.Draft_Document_Id__c.startsWith('069'),
            'The CLM document, until ContractDocumentService moves it to SharePoint: ' + draft.Draft_Document_Id__c);
        System.assertEquals(pdfId, contractOf(draft.Id).Draft_Document_Id__c);
        System.assertEquals(0, [SELECT COUNT() FROM ContentDocumentLink WHERE LinkedEntityId = :draft.Id], 'Not kept in Salesforce Files');
        System.assertEquals(team.cpManager.Id, managerTask.OwnerId, 'The account owner\'s manager');
        System.assert(managerTask.Subject.contains('Contract Test Realty'), managerTask.Subject);
        System.assertEquals(team.headOfSales.Id, headOfSalesTask.OwnerId);

        Contract sent = contractOf(draft.Id);
        System.assertEquals('Sent for Signature', sent.Contract_Stage__c);
        System.assertEquals('In Approval Process', sent.Status);
        System.assertEquals('Temporary', [SELECT Partner_Type__c FROM Account WHERE Id = :partner.Id].Partner_Type__c, 'Not Exclusive before signing');
    }

    // The order does not matter: the Head of Sales first, then the CP Manager
    @isTest
    static void sendsForSignatureWhicheverVerifierClosesLast() {
        People team = people();
        Account partner = partnerOf(team);
        Contract draft = firstContract(partner);
        withDraftPdf(draft.Id);

        Test.startTest();
        System.runAs(team.headOfSales) {
            update new Task(Id = draft.Head_Of_Sales_Task_Id__c, Status = 'Completed');
        }
        String afterHeadOfSales = contractOf(draft.Id).Contract_Stage__c;
        System.runAs(team.cpManager) {
            update new Task(Id = draft.Verification_Task_Id__c, Status = 'Completed');
        }
        Test.stopTest();

        System.assertEquals('Draft', afterHeadOfSales, 'Waits for the CP Manager');
        System.assertEquals('Sent for Signature', contractOf(draft.Id).Contract_Stage__c);
    }

    // Verified before its draft PDF is in SharePoint: the contract waits in Draft (the partner is not told), and goes for
    // signature as soon as the PDF is saved
    @isTest
    static void aVerifiedDraftWaitsForItsPdf() {
        People team = people();
        Account partner = partnerOf(team);
        Contract draft = firstContract(partner);

        Test.startTest();
        System.runAs(team.cpManager) {
            update new Task(Id = draft.Verification_Task_Id__c, Status = 'Completed');
        }
        System.runAs(team.headOfSales) {
            update new Task(Id = draft.Head_Of_Sales_Task_Id__c, Status = 'Completed');
        }
        String withoutPdf = contractOf(draft.Id).Contract_Stage__c;
        withDraftPdf(draft.Id);
        PartnerContractService.sendVerifiedForSignature(new Set<Id>{ draft.Id });
        Test.stopTest();

        System.assertEquals('Draft', withoutPdf, 'Not sent without its PDF');
        Contract sent = contractOf(draft.Id);
        System.assertEquals('Sent for Signature', sent.Contract_Stage__c, 'Sent once the PDF is saved');
        System.assertEquals('In Approval Process', sent.Status);
    }

    // With nobody holding the Head of Sales role, the CP Manager's task alone verifies the draft
    @isTest
    static void withoutAHeadOfSalesTheCpManagerVerifiesAlone() {
        People team = people();
        PartnerContractService.roleHeadOfSales = null;
        Account partner = partnerOf(team);
        Contract draft = firstContract(partner);
        withDraftPdf(draft.Id);

        Test.startTest();
        System.runAs(team.cpManager) {
            update new Task(Id = draft.Verification_Task_Id__c, Status = 'Completed');
        }
        Test.stopTest();

        System.assertEquals(null, draft.Head_Of_Sales_Task_Id__c, 'No Head of Sales task');
        System.assertEquals('Sent for Signature', contractOf(draft.Id).Contract_Stage__c);
    }

    // Signed (with the date) gives the CP Executive the upload task, and the partner stays on temporary access; Completed
    // needs the contract dates and the signed scan in the contract's Signed Document folder (not just any file of the
    // contract), which becomes the Signed Document, activates the contract and makes the partner Exclusive
    @isTest
    static void completedNotSignedMakesThePartnerExclusive() {
        People team = people();
        Account partner = partnerOf(team);
        Contract sent = sentContract(team, partner);
        Date signedOn = Date.today().addDays(-1);

        Test.startTest();
        String withoutDate = errorOf(new Contract(Id = sent.Id, Contract_Stage__c = 'Signed'), team.cpExecutive);
        System.assertEquals(null, errorOf(new Contract(Id = sent.Id, Contract_Stage__c = 'Signed', Signed_On__c = signedOn), team.cpExecutive));
        Test.getEventBus().deliver();
        String partnerType = [SELECT Partner_Type__c FROM Account WHERE Id = :partner.Id].Partner_Type__c;
        List<Task> uploadTasks = [SELECT OwnerId, Subject FROM Task WHERE WhatId = :sent.Id AND OwnerId = :team.cpExecutive.Id];
        // The draft PDF (sentContract) is in the Contract Generated Document folder: it is not a signed copy
        Document__c signedFolder = new Document__c(Name = 'Signed Document', Contract__c = sent.Id, Document_Id__c = 'SIGNED-FOLDER');
        insert signedFolder;
        String withoutScan = errorOf(new Contract(Id = sent.Id, Contract_Stage__c = 'Completed', Contract_Start__c = Date.today(),
            Contract_End__c = Date.today().addYears(1)), team.cpExecutive);
        Sub_Document__c scan = new Sub_Document__c(Name = 'Signed agent contract.pdf', Document__c = signedFolder.Id);
        insert scan;
        String withoutDates = errorOf(new Contract(Id = sent.Id, Contract_Stage__c = 'Completed'), team.cpExecutive);
        System.assertEquals(null, errorOf(new Contract(Id = sent.Id, Contract_Stage__c = 'Completed', Contract_Start__c = Date.today(),
            Contract_End__c = Date.today().addYears(1)), team.cpExecutive));
        Test.getEventBus().deliver();
        Test.stopTest();

        System.assertEquals('Enter the date the partner signed the contract.', withoutDate);
        System.assertEquals('Temporary', partnerType, 'Not Exclusive at signing: the signed copy is not uploaded yet');
        System.assertEquals('Exclusive', [SELECT Partner_Type__c FROM Account WHERE Id = :partner.Id].Partner_Type__c,
            'Master Agent confirmed to Exclusive once the contract is completed');
        System.assertEquals(1, uploadTasks.size(), 'The CP Executive uploads the signed scan');
        System.assert(uploadTasks[0].Subject.contains('Contract Test Realty'), uploadTasks[0].Subject);
        System.assert(withoutDates.startsWith('Enter the start and end dates'), withoutDates);
        System.assertEquals(PartnerContractService.PARTNER_CONTRACT_SIGNED_COPY_NEEDED, withoutScan);
        Contract completed = contractOf(sent.Id);
        System.assertEquals('Completed', completed.Contract_Stage__c);
        System.assertEquals('Activated', completed.Status);
        System.assertEquals(signedOn, completed.CustomerSignedDate);
        System.assertEquals(Date.today(), completed.StartDate);
        System.assertEquals(scan.Id, completed.Signed_Document_Id__c, 'The scan in the Signed Document folder');
    }

    // Not Signed (with the reason): the contract goes back to Draft as its next version without a document, and the CP
    // Manager gets a task to generate it; the document they generate for the project is saved on the same contract (not a
    // new one) and goes to verification again, with the reason
    @isTest
    static void notSignedAsksTheCpManagerForTheNextDraft() {
        People team = people();
        Account partner = partnerOf(team);
        Contract sent = sentContract(team, partner);

        Test.startTest();
        String withoutReason = errorOf(new Contract(Id = sent.Id, Contract_Stage__c = 'Not Signed'), team.cpExecutive);
        System.assertEquals(null, errorOf(new Contract(Id = sent.Id, Contract_Stage__c = 'Not Signed',
            Not_Signed_Reason__c = 'Wants a 24-month term'), team.cpExecutive));
        Contract waiting = contractOf(sent.Id);
        Task ask = [SELECT Id, OwnerId, Subject, Description, Status FROM Task WHERE WhatId = :sent.Id AND Subject LIKE 'Generate draft %'];
        Contract next;
        System.runAs(team.cpManager) {
            next = generated(partner, sent.Project__c);
        }
        Test.stopTest();

        System.assertEquals('Enter why the partner did not sign the contract.', withoutReason);
        System.assertEquals('Draft', waiting.Contract_Stage__c);
        System.assertEquals('Draft', waiting.Status);
        System.assertEquals(2, waiting.Draft_Version__c);
        System.assertEquals(null, waiting.Draft_Document_Id__c, 'Waits for the CP Manager to generate draft 2');
        System.assertEquals(null, waiting.Verification_Task_Id__c, 'Nothing to verify yet');
        System.assertEquals(team.cpManager.Id, ask.OwnerId, 'The account owner\'s manager');
        System.assertEquals(String.format(PartnerContractService.PARTNER_CONTRACT_NEXT_DRAFT_SUBJECT,
            new List<Object>{ 'Contract Test Realty', '2' }), ask.Subject);
        System.assert(ask.Description.contains('Wants a 24-month term') && ask.Description.contains('Contract Test Heights'), ask.Description);

        System.assertEquals(sent.Id, next.Id, 'Draft 2 of the same contract');
        System.assertEquals(1, [SELECT COUNT() FROM Contract WHERE AccountId = :partner.Id]);
        System.assertEquals(2, next.Draft_Version__c);
        System.assertEquals('Draft', next.Contract_Stage__c);
        System.assert(next.Draft_Document_Id__c != null && next.Draft_Document_Id__c.startsWith('069'), next.Draft_Document_Id__c);
        System.assertNotEquals(null, next.Verification_Task_Id__c, 'New verification tasks');
        System.assertNotEquals(sent.Verification_Task_Id__c, next.Verification_Task_Id__c);
        Task managerTask = [SELECT OwnerId, Description FROM Task WHERE Id = :next.Verification_Task_Id__c];
        System.assertEquals(team.cpManager.Id, managerTask.OwnerId);
        System.assert(managerTask.Description.contains('Wants a 24-month term'), managerTask.Description);
        System.assertEquals('Completed', [SELECT Status FROM Task WHERE Id = :ask.Id].Status, 'The CP Manager\'s task is done');
        System.assertEquals(3, next.Commission_Current_Rate__c, 'The contract keeps its commission %');
        System.assertEquals('Temporary', [SELECT Partner_Type__c FROM Account WHERE Id = :partner.Id].Partner_Type__c);
    }

    // The CP Executive moves a contract only to the next step: not to Signed while it is still being verified, and
    // nothing back to an earlier step
    @isTest
    static void theStagesGoInOrder() {
        People team = people();
        Account partner = partnerOf(team);
        Contract draft = firstContract(partner);

        Test.startTest();
        String tooEarly = errorOf(new Contract(Id = draft.Id, Contract_Stage__c = 'Signed', Signed_On__c = Date.today()), team.cpExecutive);
        Test.stopTest();

        System.assertEquals(String.format(PartnerContractService.PARTNER_CONTRACT_STAGE_ORDER, new List<Object>{ 'Draft', 'Signed' }), tooEarly);
        System.assertEquals('Draft', contractOf(draft.Id).Contract_Stage__c);
    }

    // A contract is generated only with its CLM document: the standard New button is refused, and a check before the
    // document is made gives the project and commission % it will print, saving nothing; only channel partners get one
    @isTest
    static void aContractIsGeneratedOnlyWithItsDocument() {
        People team = people();
        Account partner = partnerOf(team);
        Account customer = new Account(Name = 'Contract Test Customer',
            RecordTypeId = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Customer').getRecordTypeId());
        insert customer;
        Project__c project = projectWithCommission('Contract Test Heights');
        qualifyByVisits(partner, project.Id);

        Test.startTest();
        String byNewButton;
        try {
            insert new Contract(AccountId = partner.Id, Project__c = project.Id, Status = 'Draft');
        } catch (DmlException e) {
            byNewButton = e.getDmlMessage(0);
        }
        PartnerContractService.Generation check = PartnerContractService.checkGeneration(partner.Id, null);
        String forCustomer;
        try {
            PartnerContractService.checkGeneration(customer.Id, project.Id);
        } catch (PartnerContractService.ContractException e) {
            forCustomer = e.getMessage();
        }
        String withoutDocument;
        try {
            PartnerContractService.saveGeneratedDraft(partner.Id, project.Id, null);
        } catch (PartnerContractService.ContractException e) {
            withoutDocument = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals(PartnerContractService.PARTNER_CONTRACT_USE_REFERRAL, byNewButton);
        System.assertEquals(PartnerContractService.PARTNER_CONTRACT_USE_REFERRAL, withoutDocument);
        System.assertEquals(PartnerContractService.PARTNER_CONTRACT_ONLY_PARTNERS, forCustomer);
        System.assertEquals(null, check.contractId, 'A new contract');
        System.assertEquals(project.Id, check.projectId, 'The project of the first completed site visit');
        System.assertEquals(3, check.commission, 'The % the document prints');
        System.assertEquals(1, check.version);
        System.assertEquals(0, [SELECT COUNT() FROM Contract WHERE AccountId = :partner.Id], 'Nothing is saved');
        System.assertEquals(0, [SELECT COUNT() FROM Task WHERE WhatId = :partner.Id OR What.Type = 'Contract'], 'No tasks');
    }

    // Changes without a contract, or of another kind, change nothing
    @isTest
    static void ignoresChangesItDoesNotKnow() {
        PartnerContractService.applyChanges(new List<Partner_Contract_Change__e>{
            new Partner_Contract_Change__e(Change__c = 'Signed'),
            new Partner_Contract_Change__e(Contract_Id__c = '800000000000000AAA', Change__c = 'Other')
        });
        PartnerContractService.verificationTasksClosed(new List<Task>(), null);
        System.assertEquals(0, [SELECT COUNT() FROM Contract]);
    }
    // The first contract: not before the partner meets the conditions of its temporary access; then for the project of
    // its first completed site visit (empty Project takes it; another project is refused, naming the right one)
    @isTest
    static void theFirstContractWaitsForTheConditionsAndTakesTheirProject() {
        People team = people();
        Account partner = partnerOf(team);
        Project__c project = projectWithCommission('Contract Test Heights');
        Project__c otherProject = CommissionTestData.project('Contract Test Other');
        User admin = new User(Id = UserInfo.getUserId());

        PartnerTemporaryAccess.setting = (Partner_Portal_Setting__mdt) JSON.deserialize(JSON.serialize(new Map<String, Object>{
            'DeveloperName' => 'Default', 'Exclusive_Converted_Leads__c' => 1, 'Exclusive_Site_Visits__c' => 3,
            'Completed_Visit_Status__c' => 'Completed', 'Denial_Grace_Days__c' => 2
        }), Partner_Portal_Setting__mdt.class);
        String beforeConditions = generationError(partner, project.Id, admin);
        // The visits are backdated, which a test may do only before Test.startTest
        qualifyByVisits(partner, project.Id);

        Test.startTest();
        String wrongProject = generationError(partner, otherProject.Id, admin);
        Contract first = generated(partner, null);
        Test.stopTest();

        System.assertEquals(String.format(PartnerContractService.PARTNER_CONTRACT_NOT_ELIGIBLE, new List<Object>{ 'Contract Test Realty' }),
            beforeConditions);
        System.assertEquals(String.format(PartnerContractService.PARTNER_CONTRACT_FIRST_PROJECT,
            new List<Object>{ 'Contract Test Realty', 'Contract Test Heights', PartnerTemporaryAccess.BY_SITE_VISIT }), wrongProject);
        System.assertEquals(project.Id, first.Project__c);
        System.assertEquals('Draft', first.Contract_Stage__c);
        System.assertEquals(1, [SELECT COUNT() FROM Contract WHERE AccountId = :partner.Id]);
    }

    // Once Exclusive, a partner gets any number of additional contracts, for the project the CP Manager chooses (the same
    // project again too), each with that project's commission %; the project must be chosen
    @isTest
    static void anExclusivePartnerGetsAdditionalContractsForAnyProject() {
        People team = people();
        Account partner = partnerOf(team);
        Project__c project = projectWithCommission('Contract Test Heights');
        insert new Contract(AccountId = partner.Id, Status = 'Draft', Contract_Stage__c = 'Completed', Signed_On__c = Date.today().addDays(-40),
            Contract_Start__c = Date.today().addDays(-35), Contract_End__c = Date.today().addDays(330));
        update new Account(Id = partner.Id, Partner_Type__c = 'Exclusive');
        User admin = new User(Id = UserInfo.getUserId());

        Test.startTest();
        String withoutProject = generationError(partner, null, admin);
        Contract second = generated(partner, project.Id);
        Contract third = generated(partner, project.Id);
        Test.stopTest();

        System.assertEquals(PartnerContractService.PARTNER_CONTRACT_CHOOSE_PROJECT, withoutProject);
        System.assertEquals(project.Id, second.Project__c);
        System.assertEquals(3, second.Commission_Current_Rate__c);
        System.assertEquals(project.Id, third.Project__c, 'The same project again');
        System.assertEquals('Draft', third.Contract_Stage__c);
        System.assertNotEquals(null, third.Verification_Task_Id__c, 'Each goes to verification');
        System.assertEquals(3, [SELECT COUNT() FROM Contract WHERE AccountId = :partner.Id]);
        System.assertEquals('Exclusive', [SELECT Partner_Type__c FROM Account WHERE Id = :partner.Id].Partner_Type__c);
    }

    // Only the CP Manager (the role, or the account owner's manager) or an administrator generates a contract
    @isTest
    static void onlyTheCpManagerGeneratesAContract() {
        People team = people();
        Account partner = partnerOf(team);
        Project__c project = projectWithCommission('Contract Test Heights');
        update new Account(Id = partner.Id, Partner_Type__c = 'Exclusive');
        Id standardProfileId = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1].Id;
        User outsider = newUser(standardProfileId, 'ctout', null);
        User cpManagerByRole = newUser(standardProfileId, 'ctrol', null);
        System.runAs(new User(Id = UserInfo.getUserId())) {
            cpManagerByRole.UserRoleId = roleId(RoleUsers.CP_MANAGER);
            insert new List<User>{ outsider, cpManagerByRole };
        }

        Test.startTest();
        String byOutsider = generationError(partner, project.Id, outsider);
        String byRole = generationError(partner, project.Id, cpManagerByRole);
        Test.stopTest();

        System.assertEquals(PartnerContractService.PARTNER_CONTRACT_ONLY_CP_MANAGER, byOutsider);
        System.assertEquals(null, byRole, 'The CP Manager role generates it');
    }

    // No contract for an executive (contracts are the channel partner's), for a partner whose access is closed, or for a
    // project without an approved channel partner commission
    @isTest
    static void refusesExecutivesClosedPartnersAndProjectsWithoutCommission() {
        People team = people();
        Account partner = partnerOf(team);
        Project__c project = projectWithCommission('Contract Test Heights');
        Project__c noCommission = CommissionTestData.project('Contract Test Plain');
        update new Account(Id = partner.Id, Partner_Type__c = 'Exclusive');
        Account executive = new Account(Name = 'Contract Test Executive', RecordTypeId = partnerPortalRegistrationController.partnerRecordTypeId(),
            OwnerId = team.owner.Id, Channel_Head__c = partner.Id, Partner_Type__c = 'Exclusive');
        Account denied = new Account(Name = 'Contract Test Denied', RecordTypeId = partnerPortalRegistrationController.partnerRecordTypeId(),
            OwnerId = team.owner.Id, Partner_Type__c = 'Access Denied');
        insert new List<Account>{ executive, denied };
        User admin = new User(Id = UserInfo.getUserId());

        Test.startTest();
        String forExecutive = generationError(executive, project.Id, admin);
        String forDenied = generationError(denied, project.Id, admin);
        String withoutCommission = generationError(partner, noCommission.Id, admin);
        Test.stopTest();

        System.assertEquals(String.format(PartnerContractService.PARTNER_CONTRACT_FOR_THE_HEAD,
            new List<Object>{ 'Contract Test Executive', 'Contract Test Realty' }), forExecutive);
        System.assertEquals(String.format(PartnerContractService.PARTNER_CONTRACT_NO_ACCESS,
            new List<Object>{ 'Contract Test Denied', 'Access Denied' }), forDenied);
        System.assertEquals(String.format(PartnerContractService.PARTNER_CONTRACT_NO_COMMISSION,
            new List<Object>{ 'Contract Test Plain' }), withoutCommission);
    }

    // A generated contract keeps its project and commission %; a contract made before contracts had projects may be
    // given its project once, and then takes that project's commission %
    @isTest
    static void theProjectAndCommissionCannotChange() {
        People team = people();
        Account partner = partnerOf(team);
        Project__c project = projectWithCommission('Contract Test Heights');
        Project__c otherProject = CommissionTestData.project('Contract Test Other');
        update new Account(Id = partner.Id, Partner_Type__c = 'Exclusive');
        Contract older = new Contract(AccountId = partner.Id, Status = 'Draft', Contract_Stage__c = 'Completed', Signed_On__c = Date.today().addDays(-40),
            Contract_Start__c = Date.today().addDays(-35), Contract_End__c = Date.today().addDays(330));
        insert older;
        Contract generatedContract = generated(partner, project.Id);
        User admin = new User(Id = UserInfo.getUserId());

        Test.startTest();
        String newProject = errorOf(new Contract(Id = generatedContract.Id, Project__c = otherProject.Id), admin);
        String newRate = errorOf(new Contract(Id = generatedContract.Id, Commission_Current_Rate__c = 9), admin);
        String backfill = errorOf(new Contract(Id = older.Id, Project__c = project.Id), admin);
        Test.stopTest();

        System.assertEquals(PartnerContractService.PARTNER_CONTRACT_PROJECT_LOCKED, newProject);
        System.assertEquals(PartnerContractService.PARTNER_CONTRACT_COMMISSION_LOCKED, newRate);
        System.assertEquals(null, backfill, 'An older contract is given its project');
        Contract filled = contractOf(older.Id);
        System.assertEquals(project.Id, filled.Project__c);
        System.assertEquals(3, filled.Commission_Current_Rate__c, 'With the project\'s commission %');
    }

    // The project's channel partner rate in force on a day: the approved configuration's CP External percentage
    @isTest
    static void readsTheProjectsChannelPartnerCommission() {
        Project__c project = projectWithCommission('Contract Test Heights');
        Project__c plain = CommissionTestData.project('Contract Test Plain');

        Test.startTest();
        Map<Id, Commission_Rate__c> today = PartnerContractService.partnerCommissionOf(new Set<Id>{ project.Id, plain.Id }, Date.today());
        Map<Id, Commission_Rate__c> later = PartnerContractService.partnerCommissionOf(new Set<Id>{ project.Id }, Date.today().addDays(400));
        Test.stopTest();

        System.assertEquals(3, today.get(project.Id).Current_Rate__c);
        System.assertEquals(4, today.get(project.Id).Exceed_Rate__c);
        System.assertEquals(false, today.containsKey(plain.Id), 'No approved setup');
        System.assertEquals(true, later.isEmpty(), 'Not after the setup ends');
    }
}