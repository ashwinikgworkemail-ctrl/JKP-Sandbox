// The My Contract page of the partner portal (partnerWebPortalContractController), run as a partner like the portal
// runs it: the channel head's contract at each stage, the files they may download (the draft once it is ready to sign,
// the signed scan once the contract is completed), and what is refused: other files, files that are gone or too large,
// other partners' contracts, executives and users without a partner account.
// Contracts are inserted at the stage a test needs: ContractTrigger reacts only to stage changes, and the updates here
// that record the files keep the stage.
@isTest
private class partnerWebPortalContractControllerTest {

    private static final String DRAFT_TITLE = 'Agent Contract - M/s Portal Test - Draft 2';
    private static final String DRAFT_PDF = '%PDF-1.4 the agent contract to sign';
    private static final String SIGNED_TITLE = 'Signed agent contract';
    private static final String SIGNED_SCAN = 'the signed and scanned agent contract';
    // The signed scan's id in the SharePoint library, and the short-lived address SharePoint gives for it
    private static final String SIGNED_ITEM_ID = 'ITEM-SIGNED';
    private static final String FRESH_URL = 'https://keells.sharepoint.com/sites/JKPConnectDataHub/download.aspx?id=signed&tempauth=t1';

    // Stands in for the Graph call that works out a file's short-lived address, so no test calls SharePoint
    private static void mockFreshLinks() {
        SharePointLinks.testUrlByItemId = new Map<String, String>{ SIGNED_ITEM_ID => FRESH_URL };
    }

    private static Id accountOf(User portalUser) {
        return [SELECT Contact.AccountId FROM User WHERE Id = :portalUser.Id].Contact.AccountId;
    }

    // The test partner's temporary access: a month either side of today, so the window is always open. Fixed dates
    // were used here once and the whole class began failing the day they ran out.
    private static final Date ACCESS_START = Date.today().addDays(-30);
    private static final Date ACCESS_END = Date.today().addDays(30);

    // The test partner, a channel head whose temporary access is running now
    private static User temporaryPartner() {
        User partner = PartnerPortalTestUser.create();
        update new Account(Id = accountOf(partner), Partner_Type__c = 'Temporary',
            Temporary_Access_Start_Date__c = ACCESS_START, Temporary_Access_End_Date__c = ACCESS_END);
        return partner;
    }

    // A date as the page writes it
    private static String asShown(Date value) {
        return Datetime.newInstance(value, Time.newInstance(12, 0, 0, 0)).format('dd MMM yyyy');
    }

    // Another channel partner account; one that already has its SharePoint folder, so no folder job is queued
    private static Account channelPartner(String name, Id channelHeadId) {
        Account partner = new Account(Name = name, RecordTypeId = partnerPortalRegistrationController.partnerRecordTypeId(),
            Channel_Head__c = channelHeadId, Document_Id__c = 'test-folder');
        insert partner;
        return partner;
    }

    // A contract of the account at this stage, with what the stage needs (the Contract validation rules)
    private static Contract contractAt(Id accountId, String stage) {
        Contract record = new Contract(AccountId = accountId, Status = 'Draft', Contract_Stage__c = stage, Draft_Version__c = 2,
            ContractTerm = 12, StartDate = Date.newInstance(2026, 10, 5));
        if (stage == 'Not Signed') {
            record.Not_Signed_Reason__c = 'Wants a longer term';
        }
        if (stage == 'Signed' || stage == 'Completed') {
            record.Signed_On__c = Date.newInstance(2026, 10, 1);
        }
        if (stage == 'Completed') {
            record.Contract_Start__c = Date.newInstance(2026, 10, 5);
            record.Contract_End__c = Date.newInstance(2027, 10, 4);
        }
        insert record;
        return record;
    }

    // A file on the record, as JKP adds it; returns its ContentDocument Id
    private static Id fileOn(Id recordId, String title, String pathOnClient, String body) {
        ContentVersion version = new ContentVersion(Title = title, PathOnClient = pathOnClient, VersionData = Blob.valueOf(body),
            FirstPublishLocationId = recordId);
        insert version;
        return [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :version.Id].ContentDocumentId;
    }

