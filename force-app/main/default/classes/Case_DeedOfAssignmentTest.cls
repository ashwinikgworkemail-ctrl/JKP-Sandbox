/**
 * The Deed of Assignment flow, both settlement branches.
 *
 * The real flow raises an approval that emails the Financial Controller and the CFO, and assigns
 * tasks to Legal and Finance. None of that may happen while somebody is checking the build, so the
 * branches are proved here instead of by clicking through the sandbox.
 */
@IsTest
private class Case_DeedOfAssignmentTest {

    private static final String VERIFY = Case_DeedOfAssignment.TASK_VERIFY_DOCS;
    private static final String PROOF = Case_DeedOfAssignment.TASK_PAYMENT_PROOF;
    private static final String CONFIRM = Case_DeedOfAssignment.TASK_CONFIRM_PAYMENT_PRE;
    private static final String LEGAL = Case_DeedOfAssignment.TASK_LEGAL_AMEND;
    private static final String SIGNING = Case_DeedOfAssignment.TASK_SIGNING;

    /**
     * A checklist for the test to work against. Document Masters are custom records, so a test
     * transaction starts with none at all - without this the mandatory-document rule has nothing
     * to be missing from and would appear to pass whatever the code did.
     */
    private static void giveTheOrgAChecklist() {
        Document_Master__c master = new Document_Master__c(
            Name = 'Deed of Assignment - Individual',
            Case_Type__c = 'Deed of Assignment',
            Buyer_Type__c = 'Individual'
        );
        insert master;
        insert new List<Document_category__c>{
            new Document_category__c(Name = 'DOA Request Letter', Document_Master__c = master.Id,
                                     Mandatory__c = true, Sort_Order__c = 1),
            new Document_category__c(Name = 'National Identity Card', Document_Master__c = master.Id,
                                     Mandatory__c = true, Sort_Order__c = 2),
            new Document_category__c(Name = 'Payment Proof', Document_Master__c = master.Id,
                                     Mandatory__c = false, Sort_Order__c = 3),
            new Document_category__c(Name = 'Confirmed DOA', Document_Master__c = master.Id,
                                     Mandatory__c = false, Sort_Order__c = 4),
            new Document_category__c(Name = 'Signed DOA', Document_Master__c = master.Id,
                                     Mandatory__c = false, Sort_Order__c = 5)
        };
    }

    private static Case raise(String settlement) {
        giveTheOrgAChecklist();
        Case record = new Case(
            Subject = 'DOA ' + settlement,
            Type = 'Deed of Assignment',
            Status = 'New',
            Amount_Settlement_Type__c = settlement,
            New_Buyer_Name__c = 'Nimal Perera',
            New_Buyer_Email__c = 'nimal@example.com',
            New_Buyer_Phone__c = '0712345678'
        );
        insert record;
        return record;
    }

