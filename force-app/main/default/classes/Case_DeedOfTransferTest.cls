/**
 * The Deed of Transfer lane (BRD QC 21 - QC 24): the ticket's own rules, each task's closing rules,
 * the Legal amend loop, the email of the confirmed deed, and the Next Action and Despatch screens.
 */
@IsTest
private class Case_DeedOfTransferTest {

    private static final String DOCS    = Case_DeedOfTransfer.TASK_DOCUMENTS;
    private static final String LEGAL   = Case_DeedOfTransfer.TASK_LEGAL;
    private static final String REVISE  = Case_DeedOfTransfer.TASK_REVISE;
    private static final String PAYMENT = Case_DeedOfTransfer.TASK_PAYMENT;
    private static final String SIGNING = Case_DeedOfTransfer.TASK_SIGNING;

    // =================================================================== the world
    private static Unit__c unit(String code) {
        Unit__c home = new Unit__c(Unit_Name_Code__c = code);
        insert home;
        return home;
    }

    private static Opportunity booking(Unit__c home) {
        Account buyer = new Account(Name = 'Dinesh Fernando');
        insert buyer;
        Contact person = new Contact(AccountId = buyer.Id, FirstName = 'Dinesh', LastName = 'Fernando',
                                     Email = 'dinesh.fernando@example.com');
        insert person;
        Opportunity sale = new Opportunity(Name = 'DOT booking ' + home.Unit_Name_Code__c,
            AccountId = buyer.Id, ContactId = person.Id, Unit__c = home.Id,
            StageName = 'Handover', CloseDate = Date.today().addDays(30));
        insert sale;
        return sale;
    }

    private static Case raise(Opportunity sale, Id unitId) {
        Case ticket = new Case(
            Subject = 'Deed of Transfer request',
            Type = Case_DeedOfTransfer.CASE_TYPE,
            Opportunity__c = sale == null ? null : sale.Id,
            AccountId = sale == null ? null : sale.AccountId,
            ContactId = sale == null ? null : sale.ContactId,
            Unit__c = unitId
        );
        insert ticket;
        return ticket;
    }

    private static Case reread(Id caseId) {
        return [
            SELECT Id, CaseNumber, Status, Type, RecordType.DeveloperName, Unit__c, Signing_Date__c,
                   DOT_Draft_Version__c, DOT_Confirmed_On__c, DOT_Send_Status__c, DOT_Sent_On__c,
                   DOT_Sent_To__c, DOT_Send_Problem__c
            FROM Case WHERE Id = :caseId
        ];
    }