    // The contract with its draft PDF and its signed scan recorded in the document Ids, whatever its stage, so that the
    // stage alone decides what may be downloaded
    private static Contract withFiles(Contract record) {
        Contract change = new Contract(Id = record.Id,
            Draft_Document_Id__c = fileOn(record.Id, DRAFT_TITLE, 'agent-contract.pdf', DRAFT_PDF),
            Signed_Document_Id__c = fileOn(record.Id, SIGNED_TITLE, 'signed-contract.jpg', SIGNED_SCAN));
        update change;
        return change;
    }

    // The contract's signed scan as a Sub Document in its Signed Document folder in SharePoint, with this link (none
    // when blank, which stands for a Sub Document with no file in SharePoint at all), recorded on the contract
    private static Sub_Document__c signedScanIn(Contract record, String link) {
        Document__c signedFolder = new Document__c(Name = 'Signed Document', Contract__c = record.Id, Document_Id__c = 'SIGNED-FOLDER');
        insert signedFolder;
        Sub_Document__c scan = new Sub_Document__c(Name = 'Signed agent contract.pdf', Document__c = signedFolder.Id,
            Item_Id__c = String.isBlank(link) ? null : SIGNED_ITEM_ID);
        insert scan;
        update new Contract(Id = record.Id, Signed_Document_Id__c = scan.Id);
        return scan;
    }

    // The reason the file is refused, or null when it downloads
    private static String refusalOf(String kind) {
        try {
            partnerWebPortalContractController.getContractFile(kind, null);
        } catch (AuraHandledException e) {
            return e.getMessage();
        }
        return null;
    }

    private static String contentOf(partnerWebPortalContractController.FileDownload file) {
        return EncodingUtil.base64Decode(file.base64).toString();
    }

    @isTest
    static void withoutAContractThePartnerSeesWhatComesNext() {
        User partner = temporaryPartner();

        partnerWebPortalContractController.ContractView view;
        String draftRefused;
        String signedRefused;
        Test.startTest();
        System.runAs(partner) {
            view = partnerWebPortalContractController.getMyContract();
            draftRefused = refusalOf('draft');
            signedRefused = refusalOf('signed');
        }
        Test.stopTest();

        System.assert(view.available, 'A channel head has their contract here');
        System.assert(!view.isExecutive);
        System.assert(!view.hasContract);
        System.assertEquals(0, view.step, 'No step yet');
        System.assertEquals(null, view.stage);
        System.assertEquals(null, view.contractNumber);
        System.assertEquals(partnerWebPortalContractController.PARTNER_PORTAL_CONTRACT_NONE, view.message);
        System.assertEquals('Temporary', view.partnerType);
        System.assertEquals(asShown(ACCESS_START), view.temporaryStart);
        System.assertEquals(asShown(ACCESS_END), view.temporaryEnd);
        System.assert(!view.canDownloadDraft && !view.canDownloadSigned);
        System.assertEquals(partnerWebPortalContractController.DRAFT_NOT_READY, draftRefused);
        System.assertEquals(partnerWebPortalContractController.SIGNED_NOT_READY, signedRefused);
    }

