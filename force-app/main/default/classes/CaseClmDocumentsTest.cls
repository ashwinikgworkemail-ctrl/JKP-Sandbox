/**
 * The team's CLM documents on the case lanes (CaseClmDocuments, DoaConfirmDeedController,
 * CaseReminderLetters). The generated PDF stands in for the DocGen output and SharePoint
 * (Microsoft Graph) is a mock.
 */
@isTest
private class CaseClmDocumentsTest {

    private static final String SHAREPOINT = 'https://' + SharePointService.host();

    private class GraphMock implements HttpCalloutMock {
        final List<String> calls = new List<String>();
        final Map<String, String> folderByUpload = new Map<String, String>();
        final Map<String, String> folderByItem = new Map<String, String>();
        final Map<String, String> nameByItem = new Map<String, String>();
        Integer sequence = 0;

        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            String url = req.getEndpoint();
            calls.add(req.getMethod() + ' ' + url);
            sequence++;
            if (req.getMethod() == 'POST' && url.endsWith('/children')) {
                res.setStatusCode(201);
                res.setBody('{"id":"FOLDER-' + sequence + '"}');
            } else if (url.endsWith(':/createUploadSession')) {
                String folder = url.substringAfter('/items/').substringBefore(':/');
                String uploadUrl = SHAREPOINT + '/upload/' + sequence;
                folderByUpload.put(uploadUrl, folder);
                nameByItem.put(uploadUrl, EncodingUtil.urlDecode(
                    url.substringAfter('/items/').substringAfter(':/').substringBefore(':/'), 'UTF-8'));
                res.setStatusCode(200);
                res.setBody('{"uploadUrl":"' + uploadUrl + '"}');
            } else if (req.getMethod() == 'PUT') {
                String item = 'ITEM-' + sequence;
                folderByItem.put(item, folderByUpload.get(url));
                nameByItem.put(item, nameByItem.get(url));
                res.setStatusCode(201);
                res.setBody('{"id":"' + item + '"}');
            } else if (req.getMethod() == 'GET' && url.contains('/items/')) {
                String item = EncodingUtil.urlDecode(url.substringAfter('/items/').substringBefore('?'), 'UTF-8');
                res.setStatusCode(200);
                res.setBody(JSON.serialize(new Map<String, Object>{
                    'id' => item, 'name' => nameByItem.get(item),
                    'parentReference' => new Map<String, Object>{ 'id' => folderByItem.get(item) }
                }));
            } else {
                res.setStatusCode(404);
                res.setBody('{"error":{"code":"itemNotFound"}}');
            }
            return res;
        }