    private static Task taskOn(Id caseId, String subject) {
        List<Task> found = [
            SELECT Id, Subject, Status, OwnerId FROM Task
            WHERE WhatId = :caseId AND Subject = :subject AND IsClosed = false
            ORDER BY CreatedDate DESC LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    // "Completed" is the only Task status this org flags as closed, and so the only one a person
    // can pick to finish a task. Closing them any other way would not test what really happens.
    private static void close(Task record) {
        record.Status = 'Completed';
        update record;
    }

    private static Set<String> openSubjects(Id caseId) {
        Set<String> subjects = new Set<String>();
        for (Task t : [SELECT Subject FROM Task WHERE WhatId = :caseId AND IsClosed = false]) {
            subjects.add(t.Subject);
        }
        return subjects;
    }

    @IsTest
    static void beforeDoaAsksFinanceToConfirmThePayment() {
        Case record = raise('Before DOA');

        Test.startTest();
        for (Document_Category__c category : mandatoryFor(record.Id)) {
            fileIn(record.Id, category.Name);
        }
        close(taskOn(record.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(taskOn(record.Id, CONFIRM),
            'Settling before the deed should put the payment to Finance to confirm.');
        Assert.isNull(taskOn(record.Id, PROOF),
            'There is nothing to promise when the money is already settled.');
    }

    @IsTest
    static void onDateDoaAsksCustomerServiceForTheCustomersPromise() {
        Case record = raise('On Date DOA');

        Test.startTest();
        for (Document_Category__c category : mandatoryFor(record.Id)) {
            fileIn(record.Id, category.Name);
        }
        close(taskOn(record.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(taskOn(record.Id, PROOF),
            'Settling on the day should ask CS for the customer\'s written confirmation first.');
        Assert.isNull(taskOn(record.Id, CONFIRM),
            'Finance has nothing to confirm until the day arrives.');
    }

    @IsTest
    static void theCustomersPromiseCannotBeClosedWithoutTheProof() {
        Case record = raise('On Date DOA');
        for (Document_Category__c category : mandatoryFor(record.Id)) {
            fileIn(record.Id, category.Name);
        }
        close(taskOn(record.Id, VERIFY));
        Task proof = taskOn(record.Id, PROOF);

        Test.startTest();
        String error;
        try {
            close(proof);
        } catch (DmlException e) {
            error = e.getDmlMessage(0);
        }
        Test.stopTest();

        Assert.isNotNull(error, 'The task should refuse to close with the Payment Proof folder empty.');
        Assert.isTrue(error.contains('Payment Proof'), 'The message should name the folder: ' + error);
    }

    @IsTest
    static void theCustomersPromiseClosesOnceTheProofIsFiled() {
        Case record = raise('On Date DOA');
        for (Document_Category__c category : mandatoryFor(record.Id)) {
            fileIn(record.Id, category.Name);
        }
        close(taskOn(record.Id, VERIFY));
        fileIn(record.Id, 'Payment Proof');

        Test.startTest();
        close(taskOn(record.Id, PROOF));
        Test.stopTest();

        Assert.isNull(taskOn(record.Id, PROOF), 'The proof task should now be closed.');

        // And the approval really goes out, to the people the roles resolved to - not to anyone
        // named in the approval process.
        Case afterwards = [
            SELECT Finance_Approver__c, CFO_Approver__c FROM Case WHERE Id = :record.Id
        ];
        DoaApprovers.Pair expected = DoaApprovers.resolve();
        Assert.areEqual(expected.finance, afterwards.Finance_Approver__c,
            'The case should record the Finance approver the role resolved to.');
        Assert.areEqual(expected.cfo, afterwards.CFO_Approver__c,
            'The case should record the CFO the role resolved to.');

        Set<Id> askedToApprove = new Set<Id>();
        for (ProcessInstanceWorkitem item : [
            SELECT ActorId FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId = :record.Id
        ]) {
            askedToApprove.add(item.ActorId);
        }
        Assert.isTrue(askedToApprove.contains(expected.finance),
            'Finance should have been asked to approve.');
        Assert.isTrue(askedToApprove.contains(expected.cfo),
            'The CFO should have been asked to approve.');
    }

    @IsTest
    static void onDateDoaConfirmsThePaymentAgainBeforeSigning() {
        // Picks up after the approval: BRD DOA 10 looks at the settlement again once the deed has
        // been issued, and on this branch signing waits for Finance.
        Case record = raise('On Date DOA');
        record.DOA_Approval_Status__c = 'Approved';
        update record;
        fileIn(record.Id, 'Confirmed DOA');

        Test.startTest();
        Task legal = taskOn(record.Id, LEGAL);
        Assert.isNotNull(legal, 'Approval should have put the deed to Legal.');
        close(legal);
        Test.stopTest();

        Assert.isNotNull(taskOn(record.Id, CONFIRM),
            'Settling on the day means Finance confirms the money arrived before anyone signs.');
        Assert.isNull(taskOn(record.Id, SIGNING),
            'Signing must not be raised until that confirmation is closed.');
    }

    @IsTest
    static void beforeDoaGoesStraightToSigning() {
        Case record = raise('Before DOA');
        record.DOA_Approval_Status__c = 'Approved';
        update record;
        fileIn(record.Id, 'Confirmed DOA');

        Test.startTest();
        close(taskOn(record.Id, LEGAL));
        Test.stopTest();

        Assert.isNotNull(taskOn(record.Id, SIGNING),
            'The money was settled beforehand, so the deed goes straight to signing.');
    }

    @IsTest
    static void financeConfirmingAfterApprovalReleasesTheSigning() {
        Case record = raise('On Date DOA');
        record.DOA_Approval_Status__c = 'Approved';
        update record;
        fileIn(record.Id, 'Confirmed DOA');
        close(taskOn(record.Id, LEGAL));

        giveTheCaseAReceipt(record);

        Test.startTest();
        Case_DeedOfAssignment.financeOverrideForTest = true;
        close(taskOn(record.Id, CONFIRM));
        Test.stopTest();

        Assert.isTrue(openSubjects(record.Id).contains(SIGNING),
            'Once the payment is confirmed on the day, signing is raised.');
    }

    @IsTest
    static void confirmPaymentNeedsTheReceiptItIsClosedAgainst() {
        // BRD DOA 04.6: Finance closes this one only against a verified receipt.
        Case record = raise('On Date DOA');
        record.DOA_Approval_Status__c = 'Approved';
        update record;
        fileIn(record.Id, 'Confirmed DOA');
        close(taskOn(record.Id, LEGAL));

        Test.startTest();
        Case_DeedOfAssignment.financeOverrideForTest = true;
        String error = errorFrom(taskOn(record.Id, CONFIRM));
        Test.stopTest();

        Assert.isNotNull(error, 'With no receipt on the case the task should refuse to close.');
        Assert.isTrue(error.contains('receipt'), 'The message should say what is wanted: ' + error);
    }

    @IsTest
    static void theApprovalGoesToTheRolesNamedInSettings() {
        // The roles are configuration, so the test states its own rather than depending on whoever
        // happens to hold a role in this org.
        UserRole financeRole = new UserRole(Name = 'Test Finance Approver',
                                            DeveloperName = 'Test_Finance_Approver');
        UserRole cfoRole = new UserRole(Name = 'Test CFO Approver',
                                        DeveloperName = 'Test_CFO_Approver');
        insert new List<UserRole>{ financeRole, cfoRole };

        Profile business = [SELECT Id FROM Profile WHERE Name LIKE 'JKP - %' LIMIT 1];
        List<User> approvers = new List<User>();
        for (Integer i = 0; i < 2; i++) {
            approvers.add(new User(
                FirstName = 'Approver', LastName = String.valueOf(i),
                Alias = 'apr' + i, Email = 'approver' + i + '@example.com',
                Username = 'doa.approver' + i + '@example.com.' + System.now().getTime(),
                ProfileId = business.Id,
                UserRoleId = i == 0 ? financeRole.Id : cfoRole.Id,
                TimeZoneSidKey = 'Asia/Colombo', LocaleSidKey = 'en_US',
                EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US'
            ));
        }
        insert approvers;

        DoaApprovers.settingForTest = new Case_Setting__mdt(
            Finance_Approver_Role__c = 'Test_Finance_Approver',
            CFO_Approver_Role__c = 'Test_CFO_Approver'
        );

        Test.startTest();
        DoaApprovers.Pair found = DoaApprovers.resolve();
        Test.stopTest();

        Assert.isTrue(found.complete, 'Both roles have a holder, so both should resolve.');
        Assert.areEqual(approvers[0].Id, found.finance, 'Finance comes from the Finance role.');
        Assert.areEqual(approvers[1].Id, found.cfo, 'The CFO comes from the CFO role.');
    }

    /** A document folder on the case with a file in it, as an upload would leave. */
    private static void fileIn(Id caseId, String folderName) {
        List<Document__c> existing = [
            SELECT Id FROM Document__c WHERE Case__c = :caseId AND Name = :folderName LIMIT 1
        ];
        Document__c folder;
        if (existing.isEmpty()) {
            folder = new Document__c(Name = folderName, Case__c = caseId);
            insert folder;
        } else {
            folder = existing[0];
        }
        insert new Sub_Document__c(Name = folderName + ' scan', Document__c = folder.Id);
    }

    private static String errorFrom(Task record) {
        try {
            close(record);
        } catch (DmlException e) {
            return e.getDmlMessage(0);
        }
        return null;
    }

    @IsTest
    static void theVerifyTaskNeedsEveryMandatoryDocument() {
        // BRD DOA 02.7: the task cannot close while a mandatory document is unattached.
        Case record = raise('Before DOA');

        Test.startTest();
        String error = errorFrom(taskOn(record.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(error, 'With no documents at all the task should refuse to close.');
        Assert.isTrue(error.contains('Still missing'),
            'The message should list what is outstanding: ' + error);
    }

    @IsTest
    static void theVerifyTaskNeedsTheNewBuyerDetails() {
        // The Next Action screen will not submit without them, so a plain status change may not
        // slip past them either.
        Case record = raise('Before DOA');
        for (Document_Category__c category : mandatoryFor(record.Id)) {
            fileIn(record.Id, category.Name);
        }
        update new Case(Id = record.Id, New_Buyer_Email__c = null, New_Buyer_Phone__c = null);

        Test.startTest();
        String error = errorFrom(taskOn(record.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(error, 'Without the buyer details the task should refuse to close.');
        Assert.isTrue(error.contains('New Buyer Email'),
            'The message should name the email: ' + error);
        Assert.isTrue(error.contains('New Buyer Phone'),
            'The message should name the phone: ' + error);
        Assert.isFalse(error.contains('Still missing'),
            'Every document is attached, so none should be reported: ' + error);
    }

    @IsTest
    static void onlyFinanceClosesThePaymentConfirmation() {
        // BRD DOA 04.6.
        Case record = raise('Before DOA');
        for (Document_Category__c category : mandatoryFor(record.Id)) {
            fileIn(record.Id, category.Name);
        }
        close(taskOn(record.Id, VERIFY));
        Task confirm = taskOn(record.Id, CONFIRM);
        Assert.isNotNull(confirm, 'Finance should have been asked to confirm the payment.');

        Test.startTest();
        Case_DeedOfAssignment.financeOverrideForTest = false;
        confirm.OwnerId = UserInfo.getUserId() == confirm.OwnerId ? confirm.OwnerId : confirm.OwnerId;
        String error = errorFrom(new Task(Id = confirm.Id, Status = 'Completed',
                                          OwnerId = createOutsider().Id, Subject = confirm.Subject));
        Test.stopTest();

        Assert.isNotNull(error, 'Someone who is not Finance should not be able to close it.');
        Assert.isTrue(error.contains('Only Finance'), 'The message should say why: ' + error);
    }

    @IsTest
    static void legalCannotCloseWithoutTheConfirmedDeed() {
        // BRD DOA 08.5.
        Case record = raise('Before DOA');
        record.DOA_Approval_Status__c = 'Approved';
        update record;

        Test.startTest();
        String error = errorFrom(taskOn(record.Id, LEGAL));
        Test.stopTest();

        Assert.isNotNull(error, 'Legal should not be able to close with no deed attached.');
        Assert.isTrue(error.contains('Confirmed DOA'), 'The message should name the folder: ' + error);
    }

    @IsTest
    static void closingTheCaseNeedsTheSignedDeedAndBothDates() {
        // BRD DOA 14.3 and 14.4.
        Case record = raise('Before DOA');
        record.DOA_Approval_Status__c = 'Approved';
        update record;
        fileIn(record.Id, 'Confirmed DOA');
        close(taskOn(record.Id, LEGAL));
        close(taskOn(record.Id, SIGNING));
        Task upload = taskOn(record.Id, 'Upload Signed DOA');
        Assert.isNotNull(upload, 'Signing should have raised the upload task.');

        Test.startTest();
        String nothing = errorFrom(upload);
        Assert.isNotNull(nothing, 'With nothing uploaded and no dates it should refuse.');

        // Now the file and two dates the wrong way round.
        fileIn(record.Id, 'Signed DOA');
        update new Case(Id = record.Id, Signing_Date__c = Date.today(),
                        Upload_Date__c = Date.today().addDays(-2));
        String backwards = errorFrom(taskOn(record.Id, 'Upload Signed DOA'));
        Test.stopTest();

        Assert.isNotNull(backwards, 'A signing date after the upload date should refuse.');
        Assert.isTrue(backwards.contains('later than the Upload Date'),
            'The message should say which way round they go: ' + backwards);
    }

    @IsTest
    static void aFutureDateIsRefused() {
        Case record = raise('Before DOA');
        record.DOA_Approval_Status__c = 'Approved';
        update record;
        fileIn(record.Id, 'Confirmed DOA');
        close(taskOn(record.Id, LEGAL));
        close(taskOn(record.Id, SIGNING));
        fileIn(record.Id, 'Signed DOA');
        update new Case(Id = record.Id, Signing_Date__c = Date.today().addDays(3),
                        Upload_Date__c = Date.today().addDays(3));

        Test.startTest();
        String error = errorFrom(taskOn(record.Id, 'Upload Signed DOA'));
        Test.stopTest();

        Assert.isNotNull(error, 'Dates in the future should refuse.');
        Assert.isTrue(error.contains('future'), 'The message should say so: ' + error);
    }

    @IsTest
    static void aCompleteCaseClosesItself() {
        Case record = raise('Before DOA');
        record.DOA_Approval_Status__c = 'Approved';
        update record;
        fileIn(record.Id, 'Confirmed DOA');
        close(taskOn(record.Id, LEGAL));
        close(taskOn(record.Id, SIGNING));
        fileIn(record.Id, 'Signed DOA');
        update new Case(Id = record.Id, Signing_Date__c = Date.today().addDays(-1),
                        Upload_Date__c = Date.today());

        Test.startTest();
        close(taskOn(record.Id, 'Upload Signed DOA'));
        Test.stopTest();

        Assert.areEqual('Closed', [SELECT Status FROM Case WHERE Id = :record.Id].Status,
            'The case should close itself once the signed deed and its dates are in.');
    }

    @IsTest
    static void signingMovesTheBookingToTheNewBuyer() {
        // BRD DOA 11: the outgoing booking is cancelled with a reason and linked to the new one,
        // rather than being repointed at the new buyer.
        Account seller = new Account(Name = 'Outgoing Buyer');
        insert seller;
        Opportunity booking = new Opportunity(Name = 'Unit A-1204', AccountId = seller.Id,
            StageName = 'SPA Signing', CloseDate = Date.today().addDays(30));
        insert booking;

        Case record = raise('Before DOA');
        record.DOA_Approval_Status__c = 'Approved';
        record.Opportunity__c = booking.Id;
        update record;
        fileIn(record.Id, 'Confirmed DOA');
        close(taskOn(record.Id, LEGAL));

        Test.startTest();
        close(taskOn(record.Id, SIGNING));
        Test.stopTest();

        Opportunity cancelled = [
            SELECT StageName, AccountId, Cancellation_Reason__c, Replaced_By_Opportunity__c
            FROM Opportunity WHERE Id = :booking.Id
        ];
        Assert.areEqual('Cancelled', cancelled.StageName, 'The outgoing booking should be cancelled.');
        Assert.areEqual(seller.Id, cancelled.AccountId,
            'The outgoing booking must stay with the customer who made it.');
        Assert.isNotNull(cancelled.Replaced_By_Opportunity__c, 'It should point at its replacement.');
        Assert.isTrue(cancelled.Cancellation_Reason__c.contains('Deed of Assignment'),
            'The reason should name the deed.');

        Opportunity replacement = [
            SELECT AccountId, Replaces_Opportunity__c, Unit__c
            FROM Opportunity WHERE Id = :cancelled.Replaced_By_Opportunity__c
        ];
        Assert.areEqual(booking.Id, replacement.Replaces_Opportunity__c,
            'The link should run both ways.');
        Assert.areNotEqual(seller.Id, replacement.AccountId,
            'The replacement belongs to the new buyer.');
    }

    @IsTest
    static void aRejectionReopensTheSameTaskAndKeepsTheComments() {
        // BRD DOA 06.5: the same task comes back, with the history on it.
        Case record = raise('Before DOA');
        for (Document_Category__c category : mandatoryFor(record.Id)) {
            fileIn(record.Id, category.Name);
        }
        Task first = taskOn(record.Id, VERIFY);
        close(first);

        Test.startTest();
        Case_DeedOfAssignment.handleRejectionAsync(new Set<Id>{ record.Id });
        Test.stopTest();

        List<Task> verifyTasks = [
            SELECT Id, Status, Description FROM Task
            WHERE WhatId = :record.Id AND Subject = :VERIFY
        ];
        Assert.areEqual(1, verifyTasks.size(),
            'Rejection should reopen the original task, not add another.');
        Assert.areEqual(first.Id, verifyTasks[0].Id, 'And it should be the same record.');
        Assert.isFalse(verifyTasks[0].Status == 'Completed', 'It should be open again.');
        Assert.isTrue(verifyTasks[0].Description.contains('Rejected'),
            'The rejection should be written onto it.');
    }

    private static List<Document_Category__c> mandatoryFor(Id caseId) {
        List<Document_Category__c> needed = new List<Document_Category__c>();
        for (Document_Category__c category :
                DocumentCreationHandler.checklistsFor(new List<Case>{ new Case(Id = caseId) })
                    .get(caseId)) {
            if (category.Mandatory__c == true) {
                needed.add(category);
            }
        }
        return needed;
    }

    /**
     * A receipt for the case to be confirmed against. The Confirm Payment task will not close
     * without one (BRD DOA 04.6), and a receipt needs an Opportunity of its own to hang from.
     */
    private static void giveTheCaseAReceipt(Case record) {
        Account payer = new Account(Name = 'Receipt Payer');
        insert payer;
        Opportunity booking = new Opportunity(Name = 'Unit R-1', AccountId = payer.Id,
            StageName = 'SPA Signing', CloseDate = Date.today().addDays(30));
        insert booking;
        SAP_Receipt__c receipt = new SAP_Receipt__c(Name = 'RCP-TEST-1', Opportunity__c = booking.Id,
            Amount__c = 500000, Transaction_Date__c = Date.today());
        insert receipt;
        update new Case(Id = record.Id, Payment_Receipt__c = receipt.Id);
    }

    private static User createOutsider() {
        Profile marketing = [SELECT Id FROM Profile WHERE Name = 'JKP - Marketing' LIMIT 1];
        User outsider = new User(
            FirstName = 'Not', LastName = 'Finance', Alias = 'notfin',
            Email = 'notfinance@example.com',
            Username = 'not.finance@example.com.' + System.now().getTime(),
            ProfileId = marketing.Id, TimeZoneSidKey = 'Asia/Colombo',
            LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US'
        );
        insert outsider;
        return outsider;
    }

    @IsTest
    static void anEmptyRoleIsReportedRatherThanGuessedAt() {
        DoaApprovers.settingForTest = new Case_Setting__mdt(
            Finance_Approver_Role__c = 'Nobody_Holds_This_Role',
            CFO_Approver_Role__c = 'Nor_This_One'
        );

        Test.startTest();
        DoaApprovers.Pair found = DoaApprovers.resolve();
        Test.stopTest();

        Assert.isFalse(found.complete, 'Neither role has a holder.');
        Assert.areEqual('Finance and the CFO', found.missing,
            'The message should name both so somebody can fix the setting.');
    }
}