    // Each stage's step, message and downloads: the draft from Sent for Signature on, never while it is being prepared;
    // the signed scan only once the contract is Completed
    @isTest
    static void eachStageShowsItsStepMessageAndDownloads() {
        User partner = temporaryPartner();
        Id accountId = accountOf(partner);
        List<String> stages = new List<String>{ 'Draft', 'Not Signed', 'Sent for Signature', 'Signed', 'Completed' };

        Map<String, partnerWebPortalContractController.ContractView> views = new Map<String, partnerWebPortalContractController.ContractView>();
        Map<String, String> numbers = new Map<String, String>();
        Test.startTest();
        for (String stage : stages) {
            delete [SELECT Id FROM Contract WHERE AccountId = :accountId];
            Contract record = withFiles(contractAt(accountId, stage));
            numbers.put(stage, [SELECT ContractNumber FROM Contract WHERE Id = :record.Id].ContractNumber);
            System.runAs(partner) {
                views.put(stage, partnerWebPortalContractController.getMyContract());
            }
        }
        Test.stopTest();

        Map<String, Integer> steps = new Map<String, Integer>{
            'Draft' => 1, 'Not Signed' => 1, 'Sent for Signature' => 2, 'Signed' => 3, 'Completed' => 4
        };
        Map<String, String> messages = new Map<String, String>{
            'Draft' => partnerWebPortalContractController.PARTNER_PORTAL_CONTRACT_PREPARING,
            'Not Signed' => partnerWebPortalContractController.PARTNER_PORTAL_CONTRACT_PREPARING,
            'Sent for Signature' => partnerWebPortalContractController.PARTNER_PORTAL_CONTRACT_READY,
            'Signed' => partnerWebPortalContractController.PARTNER_PORTAL_CONTRACT_SIGNED,
            'Completed' => partnerWebPortalContractController.PARTNER_PORTAL_CONTRACT_COMPLETED
        };
        Set<String> draftDownloads = new Set<String>{ 'Sent for Signature', 'Signed', 'Completed' };
        for (String stage : stages) {
            partnerWebPortalContractController.ContractView view = views.get(stage);
            System.assert(view.available && view.hasContract, stage);
            System.assertEquals(stage, view.stage);
            System.assertEquals(numbers.get(stage), view.contractNumber, stage);
            System.assertEquals(steps.get(stage), view.step, stage);
            System.assertEquals(messages.get(stage), view.message, stage);
            System.assertEquals(draftDownloads.contains(stage), view.canDownloadDraft, 'The draft of a contract that is ' + stage);
            System.assertEquals(stage == 'Completed', view.canDownloadSigned, 'The signed scan of a contract that is ' + stage);
            System.assertEquals(2, view.draftVersion);
            // The term is the months between the contract dates, and those are only set once it is Completed
            System.assertEquals(stage == 'Completed' ? 12 : null, view.termMonths,
                'The term of a contract that is ' + stage);
            System.assertEquals('Temporary', view.partnerType);
            System.assertEquals(asShown(ACCESS_END), view.temporaryEnd);
        }

        partnerWebPortalContractController.ContractView draft = views.get('Draft');
        System.assertEquals(null, draft.signedOn);
        System.assertEquals(null, draft.contractStart);
        System.assertEquals(null, draft.contractEnd);
        System.assertEquals('01 Oct 2026', views.get('Signed').signedOn);
        partnerWebPortalContractController.ContractView completed = views.get('Completed');
        System.assertEquals('01 Oct 2026', completed.signedOn);
        System.assertEquals('05 Oct 2026', completed.contractStart);
        System.assertEquals('04 Oct 2027', completed.contractEnd);
    }

    // A partner may hold several contracts (one per project, December 2026): the page lists them all, newest first, each
    // with its project, commission %, step and downloads; the top of the view is the newest
    @isTest
    static void showsEveryContractNewestFirst() {
        User partner = temporaryPartner();
        Id accountId = accountOf(partner);
        Project__c project = TestRecordDefaults.project('Contract Portal Heights', true);
        insert project;
        Contract older = contractAt(accountId, 'Completed');
        update new Contract(Id = older.Id, Project__c = project.Id);
        Contract newer = contractAt(accountId, 'Draft');
        Test.setCreatedDate(older.Id, Datetime.now().addDays(-30));
        Test.setCreatedDate(newer.Id, Datetime.now().addDays(-1));

        partnerWebPortalContractController.ContractView view;
        Test.startTest();
        System.runAs(partner) {
            view = partnerWebPortalContractController.getMyContract();
        }
        Test.stopTest();

        System.assertEquals([SELECT ContractNumber FROM Contract WHERE Id = :newer.Id].ContractNumber, view.contractNumber);
        System.assertEquals('Draft', view.stage);
        System.assertEquals(1, view.step);
        System.assertEquals(2, view.contracts.size(), 'Both contracts');
        System.assertEquals(newer.Id, view.contracts[0].id, 'Newest first');
        System.assertEquals(older.Id, view.contracts[1].id);
        System.assertEquals(4, view.contracts[1].step, 'Each with its own step');
        System.assertEquals('Contract Portal Heights', view.contracts[1].projectName);
        System.assertEquals(null, view.contracts[0].projectName);
    }

