/**
 * BRD SW 18 - 20 (SPA document checklist on the Booking Form, CS verification), SW 26 (signing appointment) and
 * SW 28.4 (Customer Portal access email).
 */
@IsTest
private class SpaFlowsTest {

    private static final String FOLDER_ID = 'FOLDER-SPA';
    private static final String OPP_NAME = 'SPA Flow Booking';

    /** Microsoft Graph for one upload into the My Documents folder. */
    private class GraphMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            String url = req.getEndpoint();
            if (url.endsWith(':/createUploadSession')) {
                res.setStatusCode(200);
                res.setBody('{"uploadUrl":"https://' + SharePointService.host() + '/upload/session?guid=1"}');
            } else if (req.getMethod() == 'PUT') {
                res.setStatusCode(201);
                res.setBody('{"id":"ITEM-NIC"}');
            } else if (req.getMethod() == 'GET') {
                res.setStatusCode(200);
                res.setBody('{"id":"ITEM-NIC","name":"nic.pdf","parentReference":{"id":"' + FOLDER_ID + '"}}');
            } else {
                res.setStatusCode(200);
                res.setBody('{"id":"X","value":[]}');
            }
            return res;
        }
    }

    @TestSetup
    static void setup() {
        Test.setMock(HttpCalloutMock.class, new GraphMock());
        Document_Master__c master = new Document_Master__c(Name = SpaDocumentChecklist.MASTER_NAME + ' - Individual', Buyer_Type__c = 'Individual');
        insert master;
        insert new List<Document_category__c>{
            new Document_category__c(Name = 'NIC', Document_Master__c = master.Id, Mandatory__c = false, Either_Of_Group__c = 'Identity', Sort_Order__c = 1),
            new Document_category__c(Name = 'Passport', Document_Master__c = master.Id, Mandatory__c = false, Either_Of_Group__c = 'Identity', Sort_Order__c = 2),
            new Document_category__c(Name = 'Offer Form', Document_Master__c = master.Id, Mandatory__c = true, Sort_Order__c = 4),
            new Document_category__c(Name = 'Power of Attorney (if applicable)', Document_Master__c = master.Id, Mandatory__c = false, Sort_Order__c = 3)
        };
        Project__c proj = new Project__c(Name = 'SPA Flow Project', Email__c = 'projects@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
        insert proj;
        Account customer = new Account(Name = 'SPA Flow Customer', Customer_Type__c = 'Individual');
        insert customer;
        insert new Document__c(Name = DocumentCreationHandler.MY_DOCUMENTS, Account__c = customer.Id, Document_Id__c = FOLDER_ID);
        Opportunity o = new Opportunity(Name = OPP_NAME, StageName = 'Negotiation', CloseDate = Date.today().addDays(30),
            Project__c = proj.Id, AccountId = customer.Id);
        insert o;
        insert new Applicant__c(Opportunity__c = o.Id, Account__c = customer.Id, IsPrimary__c = true);
    }

    private static Opportunity opp() {
        return [SELECT Id, StageName, AccountId FROM Opportunity WHERE Name = :OPP_NAME];
    }

    private static Task give(String subject) {
        Task t = new Task(WhatId = opp().Id, Subject = subject, OwnerId = UserInfo.getUserId(), Status = 'Not Started',
            ActivityDate = Date.today());
        insert t;
        return t;
    }

    private static void fileFor(Id accountId, String item) {
        Id folder = [SELECT Id FROM Document__c WHERE Account__c = :accountId AND Name = :DocumentCreationHandler.MY_DOCUMENTS].Id;
        insert new Sub_Document__c(Name = item + '.pdf', Document__c = folder, Item_Id__c = 'ITEM-' + item, Document_Type__c = item);
    }

    @IsTest
    static void theChecklistFollowsTheCustomerTypeAndGatesTheDocuments() {
        Opportunity o = opp();
        List<String> gaps = SpaDocumentChecklist.missing(new Set<Id>{ o.Id }).get(o.Id);
        Assert.areEqual(1, gaps.size());
        Assert.isTrue(gaps[0].contains('NIC or Passport') && gaps[0].contains('Offer Form'), gaps[0]);
        Assert.isFalse(gaps[0].contains('Power of Attorney'), 'optional items are not missing');
        fileFor(o.AccountId, 'Offer Form');

        Id applicantId = [SELECT Id FROM Applicant__c WHERE Opportunity__c = :o.Id ORDER BY IsPrimary__c DESC, CreatedDate ASC LIMIT 1].Id;
        // 1. the check before the browser uploads: file type, size, the applicant's list, the folder
        BookingFormController.DocumentResult target = BookingFormController.prepareApplicantDocument(o.Id, applicantId,
            o.AccountId, 'NIC', 'nic.pdf', 25L * 1024 * 1024);
        Assert.isTrue(target.success, 'prepare: ' + target.message);
        Assert.areEqual([SELECT Id FROM Document__c WHERE Account__c = :o.AccountId AND Name = :DocumentCreationHandler.MY_DOCUMENTS].Id,
            target.folderId, 'the file goes to the customer\'s My Documents');
        Assert.isFalse(BookingFormController.prepareApplicantDocument(o.Id, applicantId, o.AccountId, 'NIC', 'nic.docx', 10).success,
            'images or PDFs only');
        Assert.isFalse(BookingFormController.prepareApplicantDocument(o.Id, applicantId, o.AccountId, 'NIC', 'nic.pdf',
            SharePointService.maxUploadBytes() + 1).success, 'no larger than the SharePoint setting allows');
        // 2. the browser sends it to SharePoint in pieces; saveSubDocument makes its Sub Document
        Sub_Document__c sent = new Sub_Document__c(Name = 'nic.pdf', Document__c = target.folderId, Item_Id__c = 'ITEM-NIC');
        insert sent;
        // 3. recorded against its item
        Test.startTest();
        BookingFormController.DocumentResult uploaded = BookingFormController.recordApplicantDocument(o.Id, applicantId,
            o.AccountId, 'NIC', sent.Id);
        Test.stopTest();
        Assert.isTrue(uploaded.success, uploaded.message);
        // the screen gets the refreshed list: NIC is in, so Passport is no longer needed
        Boolean sawPassport = false;
        for (SpaDocumentChecklist.Item i : uploaded.documents) {
            if (i.name == 'Passport') {
                sawPassport = true;
                Assert.isFalse(i.present);
                Assert.isTrue(i.oneOfMet, 'NIC or Passport: one is enough');
                Assert.areEqual('NIC or Passport', i.oneOfLabel);
            }
        }
        Assert.isTrue(sawPassport);
        Assert.isTrue(SpaDocumentChecklist.missing(new Set<Id>{ o.Id }).get(o.Id).isEmpty(), 'NIC alone meets the identity group');
        List<Sub_Document__c> stored = [SELECT Name, Document_Type__c, Document__r.Name, Document__r.Account__c FROM Sub_Document__c WHERE Item_Id__c = 'ITEM-NIC'];
        Assert.isFalse(stored.isEmpty());
        for (Sub_Document__c f : stored) {
            Assert.areEqual('NIC', f.Document_Type__c, String.valueOf(stored));
        }

        BookingFormController.DocumentResult unknown = BookingFormController.prepareApplicantDocument(o.Id, applicantId,
            o.AccountId, 'Driving Licence', 'dl.pdf', 10);
        Assert.isFalse(unknown.success, 'only items on the list');
        Document__c otherFolder = new Document__c(Name = 'Other Folder', Account__c = o.AccountId, Document_Id__c = 'FOLDER-OTHER');
        insert otherFolder;
        Sub_Document__c elsewhere = new Sub_Document__c(Name = 'other.pdf', Document__c = otherFolder.Id, Item_Id__c = 'ITEM-X');
        insert elsewhere;
        Assert.isFalse(BookingFormController.recordApplicantDocument(o.Id, applicantId, o.AccountId, 'NIC', elsewhere.Id).success,
            'only a file in this customer\'s My Documents');

        fileFor(o.AccountId, 'Passport');
        Assert.isTrue(SpaDocumentChecklist.missing(new Set<Id>{ o.Id }).get(o.Id).isEmpty());

        BookingFormController.BookingFormData form = BookingFormController.getBookingFormData(o.Id);
        Assert.areEqual(4, form.applicants[0].documents.size());

        // Collect Documents closes once nothing mandatory is missing
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_OFFER);
        Task collectTask = give(OpportunitySalesFlow.TASK_COLLECT_DOCS);
        Assert.isTrue(BookingFormController.getBookingFormData(o.Id).documentsOpen, 'documents are collected while the task is open');
        Map<Id, List<String>> left = OpportunitySalesFlow.whatIsStillMissing(new List<Task>{ [SELECT Id, Subject, WhatId, CreatedDate, Decision__c, Decision_Reason__c, Customer_Response__c, Email_Sent_Confirmed__c, Status FROM Task WHERE Id = :collectTask.Id] }, UserInfo.getUserId());
        Assert.isFalse(left.containsKey(collectTask.Id), String.valueOf(left));
    }

    @IsTest
    static void customerServiceReturnsItemsAndCannotApproveWithGaps() {
        Opportunity o = opp();
        fileFor(o.AccountId, 'NIC');
        fileFor(o.AccountId, 'Offer Form');
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_SPA_CREATION);
        Task verify = [SELECT Id FROM Task WHERE WhatId = :o.Id AND Subject = :OpportunitySalesFlow.TASK_VERIFY_DOCS AND IsClosed = false LIMIT 1];
        update new Task(Id = verify.Id, OwnerId = UserInfo.getUserId());

        List<OpportunityTaskActionController.TaskView> views = OpportunityTaskActionController.load(o.Id);
        Boolean sawChecklist = false;
        for (OpportunityTaskActionController.TaskView v : views) {
            sawChecklist = sawChecklist || (v.documents != null && !v.documents.isEmpty());
        }
        Assert.isTrue(sawChecklist, 'CS sees the checklist on the verification step');

        Test.startTest();
        OpportunityTaskActionController.completeVerification(verify.Id, OpportunitySalesFlow.DECISION_REJECTED, 'NIC is blurred',
            new List<String>{ o.AccountId + '|NIC' });
        Test.stopTest();

        Sub_Document__c nic = [SELECT Returned__c, Return_Reason__c FROM Sub_Document__c WHERE Document_Type__c = 'NIC'];
        Assert.isTrue(nic.Returned__c);
        Assert.areEqual('NIC is blurred', nic.Return_Reason__c);
        List<String> gaps = SpaDocumentChecklist.missing(new Set<Id>{ o.Id }).get(o.Id);
        Assert.isTrue(gaps[0].contains('NIC or Passport (returned by CS)'), gaps[0]);
    }

    @IsTest
    static void theSigningIsScheduledMovedAndGatesItsTask() {
        Opportunity o = opp();
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_SPA_CREATION);
        Task schedule = give(OpportunitySalesFlow.TASK_SCHEDULE_SIGN);
        Datetime startAt = Datetime.now().addDays(5);

        try {
            SpaSigningSchedule.schedule(o.Id, Datetime.now().addDays(-1), null, 'Office', null);
            Assert.fail('not in the past');
        } catch (AuraHandledException expected) {
            Assert.isTrue(true);
        }

        Test.startTest();
        OpportunityTaskActionController.completeWithSigning(schedule.Id, startAt, startAt.addHours(1), 'JKP Head Office', 'Bring NIC');
        Test.stopTest();

        Event ev = [SELECT Id, Location, StartDateTime FROM Event WHERE WhatId = :o.Id AND Subject = :SpaSigningSchedule.EVENT_SUBJECT];
        Assert.areEqual('JKP Head Office', ev.Location);
        Assert.areEqual('Completed', [SELECT Status FROM Task WHERE Id = :schedule.Id].Status);
        Assert.areEqual(OpportunitySalesFlow.STAGE_SPA_SIGNING, opp().StageName);

        // Moving it changes the same appointment
        SpaSigningSchedule.schedule(o.Id, startAt.addDays(1), null, 'Site Office', null);
        Assert.areEqual(1, [SELECT COUNT() FROM Event WHERE WhatId = :o.Id AND Subject = :SpaSigningSchedule.EVENT_SUBJECT]);
        Assert.areEqual('Site Office', [SELECT Location FROM Event WHERE Id = :ev.Id].Location);
        SpaSigningSchedule.Signing s = SpaSigningSchedule.getSigning(o.Id);
        Assert.areEqual(ev.Id, s.eventId);
        Assert.areEqual(4, s.invitees.size());
    }

    @IsTest
    static void thePortalEmailRaisesARetryWhenItCannotGo() {
        Opportunity o = opp();
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_TRANCHE);
        Test.startTest();
        CustomerPortalAccessEmail.send(new Set<Id>{ o.Id });
        Test.stopTest();
        List<Task> retry = [SELECT Description FROM Task WHERE WhatId = :o.Id AND Subject = :OpportunitySalesFlow.TASK_PORTAL_EMAIL];
        Assert.areEqual(1, retry.size(), 'no contact: CS is asked to put it right and resend');
        Assert.isTrue(retry[0].Description.contains('not sent'), retry[0].Description);
    }

    @IsTest
    static void aCustomerWithoutALoginGetsOneBeforeTheAccessEmail() {
        Opportunity o = opp();
        Contact c = new Contact(FirstName = 'Portal', LastName = 'Buyer', AccountId = o.AccountId,
            Email = 'portal.buyer.' + String.valueOf(Crypto.getRandomInteger()).replace('-', '') + '@example.com');
        insert c;
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_TRANCHE);
        Test.startTest();
        CustomerPortalAccessEmail.send(new Set<Id>{ o.Id });
        Assert.areEqual(1, [SELECT COUNT() FROM AsyncApexJob WHERE ApexClass.Name = 'CustomerPortalUserSetup'],
            'the login is made in a queued job, not beside the stage change');
        Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :o.Id AND Subject = :OpportunitySalesFlow.TASK_PORTAL_EMAIL],
            'nothing for CS while the login is being made');
        Test.stopTest();

        List<User> logins = [SELECT Username, Email, Profile.Name, IsActive FROM User WHERE ContactId = :c.Id];
        Map<Id, String> problems = CustomerPortalUserSetup.lastProblems;
        if (logins.isEmpty()) {
            // e.g. the account owner has no role: the reason goes to CS with the retry task
            Assert.isTrue(problems.containsKey(o.Id), 'a login that could not be made says why');
        } else {
            Assert.areEqual(CustomerPortalUserSetup.PROFILE_NAME, logins[0].Profile.Name);
            Assert.isTrue(logins[0].Username.startsWith(c.Email.toLowerCase()), logins[0].Username);
            Assert.isTrue(logins[0].IsActive);
        }
        // the second job: the email (or the retry task with the reason)
        CustomerPortalAccessEmail.send(new Set<Id>{ o.Id }, problems, false);
        List<Task> retry = [SELECT Description FROM Task WHERE WhatId = :o.Id AND Subject = :OpportunitySalesFlow.TASK_PORTAL_EMAIL];
        if (logins.isEmpty()) {
            Assert.areEqual(1, retry.size());
            Assert.isTrue(retry[0].Description.contains(problems.get(o.Id)), retry[0].Description);
        }
    }

    @IsTest
    static void paymentsOfOtherChargesDoNotReleaseTheSigning() {
        Opportunity o = opp();
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_SPA_CREATION);
        Task confirm = give(OpportunitySalesFlow.TASK_PAYMENT_CONF);
        List<SAP_Receipt__c> others = new List<SAP_Receipt__c>();
        for (Schema.PicklistEntry type : SAP_Receipt__c.Transaction_type__c.getDescribe().getPicklistValues()) {
            String charge = type.getValue();
            if (charge == 'DEPOSIT' || charge == 'REFUND') {
                continue;
            }
            others.add(new SAP_Receipt__c(Name = 'SAP-' + charge, Opportunity__c = o.Id, Amount__c = 4000,
                Document_Type__c = 'DZ', Transaction_type__c = charge));
        }
        insert others;
        Test.startTest();
        OpportunitySalesFlow.FINANCE_BYPASS_FOR_TEST = true;
        update new Task(Id = confirm.Id, Status = 'Completed');
        Test.stopTest();
        Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :o.Id AND Subject = :OpportunitySalesFlow.TASK_SCHEDULE_SIGN],
            'only a DEPOSIT payment is the 1st tranche');
    }

    @IsTest
    static void theSigningTaskWaitsForBothFinanceAndSap() {
        Opportunity o = opp();
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_SPA_CREATION);
        // The SAP line lands first (an invoice does not count) ...
        insert new SAP_Receipt__c(Name = 'INV-1', Opportunity__c = o.Id, Amount__c = 10, Document_Type__c = 'DR');
        Task confirm = give(OpportunitySalesFlow.TASK_PAYMENT_CONF);
        insert new SAP_Receipt__c(Name = 'SAP-1', Opportunity__c = o.Id, Amount__c = 4000, Document_Type__c = 'DZ',
            Transaction_type__c = 'DEPOSIT');
        Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :o.Id AND Subject = :OpportunitySalesFlow.TASK_SCHEDULE_SIGN],
            'not before Finance confirms');
        // ... then Finance confirms: the signing is raised now
        Test.startTest();
        OpportunitySalesFlow.FINANCE_BYPASS_FOR_TEST = true;
        update new Task(Id = confirm.Id, Status = 'Completed');
        Test.stopTest();
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :o.Id AND Subject = :OpportunitySalesFlow.TASK_SCHEDULE_SIGN]);
    }
}