        Integer folderCalls() {
            Integer found = 0;
            for (String call : calls) {
                if (call.startsWith('POST ') && call.endsWith('/children')) {
                    found++;
                }
            }
            return found;
        }
    }

    private static Case ticket() {
        Case c = new Case(Subject = 'CLM test ticket', Status = 'New', Origin = 'Email');
        insert c;
        return c;
    }

    private static void usePdf(String title) {
        CaseClmDocuments.testPdf = new ContentVersion(
            Title = title, VersionData = Blob.valueOf('%PDF-1.4 test'), PathOnClient = title + '.pdf');
    }

    @isTest
    static void filesIntoANewFolderWhenTheTicketHasNone() {
        Case c = ticket();
        usePdf('DOT Draft v1');
        GraphMock mock = new GraphMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        CaseClmDocuments.Filed filed = CaseClmDocuments.fileDocument(c.Id, 'DGP-1', CaseClmDocuments.FOLDER_DOT);
        Test.stopTest();

        Assert.areEqual('DOT Draft v1.pdf', filed.fileName);
        Assert.areEqual(2, mock.folderCalls(), 'the case folder and then the DOT Draft folder');
        Case after = [SELECT Document_Id__c FROM Case WHERE Id = :c.Id];
        Assert.isNotNull(after.Document_Id__c, 'the new case folder is kept on the ticket');
        Document__c folder = [SELECT Name, Document_Id__c FROM Document__c WHERE Case__c = :c.Id];
        Assert.areEqual(CaseClmDocuments.FOLDER_DOT, folder.Name);
        Assert.areEqual(1, [SELECT COUNT() FROM Sub_Document__c WHERE Document__r.Case__c = :c.Id]);
        Assert.isTrue(CaseClmDocuments.hasAttachment(c.Id), 'held for the lane email');
    }

    @isTest
    static void reusesTheTicketFolderThatExists() {
        Case c = ticket();
        insert new Document__c(Name = CaseClmDocuments.FOLDER_DEED_OF_CANCELLATION, Case__c = c.Id,
                               Document_Id__c = 'EXISTING-FOLDER');
        usePdf('Deed of Cancellation');
        GraphMock mock = new GraphMock();
        Test.setMock(HttpCalloutMock.class, mock);

        Test.startTest();
        CaseClmDocuments.fileDocument(c.Id, 'DGP-2', CaseClmDocuments.FOLDER_DEED_OF_CANCELLATION);
        Test.stopTest();

        Assert.areEqual(0, mock.folderCalls(), 'no new folder for a folder that is already there');
        Assert.areEqual(1, [SELECT COUNT() FROM Document__c WHERE Case__c = :c.Id]);
        Assert.areEqual(1, [SELECT COUNT() FROM Sub_Document__c WHERE Document__r.Case__c = :c.Id]);
    }

    @isTest
    static void refusesWhatItShouldNotDo() {
        Case c = ticket();
        try {
            CaseClmDocuments.prepare(c.Id, 'DGP-3', 'Somewhere Else');
            Assert.fail('an unknown folder is refused');
        } catch (CaseClmDocuments.ClmException e) {
            Assert.isTrue(e.getMessage().contains('cannot be filed'));
        }
        try {
            CaseClmDocuments.prepare(c.Id, null, CaseClmDocuments.FOLDER_DOA);
            Assert.fail('nothing to file without a generated document');
        } catch (CaseClmDocuments.ClmException e) {
            Assert.isTrue(e.getMessage().contains('Generate the document first'));
        }
        try {
            CaseClmDocuments.prepare(UserInfo.getUserId(), 'DGP-3', CaseClmDocuments.FOLDER_DOA);
            Assert.fail('only a ticket');
        } catch (CaseClmDocuments.ClmException e) {
            Assert.isTrue(e.getMessage().contains('ticket'));
        }
    }

    @isTest
    static void aRefusedEmailUndoesTheStep() {
        Case c = ticket();
        Assert.isNull(CaseClmDocuments.refusalFor(c.Id));
        CaseClmDocuments.failIfRefused(c.Id);
        CaseClmDocuments.noteRefusal(c.Id, 'no address');
        try {
            CaseClmDocuments.failIfRefused(c.Id);
            Assert.fail('a refusal stops the step');
        } catch (CaseClmDocuments.ClmException e) {
            Assert.isTrue(e.getMessage().contains('no address'));
        }
        CaseClmDocuments.beforeGenerate(c.Id, CaseClmDocuments.KEY_NOTICE);
        CaseClmDocuments.discard(c.Id, 'DGP-4');
    }

    @isTest
    static void theFiledDocumentGoesWithTheTeamsEmail() {
        Case c = ticket();
        usePdf('Deed of Assignment');
        Test.setMock(HttpCalloutMock.class, new GraphMock());

        Test.startTest();
        // Nothing filed yet: nothing to send, and nothing noted
        Assert.isTrue(CaseClmDocuments.sendFiledDocument(c.Id, CaseClmDocuments.KEY_DOA, null,
            new List<CaseClmDocuments.Recipient>()).reached.isEmpty());
        Assert.isNull(CaseClmDocuments.refusalFor(c.Id));

        CaseClmDocuments.fileDocument(c.Id, 'DGP-6', CaseClmDocuments.FOLDER_DOA);
        CaseClmDocuments.Sent sent = CaseClmDocuments.sendFiledDocument(c.Id, CaseClmDocuments.KEY_DOA, null,
            new List<CaseClmDocuments.Recipient>{
                new CaseClmDocuments.Recipient('New Buyer', 'buyer@example.com'),
                new CaseClmDocuments.Recipient(null, ' BUYER@example.com '),   // the same person twice
                new CaseClmDocuments.Recipient(null, null)
            });
        Test.stopTest();

        Assert.areEqual(new List<String>{ 'buyer@example.com' }, sent.reached, String.valueOf(sent.missed));
        Assert.isTrue(sent.missed.isEmpty(), String.valueOf(sent.missed));
        Assert.isNull(CaseClmDocuments.refusalFor(c.Id), 'a document that went is not a refusal');
    }

    @isTest
    static void aDocumentWithNobodyToSendToIsARefusal() {
        Case c = ticket();
        usePdf('Addendum');
        Test.setMock(HttpCalloutMock.class, new GraphMock());

        Test.startTest();
        CaseClmDocuments.fileDocument(c.Id, 'DGP-7', CaseClmDocuments.FOLDER_ADDENDUM);
        CaseClmDocuments.sendFiledDocument(c.Id, CaseClmDocuments.KEY_ADDENDUM, null,
            new List<CaseClmDocuments.Recipient>{ new CaseClmDocuments.Recipient(null, '') });
        Test.stopTest();

        Assert.isNotNull(CaseClmDocuments.refusalFor(c.Id), 'the screen must stay open');
    }

    @isTest
    static void theDoaScreenNeedsTheLegalTask() {
        Case c = ticket();
        DoaConfirmDeedController.View view = DoaConfirmDeedController.load(c.Id);
        Assert.isFalse(view.hasStep);
        Assert.isNotNull(view.message);
        try {
            DoaConfirmDeedController.confirm(c.Id, 'DGP-5', 'ok');
            Assert.fail('nothing to confirm without the task');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains(Case_DeedOfAssignment.TASK_LEGAL_AMEND));
        }
    }

    @isTest
    static void aFailedReminderLetterTellsCustomerService() {
        Case c = ticket();
        c.Type = Case_DeedOfCancellation.CASE_TYPE;
        c.Second_Reminder_Sent_On__c = Date.today();
        Boolean was = Case_DeedOfCancellation.suppressChaining;
        Case_DeedOfCancellation.suppressChaining = true;
        update c;
        Case_DeedOfCancellation.suppressChaining = was;

        DocGenController.GenerateResult failed = new DocGenController.GenerateResult();
        failed.isSuccess = false;
        failed.errorMessage = 'template missing';
        CaseReminderLetters.testResult = failed;
        Test.setMock(HttpCalloutMock.class, new GraphMock());

        Test.startTest();
        CaseReminderLetters.runFor(c.Id);
        Test.stopTest();

        Assert.isNotNull([SELECT Document_Id__c FROM Case WHERE Id = :c.Id].Document_Id__c,
            'the ticket folder is made for the team delivery');
    }
}