    // The commission % is shown as the contract names it: the rate, and the rate beyond the target when it differs
    @isTest
    static void writesTheCommissionOfAContract() {
        System.assertEquals('3%', partnerWebPortalContractController.commissionOf(new Contract(Commission_Current_Rate__c = 3)));
        System.assertEquals('2.5% (4% beyond the target)', partnerWebPortalContractController.commissionOf(
            new Contract(Commission_Current_Rate__c = 2.50, Commission_Exceed_Rate__c = 4.00)));
        System.assertEquals('5%', partnerWebPortalContractController.commissionOf(
            new Contract(Commission_Current_Rate__c = 5, Commission_Exceed_Rate__c = 5)));
        System.assertEquals(null, partnerWebPortalContractController.commissionOf(new Contract()));
    }

    // Each contract downloads its own files: the one asked for, never another partner's
    @isTest
    static void downloadsTheFilesOfTheContractAskedFor() {
        User partner = temporaryPartner();
        Id accountId = accountOf(partner);
        Contract completed = withFiles(contractAt(accountId, 'Completed'));
        Contract draft = withFiles(contractAt(accountId, 'Draft'));
        Test.setCreatedDate(completed.Id, Datetime.now().addDays(-30));
        Test.setCreatedDate(draft.Id, Datetime.now().addDays(-1));
        Account other = channelPartner('Another Channel Partner', null);
        Contract othersContract = withFiles(contractAt(other.Id, 'Completed'));

        partnerWebPortalContractController.FileDownload signed;
        String newestRefused;
        String othersRefused;
        String badIdRefused;
        Test.startTest();
        System.runAs(partner) {
            signed = partnerWebPortalContractController.getContractFile('signed', completed.Id);
            newestRefused = refusalOf('signed');
            try {
                partnerWebPortalContractController.getContractFile('signed', othersContract.Id);
            } catch (AuraHandledException e) {
                othersRefused = e.getMessage();
            }
            try {
                partnerWebPortalContractController.getContractFile('signed', 'not an id');
            } catch (AuraHandledException e) {
                badIdRefused = e.getMessage();
            }
        }
        Test.stopTest();

        System.assertEquals(SIGNED_SCAN, contentOf(signed), 'The completed contract\'s signed copy');
        System.assertEquals(partnerWebPortalContractController.SIGNED_NOT_READY, newestRefused, 'Without an Id: the newest, still a draft');
        System.assertEquals(partnerWebPortalContractController.UNKNOWN_CONTRACT, othersRefused);
        System.assertEquals(partnerWebPortalContractController.UNKNOWN_CONTRACT, badIdRefused);
    }

    // The draft cannot be downloaded while JKP prepares and verifies it; once it is Sent for Signature, the partner gets
    // the PDF to sign offline (but no signed copy yet)
    @isTest
    static void theDraftDownloadsOnlyOnceItIsReadyToSign() {
        User partner = temporaryPartner();
        Id accountId = accountOf(partner);
        withFiles(contractAt(accountId, 'Draft'));

        String whilePrepared;
        String signedWhileSent;
        partnerWebPortalContractController.FileDownload file;
        Test.startTest();
        System.runAs(partner) {
            whilePrepared = refusalOf('draft');
        }
        delete [SELECT Id FROM Contract WHERE AccountId = :accountId];
        withFiles(contractAt(accountId, 'Sent for Signature'));
        System.runAs(partner) {
            file = partnerWebPortalContractController.getContractFile('draft', null);
            signedWhileSent = refusalOf('signed');
        }
        Test.stopTest();

        System.assertEquals(partnerWebPortalContractController.DRAFT_NOT_READY, whilePrepared);
        System.assertEquals('Agent Contract - M-s Portal Test - Draft 2.pdf', file.fileName, 'The title with its extension, saved without a slash');
        System.assertEquals('application/pdf', file.mimeType);
        System.assertEquals(DRAFT_PDF, contentOf(file));
        System.assertEquals(partnerWebPortalContractController.SIGNED_NOT_READY, signedWhileSent);
    }