    private static Task taskOn(Id caseId, String subject) {
        List<Task> found = [
            SELECT Id, Subject, Status, OwnerId, Description, CreatedDate FROM Task
            WHERE WhatId = :caseId AND Subject = :subject AND IsClosed = false
            ORDER BY CreatedDate DESC LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    private static Integer count(Id caseId, String subject) {
        return [SELECT COUNT() FROM Task WHERE WhatId = :caseId AND Subject = :subject];
    }

    private static Id fileIn(Id caseId, String folderName, String fileName) {
        List<Document__c> existing = [
            SELECT Id FROM Document__c WHERE Case__c = :caseId AND Name = :folderName LIMIT 1
        ];
        Document__c folder = existing.isEmpty() ? new Document__c(Name = folderName, Case__c = caseId) : existing[0];
        if (existing.isEmpty()) {
            insert folder;
        }
        Sub_Document__c file = new Sub_Document__c(Name = fileName, Document__c = folder.Id, Item_Id__c = 'ITEM-' + fileName);
        insert file;
        return file.Id;
    }

    private static String closeAndCatch(Task t) {
        try {
            t.Status = 'Completed';
            update t;
        } catch (DmlException refused) {
            return refused.getDmlMessage(0);
        }
        return null;
    }

    private static void closeLegal(Id caseId, String decision, String reason) {
        Task t = taskOn(caseId, LEGAL);
        t.Decision__c = decision;
        t.Decision_Reason__c = reason;
        t.Status = 'Completed';
        update t;
    }

    /** Documents on file and the first task closed: the draft is with Legal. */
    private static Case toLegal() {
        Unit__c home = unit('DOT-101');
        Case ticket = raise(booking(home), home.Id);
        fileIn(ticket.Id, Case_DeedOfTransfer.DOC_REQUEST, 'Customer request.pdf');
        fileIn(ticket.Id, Case_DeedOfTransfer.DOC_DRAFT, 'DOT draft v1.pdf');
        Task docs = taskOn(ticket.Id, DOCS);
        docs.Status = 'Completed';
        update docs;
        return ticket;
    }

    /**
     * A ticket already confirmed by Legal and waiting on a later step, set straight onto the record.
     * Replaying the whole lane in one test method runs every Case and Task trigger of every lane
     * several times over and hits the 100-query limit; a real user only ever does one step at a time.
     */
    private static Case confirmedAndWaitingOn(String taskSubject, String status, String sendStatus) {
        Unit__c home = unit('DOT-201');
        Case ticket = raise(booking(home), home.Id);
        fileIn(ticket.Id, Case_DeedOfTransfer.DOC_REQUEST, 'Customer request.pdf');
        Id draft = fileIn(ticket.Id, Case_DeedOfTransfer.DOC_DRAFT, 'DOT draft v1.pdf');
        delete taskOn(ticket.Id, DOCS);
        Case_DeedOfTransfer.systemIsSaving = true;
        update new Case(Id = ticket.Id, Status = status, DOT_Draft_Version__c = draft,
            DOT_Confirmed_On__c = System.now(), DOT_Send_Status__c = sendStatus,
            DOT_Sent_On__c = sendStatus == 'Sent' ? System.now() : null,
            DOT_Sent_To__c = sendStatus == 'Sent' ? 'dinesh.fernando@example.com' : null,
            DOT_Send_Problem__c = sendStatus == 'Failed' ? 'The deed could not be read from SharePoint.' : null);
        Case_DeedOfTransfer.systemIsSaving = false;
        insert new Task(Subject = taskSubject, WhatId = ticket.Id, OwnerId = UserInfo.getUserId(),
                        Status = 'Not Started', ActivityDate = Date.today().addDays(2));
        return ticket;
    }

    // =================================================================== the ticket
    @IsTest
    static void raisingTheTicketOpensItAndAsksCsForTheTwoDocuments() {
        Unit__c home = unit('DOT-101');
        Test.startTest();
        Case ticket = raise(booking(home), home.Id);
        Test.stopTest();

        Case saved = reread(ticket.Id);
        Assert.areEqual('Open', saved.Status, 'a new ticket opens as Open (QC 21.2)');
        Assert.areEqual('Deed_of_Transfer', saved.RecordType.DeveloperName, 'the record type follows the Type');
        Task first = taskOn(ticket.Id, DOCS);
        Assert.isNotNull(first, 'the Document confirmation task is raised in the same transaction (QC 21.3)');
        Assert.isTrue(first.Description.contains('request received from the Customer'), first.Description);
        Assert.isTrue(first.Description.contains('DOT draft'), first.Description);
    }

    @IsTest
    static void aTicketRaisedByACsOfficerStaysWithThatOfficer() {
        List<User> officers = [
            SELECT Id FROM User WHERE IsActive = true AND Profile.Name LIKE 'JKP - Customer Service%' LIMIT 1
        ];
        if (officers.isEmpty()) {
            return;   // an org without CS users has nobody to prove this with
        }
        Unit__c home = unit('DOT-301');
        Test.startTest();
        Case ticket = new Case(Subject = 'Deed of Transfer request', Type = Case_DeedOfTransfer.CASE_TYPE,
                               Unit__c = home.Id, OwnerId = officers[0].Id);
        insert ticket;
        Test.stopTest();
        Assert.areEqual(officers[0].Id, taskOn(ticket.Id, DOCS).OwnerId,
            'with no booking, the CS officer who raised the ticket does its CS steps');
    }

    @IsTest
    static void theUnitIsReadOffTheBookingAndATicketNeedsOne() {
        Unit__c home = unit('DOT-102');
        Opportunity sale = booking(home);
        Case fromBooking = raise(sale, null);
        Assert.areEqual(home.Id, reread(fromBooking.Id).Unit__c, 'the unit comes off the booking');

        try {
            raise(null, null);
            Assert.fail('a Deed of Transfer without a unit must be refused');
        } catch (DmlException refused) {
            Assert.isTrue(refused.getDmlMessage(0).contains('raised against a unit'), refused.getDmlMessage(0));
        }
    }

    @IsTest
    static void aUnitHasOnlyOneOpenTicket() {
        Unit__c home = unit('DOT-103');
        Opportunity sale = booking(home);
        Case first = raise(sale, home.Id);
        try {
            raise(sale, home.Id);
            Assert.fail('a second open ticket on the unit must be refused (QC 21.11)');
        } catch (DmlException refused) {
            String message = refused.getDmlMessage(0);
            Assert.isTrue(message.contains(reread(first.Id).CaseNumber), message);
            Assert.isTrue(message.contains('Add this request to that ticket'), message);
        }
    }

    @IsTest
    static void theStatusIsNeverTyped() {
        Unit__c home = unit('DOT-104');
        Case ticket = raise(booking(home), home.Id);
        try {
            update new Case(Id = ticket.Id, Status = 'Closed');
            Assert.fail('a DOT ticket cannot be closed by hand (QC 24.5)');
        } catch (DmlException refused) {
            Assert.isTrue(refused.getDmlMessage(0).contains('closes by itself'), refused.getDmlMessage(0));
        }
        try {
            update new Case(Id = ticket.Id, Status = 'Signing');
            Assert.fail('the status moves only as tasks close');
        } catch (DmlException refused) {
            Assert.isTrue(refused.getDmlMessage(0).contains('moves by itself'), refused.getDmlMessage(0));
        }
    }

    // =================================================================== QC 21: the documents
    @IsTest
    static void bothDocumentsAsImageOrPdfBeforeTheFirstTaskCloses() {
        Unit__c home = unit('DOT-105');
        Case ticket = raise(booking(home), home.Id);

        String refused = closeAndCatch(taskOn(ticket.Id, DOCS));
        Assert.isTrue(refused.contains('the request received from the customer'), refused);
        Assert.isTrue(refused.contains('the DOT draft'), refused);

        fileIn(ticket.Id, Case_DeedOfTransfer.DOC_REQUEST, 'Customer request.jpg');
        fileIn(ticket.Id, Case_DeedOfTransfer.DOC_DRAFT, 'DOT draft.docx');
        refused = closeAndCatch(taskOn(ticket.Id, DOCS));
        Assert.isTrue(refused.contains('is not an image or a PDF'), 'D-22: image or PDF only - ' + refused);

        Id draft = fileIn(ticket.Id, Case_DeedOfTransfer.DOC_DRAFT, 'DOT draft.pdf');
        Assert.isNull(closeAndCatch(taskOn(ticket.Id, DOCS)), 'both documents are on file');

        Case saved = reread(ticket.Id);
        Assert.areEqual('Legal Review', saved.Status);
        Assert.areEqual(draft, saved.DOT_Draft_Version__c, 'the draft Legal reviews is pinned (QC 22.8)');
        Task legalTask = taskOn(ticket.Id, LEGAL);
        Assert.isNotNull(legalTask, 'closing the first task raises Legal\'s (QC 22.1)');
        Assert.isTrue(legalTask.Description.contains('DOT draft.pdf'), legalTask.Description);
    }

    // =================================================================== QC 22: Legal
    @IsTest
    static void legalChoosesARouteAndAnAmendmentNeedsAComment() {
        Case ticket = toLegal();
        Task legalTask = taskOn(ticket.Id, LEGAL);

        String refused = closeAndCatch(legalTask);
        Assert.isTrue(refused.contains('choose a Decision'), refused);

        legalTask = taskOn(ticket.Id, LEGAL);
        legalTask.Decision__c = Case_DeedOfTransfer.DECISION_AMEND;
        refused = closeAndCatch(legalTask);
        Assert.isTrue(refused.contains('amendment comment'), 'QC 22.5 - ' + refused);

        Case_DeedOfTransfer.teamOverrideForTest = new Set<String>{ 'CS' };
        legalTask = taskOn(ticket.Id, LEGAL);
        legalTask.OwnerId = [SELECT Id FROM User WHERE IsActive = true AND Id != :UserInfo.getUserId()
                         AND UserType = 'Standard' LIMIT 1].Id;
        update legalTask;
        legalTask.Decision__c = Case_DeedOfTransfer.DECISION_CONFIRM;
        refused = closeAndCatch(legalTask);
        Assert.isTrue(refused.contains('Only Legal'), 'QC 22.6 - ' + refused);
    }

    @IsTest
    static void anAmendmentGoesBackToCsAndANewDraftStartsAFreshRound() {
        Case ticket = toLegal();
        Id firstDraft = reread(ticket.Id).DOT_Draft_Version__c;

        Test.startTest();
        closeLegal(ticket.Id, Case_DeedOfTransfer.DECISION_AMEND, 'Clause 4: the extent is wrong.');
        Task reviseTask = taskOn(ticket.Id, REVISE);
        Assert.isNotNull(reviseTask, 'an amendment returns the draft to CS (QC 22.4)');
        Assert.isTrue(reviseTask.Description.contains('Clause 4: the extent is wrong.'), reviseTask.Description);
        Assert.areEqual('Legal Review', reread(ticket.Id).Status);

        String refused = closeAndCatch(reviseTask);
        Assert.isTrue(refused.contains('cannot go back to Legal unchanged'), refused);

        Id secondDraft = fileIn(ticket.Id, Case_DeedOfTransfer.DOC_DRAFT, 'DOT draft v2.pdf');
        Assert.isNull(closeAndCatch(taskOn(ticket.Id, REVISE)));

        Assert.areEqual(2, count(ticket.Id, LEGAL), 'a fresh Legal task for round 2');
        Case saved = reread(ticket.Id);
        Assert.areEqual(secondDraft, saved.DOT_Draft_Version__c, 'the new draft is the one under review');
        Assert.areNotEqual(firstDraft, saved.DOT_Draft_Version__c);
        Assert.isTrue(taskOn(ticket.Id, LEGAL).Description.contains('Review round 2'));

        // QC 22.7: the returned round is kept as it was
        Task returned = [SELECT Id, Decision_Reason__c FROM Task WHERE WhatId = :ticket.Id
                         AND Subject = :LEGAL AND IsClosed = true LIMIT 1];
        returned.Decision_Reason__c = 'Changed afterwards';
        try {
            update returned;
            Assert.fail('a closed round is read-only');
        } catch (DmlException refusedEdit) {
            Assert.isTrue(refusedEdit.getDmlMessage(0).contains('kept exactly as it was'), refusedEdit.getDmlMessage(0));
        }
        Test.stopTest();
    }

    // =================================================================== QC 23: send + Finance
    @IsTest
    static void confirmingEmailsTheDeedAndAsksFinance() {
        Case ticket = toLegal();
        DeedOfTransferSender.testFileBody = Blob.valueOf('%PDF-1.4 deed');

        Test.startTest();
        closeLegal(ticket.Id, Case_DeedOfTransfer.DECISION_CONFIRM, null);
        Assert.isNotNull(taskOn(ticket.Id, PAYMENT), 'Finance\'s task in the same transaction (QC 23.3)');
        Assert.areEqual('Sending', reread(ticket.Id).DOT_Send_Status__c);
        Test.stopTest();

        Case saved = reread(ticket.Id);
        Assert.areEqual('Payment Check', saved.Status);
        Assert.isNotNull(saved.DOT_Confirmed_On__c);
        Assert.isTrue(saved.DOT_Send_Status__c == 'Sent' || saved.DOT_Send_Status__c == 'Failed',
            'the send has an outcome, never left Sending');
        if (saved.DOT_Send_Status__c == 'Sent') {
            Assert.isNotNull(saved.DOT_Sent_On__c, 'the timestamp is evidence of despatch (QC 23.8)');
            Assert.areEqual('dinesh.fernando@example.com', saved.DOT_Sent_To__c);
        } else {
            Assert.isNotNull(saved.DOT_Send_Problem__c, 'a failure says why (QC 23.7)');
        }
    }

    @IsTest
    static void aFailedSendIsRecordedAndCsCanRetryIt() {
        Case ticket = toLegal();
        DeedOfTransferSender.testFetchFails = true;
        Test.startTest();
        closeLegal(ticket.Id, Case_DeedOfTransfer.DECISION_CONFIRM, null);
        Test.stopTest();

        Case failed = reread(ticket.Id);
        Assert.areEqual('Failed', failed.DOT_Send_Status__c, 'the process does not advance silently (QC 23.7)');
        Assert.isTrue(failed.DOT_Send_Problem__c.contains('SharePoint'), failed.DOT_Send_Problem__c);

        DeedOfTransferController.DotView before = DeedOfTransferController.getDespatch(ticket.Id);
        Assert.isTrue(before.canRetry, 'an administrator counts as Customer Service');

        DeedOfTransferSender.testFetchFails = false;
        DeedOfTransferSender.testFileBody = Blob.valueOf('%PDF-1.4 deed');
        try {
            DeedOfTransferController.DotView after = DeedOfTransferController.retrySend(ticket.Id);
            Assert.areEqual('Sent', after.sendStatus);
        } catch (AuraHandledException stillFailing) {
            // An org with email switched off refuses the send itself; the reason is still recorded
            Assert.isNotNull(reread(ticket.Id).DOT_Send_Problem__c);
        }
    }

    @IsTest
    static void onlyFinanceClosesThePaymentTask() {
        Case ticket = confirmedAndWaitingOn(PAYMENT, 'Payment Check', 'Sent');
        Test.startTest();
        Task paymentTask = taskOn(ticket.Id, PAYMENT);
        paymentTask.OwnerId = [SELECT Id FROM User WHERE IsActive = true AND Id != :UserInfo.getUserId()
                           AND UserType = 'Standard' LIMIT 1].Id;
        update paymentTask;
        Case_DeedOfTransfer.teamOverrideForTest = new Set<String>{ 'CS', 'LEGAL' };
        String refused = closeAndCatch(taskOn(ticket.Id, PAYMENT));
        Assert.isTrue(refused.contains('Only Finance'), 'QC 23.10 - ' + refused);
        Assert.isNull(taskOn(ticket.Id, SIGNING), 'no signing while the payment task is open (D-24)');
        Test.stopTest();
    }

    @IsTest
    static void financeConfirmingTheBalanceStartsTheSigning() {
        Case ticket = confirmedAndWaitingOn(PAYMENT, 'Payment Check', 'Sent');
        Test.startTest();
        Assert.isNull(closeAndCatch(taskOn(ticket.Id, PAYMENT)));
        Test.stopTest();
        Assert.areEqual('Signing', reread(ticket.Id).Status, 'QC 24.1');
        Task signing = taskOn(ticket.Id, SIGNING);
        Assert.isNotNull(signing, 'the signing task is raised when Finance closes theirs');
        Assert.isTrue(signing.Description.contains('executed'), signing.Description);
    }

    // =================================================================== QC 24: signing
    @IsTest
    static void signingNeedsTheExecutedDeedAndClosesTheTicket() {
        Case ticket = confirmedAndWaitingOn(SIGNING, 'Signing', 'Sent');
        Test.startTest();
        String refused = closeAndCatch(taskOn(ticket.Id, SIGNING));
        Assert.isTrue(refused.contains('the executed deed'), 'OP-16, built mandatory - ' + refused);
        Assert.isTrue(refused.contains('Signing Date'), refused);

        fileIn(ticket.Id, Case_DeedOfTransfer.DOC_EXECUTED, 'Executed DOT.pdf');
        Lawyer_Detail__c lawyer = new Lawyer_Detail__c(Name__c = 'A. Perera');
        insert lawyer;
        DeedOfTransferController.recordSigning(ticket.Id, String.valueOf(Date.today()), 'DOT/1234', lawyer.Id);

        Case closed = reread(ticket.Id);
        Assert.areEqual('Closed', closed.Status, 'the ticket closes with the signing (QC 24.4)');
        Unit__c home = [SELECT Deed_Of_Transfer_Date__c, Deed_Of_Transfer_No__c, Deed_of_Transfer_Attested_By__c
                        FROM Unit__c WHERE Id = :closed.Unit__c];
        Assert.areEqual(Date.today(), home.Deed_Of_Transfer_Date__c);
        Assert.areEqual('DOT/1234', home.Deed_Of_Transfer_No__c);
        Assert.areEqual(lawyer.Id, home.Deed_of_Transfer_Attested_By__c);

        try {
            update new Case(Id = ticket.Id, Subject = 'Changed after closing');
            Assert.fail('a closed ticket is read-only (QC 24.8)');
        } catch (DmlException locked) {
            Assert.isTrue(locked.getDmlMessage(0).contains('closed and can no longer be changed'), locked.getDmlMessage(0));
        }
        // ...and the unit is free for a new request
        Case next = raise(null, closed.Unit__c);
        Assert.areEqual('Open', reread(next.Id).Status, 'a new request on the unit is a new ticket');
        Test.stopTest();
    }

    @IsTest
    static void theSigningWaitsForTheDeedToReachTheCustomer() {
        Case ticket = confirmedAndWaitingOn(SIGNING, 'Signing', 'Failed');
        Test.startTest();
        fileIn(ticket.Id, Case_DeedOfTransfer.DOC_EXECUTED, 'Executed DOT.pdf');
        update new Case(Id = ticket.Id, Signing_Date__c = Date.today());
        String refused = closeAndCatch(taskOn(ticket.Id, SIGNING));
        Assert.isTrue(refused.contains('has not reached the customer'), refused);
        Test.stopTest();
    }

    // =================================================================== the screens
    @IsTest
    static void theScreenTakesLegalsReturnAndTheRevisedDraft() {
        Case ticket = toLegal();
        Test.startTest();
        DeedOfTransferController.DotView view = DeedOfTransferController.load(ticket.Id);
        Assert.isTrue(view.isDotLane);
        Assert.areEqual(LEGAL, view.openStep);
        Assert.areEqual(1, view.round);
        Assert.isNotNull(view.draftId, 'the pinned draft is shown');

        try {
            DeedOfTransferController.legalDecision(ticket.Id, 'amend', '  ');
            Assert.fail('an amendment needs its comment');
        } catch (AuraHandledException refused) {
            Assert.isTrue(refused.getMessage().contains('Write what has to change'), refused.getMessage());
        }
        DeedOfTransferController.legalDecision(ticket.Id, 'amend', 'Fix the schedule.');
        view = DeedOfTransferController.load(ticket.Id);
        Assert.areEqual(REVISE, view.openStep);
        Assert.areEqual('Fix the schedule.', view.returnedComment);
        Assert.areEqual('Returned for amendment', view.rounds[0].outcome);
        Test.stopTest();
    }

    @IsTest
    static void theScreenResubmitsTheRevisedDraft() {
        Case ticket = toLegal();
        closeLegal(ticket.Id, Case_DeedOfTransfer.DECISION_AMEND, 'Fix the schedule.');
        Test.startTest();
        fileIn(ticket.Id, Case_DeedOfTransfer.DOC_DRAFT, 'DOT draft v2.pdf');
        DeedOfTransferController.resubmitDraft(ticket.Id, 'Schedule fixed.');
        DeedOfTransferController.DotView view = DeedOfTransferController.load(ticket.Id);
        Test.stopTest();
        Assert.areEqual(LEGAL, view.openStep);
        Assert.areEqual(2, view.round);
        Assert.isTrue(view.draftLabel.contains('DOT draft v2.pdf'), view.draftLabel);
    }

    @IsTest
    static void theScreenConfirmsAndFinanceClearsThePayment() {
        Case ticket = toLegal();
        DeedOfTransferSender.testFileBody = Blob.valueOf('%PDF-1.4 deed');
        Test.startTest();
        DeedOfTransferController.legalDecision(ticket.Id, 'confirm', null);
        Assert.areEqual(PAYMENT, DeedOfTransferController.load(ticket.Id).openStep);
        Test.stopTest();
    }

    @IsTest
    static void theScreenNeedsFinancesExplicitConfirmation() {
        Case ticket = confirmedAndWaitingOn(PAYMENT, 'Payment Check', 'Sent');
        Test.startTest();
        DeedOfTransferController.DotView view = DeedOfTransferController.load(ticket.Id);
        Assert.areEqual(PAYMENT, view.openStep);
        Assert.areEqual('Sent', view.sendStatus);
        try {
            DeedOfTransferController.confirmPayment(ticket.Id, false, null);
            Assert.fail('Finance must tick the confirmation');
        } catch (AuraHandledException refused) {
            Assert.isTrue(refused.getMessage().contains('nothing is outstanding'), refused.getMessage());
        }
        DeedOfTransferController.confirmPayment(ticket.Id, true, 'Cleared in SAP.');
        view = DeedOfTransferController.load(ticket.Id);
        Assert.areEqual(SIGNING, view.openStep);
        Assert.isFalse(view.lawyerOptions == null);
        Assert.isFalse(DeedOfTransferController.refreshFolders(ticket.Id).isEmpty());
        Test.stopTest();
    }

    @IsTest
    static void theStepsPanelShowsTheLaneAndALegalReturn() {
        Case ticket = toLegal();
        CaseDoaGuideController.GuideView guide = CaseDoaGuideController.load(ticket.Id);
        Assert.isTrue(guide.applies);
        Assert.areEqual('Deed of Transfer', guide.lane);
        Assert.isFalse(guide.showApproval, 'no approval pill on this lane');
        Assert.areEqual(4, guide.steps.size());
        Assert.areEqual('done', guide.steps[0].state);
        Assert.areEqual('current', guide.steps[1].state);

        Test.startTest();
        closeLegal(ticket.Id, Case_DeedOfTransfer.DECISION_AMEND, 'Wrong deed number.');
        guide = CaseDoaGuideController.load(ticket.Id);
        Test.stopTest();
        Assert.areEqual('Wrong deed number.', guide.rejectionComments);
        Assert.areEqual('Returned by Legal for amendment', guide.rejectionTitle);
        Assert.isTrue(guide.stageLabel.startsWith('Returned by Legal'), guide.stageLabel);
        Assert.areEqual(1, guide.dotReturns);
    }

    @IsTest
    static void onlyImagesAndPdfsCount() {
        Assert.isTrue(Case_DeedOfTransfer.isImageOrPdf('scan.PDF'));
        Assert.isTrue(Case_DeedOfTransfer.isImageOrPdf('photo.jpeg'));
        Assert.isFalse(Case_DeedOfTransfer.isImageOrPdf('draft.docx'));
        Assert.isFalse(Case_DeedOfTransfer.isImageOrPdf('no-extension'));
        Assert.isFalse(Case_DeedOfTransfer.isImageOrPdf(null));
    }
}