    // Signed: the draft still downloads, the signed scan not yet; Completed: the signed scan downloads too
    @isTest
    static void theSignedCopyDownloadsOnceTheContractIsCompleted() {
        User partner = temporaryPartner();
        Id accountId = accountOf(partner);
        withFiles(contractAt(accountId, 'Signed'));

        String signedWhileSigned;
        partnerWebPortalContractController.FileDownload draftWhileSigned;
        partnerWebPortalContractController.FileDownload signed;
        partnerWebPortalContractController.FileDownload draft;
        Test.startTest();
        System.runAs(partner) {
            signedWhileSigned = refusalOf('signed');
            draftWhileSigned = partnerWebPortalContractController.getContractFile('draft', null);
        }
        delete [SELECT Id FROM Contract WHERE AccountId = :accountId];
        withFiles(contractAt(accountId, 'Completed'));
        System.runAs(partner) {
            signed = partnerWebPortalContractController.getContractFile(' Signed ', null);
            draft = partnerWebPortalContractController.getContractFile('DRAFT', null);
        }
        Test.stopTest();

        System.assertEquals(partnerWebPortalContractController.SIGNED_NOT_READY, signedWhileSigned);
        System.assertEquals(DRAFT_PDF, contentOf(draftWhileSigned));
        System.assertEquals(SIGNED_TITLE + '.jpg', signed.fileName);
        System.assertEquals('image/jpeg', signed.mimeType);
        System.assertEquals(SIGNED_SCAN, contentOf(signed));
        System.assertEquals(DRAFT_PDF, contentOf(draft), 'The draft stays available');
    }

    // Kinds of file the page does not have, and files that are gone or too large to send
    @isTest
    static void refusesOtherFilesAndFilesItCannotSend() {
        User partner = temporaryPartner();
        Id accountId = accountOf(partner);
        Contract record = withFiles(contractAt(accountId, 'Sent for Signature'));
        Id goneFileId = fileOn(record.Id, 'Removed draft', 'removed-draft.pdf', DRAFT_PDF);
        delete new ContentDocument(Id = goneFileId);

        String otherKind;
        String noKind;
        String tooLarge;
        List<String> notFound = new List<String>();
        Test.startTest();
        System.runAs(partner) {
            otherKind = refusalOf('invoice');
            noKind = refusalOf(null);
            partnerWebPortalContractController.maxFileBytes = DRAFT_PDF.length() - 1;
            tooLarge = refusalOf('draft');
            partnerWebPortalContractController.maxFileBytes = 3 * 1024 * 1024;
        }
        for (String documentId : new List<String>{ String.valueOf(goneFileId), 'not-a-file-id', String.valueOf(record.Id) }) {
            update new Contract(Id = record.Id, Draft_Document_Id__c = documentId);
            System.runAs(partner) {
                notFound.add(refusalOf('draft'));
            }
        }
        Test.stopTest();

        System.assertEquals(partnerWebPortalContractController.UNKNOWN_FILE, otherKind);
        System.assertEquals(partnerWebPortalContractController.UNKNOWN_FILE, noKind);
        System.assertEquals(partnerWebPortalContractController.FILE_TOO_LARGE, tooLarge);
        for (String refusal : notFound) {
            System.assertEquals(partnerWebPortalContractController.FILE_NOT_FOUND, refusal, 'A deleted file, text that is no Id, a record that is no file');
        }
    }

    // Neither another channel partner's contract nor an executive's is the partner's
    @isTest
    static void anotherPartnersContractIsNeverShown() {
        User partner = temporaryPartner();
        Account other = channelPartner('Another Channel Partner', null);
        Account executive = channelPartner('An Executive Of The Partner', accountOf(partner));
        withFiles(contractAt(other.Id, 'Completed'));
        withFiles(contractAt(executive.Id, 'Sent for Signature'));

        partnerWebPortalContractController.ContractView view;
        String draftRefused;
        String signedRefused;
        Test.startTest();
        System.runAs(partner) {
            view = partnerWebPortalContractController.getMyContract();
            draftRefused = refusalOf('draft');
            signedRefused = refusalOf('signed');
        }
        Test.stopTest();

        System.assert(view.available);
        System.assert(!view.hasContract, 'Only the partner\'s own contract');
        System.assertEquals(0, view.step);
        System.assertEquals(null, view.contractNumber);
        System.assert(!view.canDownloadDraft && !view.canDownloadSigned);
        System.assertEquals(partnerWebPortalContractController.DRAFT_NOT_READY, draftRefused);
        System.assertEquals(partnerWebPortalContractController.SIGNED_NOT_READY, signedRefused);
    }

    // An executive's channel partner holds the contract: the executive sees only that, and downloads nothing, not even a
    // contract of their own account or their channel head's
    @isTest
    static void anExecutiveIsToldTheirChannelPartnerHoldsTheContract() {
        User executive = PartnerPortalTestUser.createExecutive(new List<Id>());
        Id executiveAccountId = accountOf(executive);
        Id headAccountId = [SELECT Channel_Head__c FROM Account WHERE Id = :executiveAccountId].Channel_Head__c;
        withFiles(contractAt(executiveAccountId, 'Completed'));
        withFiles(contractAt(headAccountId, 'Sent for Signature'));

        partnerWebPortalContractController.ContractView view;
        String draftRefused;
        String signedRefused;
        Test.startTest();
        System.runAs(executive) {
            view = partnerWebPortalContractController.getMyContract();
            draftRefused = refusalOf('draft');
            signedRefused = refusalOf('signed');
        }
        Test.stopTest();

        System.assert(!view.available, 'No contract page for an executive');
        System.assert(view.isExecutive);
        System.assert(!view.hasContract);
        System.assertEquals(0, view.step);
        System.assertEquals(partnerWebPortalContractController.PARTNER_PORTAL_CONTRACT_EXECUTIVE, view.message);
        System.assertEquals(null, view.contractNumber);
        System.assertEquals(null, view.partnerType);
        System.assert(!view.canDownloadDraft && !view.canDownloadSigned);
        System.assertEquals(partnerWebPortalContractController.PARTNER_PORTAL_CONTRACT_EXECUTIVE, draftRefused);
        System.assertEquals(partnerWebPortalContractController.PARTNER_PORTAL_CONTRACT_EXECUTIVE, signedRefused);
    }

    // An internal user previewing the site has no partner account, so no contract
    @isTest
    static void aUserWithoutAPartnerAccountHasNoContract() {
        partnerWebPortalContractController.ContractView view = partnerWebPortalContractController.getMyContract();

        System.assert(!view.available);
        System.assert(!view.isExecutive);
        System.assert(!view.hasContract);
        System.assertEquals(partnerWebPortalContractController.PARTNER_PORTAL_CONTRACT_NONE, view.message);
        System.assertEquals(partnerWebPortalContractController.NOT_A_PARTNER, refusalOf('draft'));
        System.assertEquals(partnerWebPortalContractController.NOT_A_PARTNER, refusalOf('signed'));
    }

    @isTest
    static void namesAndTypesTheSavedFile() {
        System.assertEquals('Agent Contract - M-s Zara - Draft 1.pdf', partnerWebPortalContractController.fileNameOf('Agent Contract - M/s Zara - Draft 1', 'pdf'));
        System.assertEquals('Signed contract.PDF', partnerWebPortalContractController.fileNameOf(' Signed contract.PDF ', 'pdf'), 'Not a second extension');
        System.assertEquals('a-b-c-d-e-f-g-h-i.txt', partnerWebPortalContractController.fileNameOf('a\\b/c:d*e?f"g<h>i', 'txt'));
        System.assertEquals('Contract', partnerWebPortalContractController.fileNameOf(null, null));

        System.assertEquals('application/pdf', partnerWebPortalContractController.mimeTypeOf('PDF', 'pdf'));
        System.assertEquals('image/png', partnerWebPortalContractController.mimeTypeOf('PNG', 'png'));
        System.assertEquals('image/jpeg', partnerWebPortalContractController.mimeTypeOf(null, 'jpeg'), 'By extension without a file type');
        System.assertEquals('application/vnd.openxmlformats-officedocument.wordprocessingml.document',
            partnerWebPortalContractController.mimeTypeOf('WORD_X', 'docx'));
        System.assertEquals('application/octet-stream', partnerWebPortalContractController.mimeTypeOf('UNKNOWN', 'xyz'));
    }

    // A contract whose files are in SharePoint: the signed scan is saved from the address SharePoint gives for that one
    // download, not from the link saved on the file, and no contents travel to the page
    @isTest
    static void aSharePointFileIsSavedFromTheAddressAskedForThatDownload() {
        User partner = temporaryPartner();
        signedScanIn(contractAt(accountOf(partner), 'Completed'), 'https://keells.sharepoint.com/:b:/s/JKPConnectDataHub/signed?e=Ab1');
        mockFreshLinks();

        partnerWebPortalContractController.FileDownload file;
        Integer callouts;
        Test.startTest();
        System.runAs(partner) {
            file = partnerWebPortalContractController.getContractFile('signed', null);
            callouts = Limits.getCallouts();
        }
        Test.stopTest();

        System.assertEquals(FRESH_URL, file.url, 'The address is worked out for this download, not read off the record');
        System.assertEquals(0, callouts, 'The address comes from the stand-in: nothing else calls SharePoint');
        System.assertEquals(null, file.base64, 'No contents travel to the page');
        System.assertEquals('Signed agent contract.pdf', file.fileName);
        System.assertEquals('application/pdf', file.mimeType);
    }

    // A Sub Document without a link, or one that was deleted, gives the page's own message
    @isTest
    static void aSharePointFileWithoutALinkIsNotFound() {
        User partner = temporaryPartner();
        Contract record = contractAt(accountOf(partner), 'Completed');
        Sub_Document__c scan = signedScanIn(record, null);

        String withoutLink;
        String deleted;
        Test.startTest();
        System.runAs(partner) {
            withoutLink = refusalOf('signed');
        }
        delete scan;
        System.runAs(partner) {
            deleted = refusalOf('signed');
        }
        Test.stopTest();

        System.assertEquals(partnerWebPortalContractController.FILE_NOT_FOUND, withoutLink);
        System.assertEquals(partnerWebPortalContractController.FILE_NOT_FOUND, deleted);
    }

    // The term is worked out from the two contract dates, never typed in and never from a setting
    @isTest
    static void theTermIsTheMonthsBetweenTheContractDates() {
        User partner = temporaryPartner();
        Contract record = contractAt(accountOf(partner), 'Completed');
        Map<String, List<Date>> spans = new Map<String, List<Date>>{
            'a full year' => new List<Date>{ Date.newInstance(2026, 1, 1), Date.newInstance(2026, 12, 31) },
            'half a year' => new List<Date>{ Date.newInstance(2026, 1, 1), Date.newInstance(2026, 6, 30) },
            'three years' => new List<Date>{ Date.newInstance(2026, 1, 1), Date.newInstance(2028, 12, 31) },
            'one month'   => new List<Date>{ Date.newInstance(2026, 6, 1), Date.newInstance(2026, 6, 30) }
        };
        Map<String, Integer> months = new Map<String, Integer>{
            'a full year' => 12, 'half a year' => 6, 'three years' => 36, 'one month' => 1
        };

        Map<String, Integer> shown = new Map<String, Integer>();
        for (String span : spans.keySet()) {
            update new Contract(Id = record.Id, Contract_Start__c = spans.get(span)[0], Contract_End__c = spans.get(span)[1]);
            System.runAs(partner) {
                shown.put(span, partnerWebPortalContractController.getMyContract().termMonths);
            }
        }
        // A contract still being drafted carries no dates yet, so there is no term on it to show. Put on another
        // partner's contract: this one's page shows its latest contract, which a second one here would displace.
        Contract dateless = new Contract(AccountId = channelPartner('M/s No Dates', null).Id, Status = 'Draft',
            Contract_Stage__c = 'Draft', Draft_Version__c = 1, ContractTerm = 12, StartDate = Date.today());
        insert dateless;
        Decimal withoutDates = [SELECT Term_Months__c FROM Contract WHERE Id = :dateless.Id].Term_Months__c;

        for (String span : months.keySet()) {
            System.assertEquals(months.get(span), shown.get(span), span);
        }
        System.assertEquals(null, withoutDates, 'No dates, no term - it is not guessed at');
    }
}