@isTest
private class OpportunitySalesFlowTest {

    private static final String OPP_NAME = 'Sales Lane Booking';

    @TestSetup
    static void setup() {
        // Sales Member only accepts an Investment Advisor (lookup filter).
        User advisor = user('System Administrator', 'Investment_Advisor', 'LaneAdvisor');

        Project__c proj = new Project__c(
            Name = 'Sales Lane Project',
            Email__c = 'projects@example.com',
            Location__Latitude__s = 6.9271,
            Location__Longitude__s = 79.8612
        );
        insert proj;

        insert new Task_Master__c(
            Task_Subject__c = OpportunitySalesFlow.TASK_TRANCHE_EMAIL, Object_Type__c = 'Opportunity',
            Action_Type__c = 'Component', Action_URL__c = 'opportunityTaskAction', IsActive__c = true,
            Owner_Rule__c = OpportunitySalesFlow.OWNER_ADVISOR, Due_In_Days__c = 4
        );

        insert new Opportunity(
            Name = OPP_NAME,
            StageName = 'Negotiation',
            CloseDate = Date.today().addDays(30),
            Project__c = proj.Id,
            Sales_Member__c = advisor.Id
        );
    }

    // ------------------------------------------------------------------------------------
    private static Opportunity opp() {
        return [SELECT Id, StageName, OwnerId, SPA_Signed__c, Project__c FROM Opportunity WHERE Name = :OPP_NAME];
    }

    private static List<Task> tasks(String subject) {
        return [
            SELECT Id, Subject, Status, OwnerId, ActivityDate, Description, Receipt__c, Task_Master__c
            FROM Task WHERE WhatId = :opp().Id AND Subject = :subject ORDER BY CreatedDate ASC, Id ASC
        ];
    }

    private static Task openTask(String subject) {
        for (Task t : tasks(subject)) {
            if (t.Status != 'Completed') {
                return t;
            }
        }
        System.assert(false, 'Expected an open "' + subject + '" task');
        return null;
    }

    private static void setStage(String stage) {
        Opportunity o = opp();
        o.StageName = stage;
        update o;
    }

    /** Puts an open lane task on the booking without walking the whole lane to it. */
    private static Task give(String subject) {
        OpportunitySalesFlow.raise(new List<OpportunitySalesFlow.Raise>{
            new OpportunitySalesFlow.Raise(opp().Id, subject, null) });
        return openTask(subject);
    }

    private static String closeExpectingError(Task t) {
        t.Status = 'Completed';
        try {
            update t;
        } catch (DmlException e) {
            return e.getDmlMessage(0);
        }
        System.assert(false, 'Closing "' + t.Subject + '" should have been refused');
        return null;
    }

    private static void close(Task t) {
        t.Status = 'Completed';
        update t;
    }

    private static Id advisorId() {
        return [SELECT Id FROM User WHERE LastName = 'LaneAdvisor' LIMIT 1].Id;
    }

    private static User user(String profileName, String roleDeveloperName) {
        return user(profileName, roleDeveloperName, null);
    }

    /** Inserted as the running user in its own context, so it never collides with data DML. */
    private static User user(String profileName, String roleDeveloperName, String lastName) {
        Profile p = [SELECT Id FROM Profile WHERE Name = :profileName LIMIT 1];
        String unique = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User u = new User(
            ProfileId = p.Id, LastName = lastName != null ? lastName : 'Lane' + unique, Alias = 'ln' + unique.left(5),
            Email = 'lane' + unique + '@example.com', Username = 'lane' + unique + '@example.com.jkp',
            TimeZoneSidKey = 'Asia/Colombo', LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
        if (roleDeveloperName != null) {
            List<UserRole> roles = [SELECT Id FROM UserRole WHERE DeveloperName = :roleDeveloperName LIMIT 1];
            if (!roles.isEmpty()) {
                u.UserRoleId = roles[0].Id;
            }
        }
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        return u;
    }

    // ====================================================================================
    // SW 11: Issue Offer Letter
    // ====================================================================================
    @isTest
    static void offerStageRaisesIssueOfferLetterAndGatesItsClosure() {
        Test.startTest();
        // Finalising answers With / Without Escrow, then moves the stage (SW 10.8).
        update new Opportunity(Id = opp().Id, StageName = OpportunitySalesFlow.STAGE_OFFER,
            Collection_Account_Type__c = 'Escrow Account');
        Test.stopTest();

        Task t = openTask(OpportunitySalesFlow.TASK_ISSUE_OFFER);
        System.assertEquals(advisorId(), t.OwnerId, 'Raised to the Sales Advisor');
        System.assertEquals(1, tasks(OpportunitySalesFlow.TASK_ISSUE_OFFER).size());

        String refused = closeExpectingError(t);
        System.assert(refused.contains('deposit collection window'), refused);
        System.assert(refused.contains('collection account'), refused);
        System.assert(refused.contains('generate the offer letter'), refused);

        Opportunity o = opp();
        update new Project__c(Id = o.Project__c, Deposit_Collection_Threshold__c = 7);
        insert new Escrow_Account__c(Name = 'ESC-1', Opportunity__c = o.Id, Status__c = true);
        update new Opportunity(Id = o.Id, Offer_Letter_Issued_Date__c = Date.today());
        close(openTask(OpportunitySalesFlow.TASK_ISSUE_OFFER));
        System.assertEquals('Completed', tasks(OpportunitySalesFlow.TASK_ISSUE_OFFER)[0].Status);
    }

    // ====================================================================================
    // SW 16: a Finance confirmation for EVERY receipt, closable only by Finance
    // ====================================================================================
    @isTest
    static void everyReceiptRaisesAFinanceConfirmation() {
        setStage(OpportunitySalesFlow.STAGE_OFFER);
        Id oppId = opp().Id;

        Test.startTest();
        insert new Receipt_Log__c(Opportunity__c = oppId, Amount__c = 1000, Type__c = 'Credit');
        insert new Receipt_Log__c(Opportunity__c = oppId, Amount__c = 500, Type__c = 'Credit');
        insert new Receipt_Log__c(Opportunity__c = oppId, Amount__c = 100, Type__c = 'Debit');
        Test.stopTest();

        List<Task> confirmations = tasks(OpportunitySalesFlow.TASK_DEPOSIT_CONF);
        System.assertEquals(2, confirmations.size(), 'One per customer payment; a refund raises none');
        System.assertNotEquals(confirmations[0].Receipt__c, confirmations[1].Receipt__c);
        System.assert(confirmations[0].Description.contains('Verify it against the bank'));

        User notFinance = user('System Administrator', null);
        User finance = user('System Administrator', 'Accounts_Executive');
        System.assertEquals(false, OpportunitySalesFlow.isFinanceUser(notFinance.Id));

        System.runAs(notFinance) {
            String refused = closeExpectingError(confirmations[0]);
            System.assert(refused.contains('only Finance'), refused);
        }
        if (OpportunitySalesFlow.isFinanceUser(finance.Id)) {
            // Only the owner may close a task (validation rule), so Finance owns its confirmation.
            update new Task(Id = confirmations[0].Id, OwnerId = finance.Id);
            System.runAs(finance) {
                close(new Task(Id = confirmations[0].Id, Subject = OpportunitySalesFlow.TASK_DEPOSIT_CONF));
            }
            System.assertEquals('Completed',
                [SELECT Status FROM Task WHERE Id = :confirmations[0].Id].Status);
        }
    }

    // ====================================================================================
    // SW 13: the overdue task needs the customer's response
    // ====================================================================================
    @isTest
    static void overdueTaskNeedsCustomerResponse() {
        setStage(OpportunitySalesFlow.STAGE_OFFER);
        Task t = give(OpportunitySalesFlow.TASK_OVERDUE);

        Test.startTest();
        String refused = closeExpectingError(t);
        System.assert(refused.contains('Customer Response'), refused);
        t = openTask(OpportunitySalesFlow.TASK_OVERDUE);
        t.Customer_Response__c = 'Requesting Time Extension';
        close(t);
        Test.stopTest();
    }

    // ====================================================================================
    // SW 17 - 22: SAP order -> collect docs -> SPA Creation -> CS verify (reject, approve) -> Legal
    // ====================================================================================
    @isTest
    static void documentsThroughVerificationToLegal() {
        setStage(OpportunitySalesFlow.STAGE_OFFER);

        Test.startTest();
        Opportunity o = opp();
        o.SAP_Sales_Order_No__c = 'SO-1001';
        update o;

        Task collectTask = openTask(OpportunitySalesFlow.TASK_COLLECT_DOCS);
        System.assert(collectTask.Description.contains('SO-1001'));
        close(collectTask);
        System.assertEquals(OpportunitySalesFlow.STAGE_SPA_CREATION, opp().StageName);

        Task verify = openTask(OpportunitySalesFlow.TASK_VERIFY_DOCS);
        System.assertEquals(1, tasks(OpportunitySalesFlow.TASK_VERIFY_DOCS).size(), 'Raised once');

        String refused = closeExpectingError(verify);
        System.assert(refused.contains('Decision'), refused);

        verify = openTask(OpportunitySalesFlow.TASK_VERIFY_DOCS);
        verify.Decision__c = OpportunitySalesFlow.DECISION_REJECTED;
        refused = closeExpectingError(verify);
        System.assert(refused.contains('Decision Reason'), refused);

        verify = openTask(OpportunitySalesFlow.TASK_VERIFY_DOCS);
        verify.Decision__c = OpportunitySalesFlow.DECISION_REJECTED;
        verify.Decision_Reason__c = 'Passport copy is expired';
        close(verify);

        Task recollect = openTask(OpportunitySalesFlow.TASK_COLLECT_DOCS);
        System.assert(recollect.Description.contains('Passport copy is expired'));
        close(recollect);

        Task verifyAgain = openTask(OpportunitySalesFlow.TASK_VERIFY_DOCS);
        verifyAgain.Decision__c = OpportunitySalesFlow.DECISION_APPROVED;
        close(verifyAgain);
        Test.stopTest();

        System.assertEquals(1, tasks(OpportunitySalesFlow.TASK_LEGAL_SPA).size(), 'Legal task raised on approval');
        System.assertEquals(OpportunitySalesFlow.STAGE_SPA_CREATION, opp().StageName);
    }

    // ====================================================================================
    // SW 24 - 26: Legal done -> 1st tranche email -> follow-up + receipt -> Finance -> SAP -> schedule
    // ====================================================================================
    @isTest
    static void firstTrancheThroughToSchedulingTheSigning() {
        setStage(OpportunitySalesFlow.STAGE_OFFER);
        Id oppId = opp().Id;
        Receipt_Log__c deposit = new Receipt_Log__c(Opportunity__c = oppId, Amount__c = 1000, Type__c = 'Credit');
        insert deposit;
        Test.setCreatedDate(deposit.Id, Datetime.now().addDays(-10));
        insert new List<Payment_Schedule__c>{
            new Payment_Schedule__c(Name = 'Booking Amount', Opportunity__c = oppId, Installment_Sequence__c = 1,
                Agreement_Value__c = 1000, Tax_Amount__c = 0, Other_Charges__c = 0, Other_Tax_Amount__c = 0),
            new Payment_Schedule__c(Name = 'Tranche 1', Opportunity__c = oppId, Installment_Sequence__c = 2,
                Agreement_Value__c = 4000, Tax_Amount__c = 0, Other_Charges__c = 0, Other_Tax_Amount__c = 0),
            new Payment_Schedule__c(Name = 'Tranche 2', Opportunity__c = oppId, Installment_Sequence__c = 3,
                Agreement_Value__c = 9000, Tax_Amount__c = 0, Other_Charges__c = 0, Other_Tax_Amount__c = 0)
        };
        setStage(OpportunitySalesFlow.STAGE_SPA_CREATION);
        Task legal = give(OpportunitySalesFlow.TASK_LEGAL_SPA);

        Test.startTest();
        close(legal);
        Task email = openTask(OpportunitySalesFlow.TASK_TRANCHE_EMAIL);
        Decimal expected = OpportunitySalesFlow.firstTrancheBalance(new Set<Id>{ oppId }).get(oppId);
        System.assert(email.Description.contains(OpportunitySalesFlow.money(expected)), email.Description);
        System.assertEquals(Date.today().addDays(4), email.ActivityDate, 'Due days come from the Task Master');
        System.assertNotEquals(null, email.Task_Master__c);

        String refused = closeExpectingError(email);
        System.assert(refused.contains('1st tranche balance email'), refused);
        email = openTask(OpportunitySalesFlow.TASK_TRANCHE_EMAIL);
        email.Email_Sent_Confirmed__c = true;
        close(email);

        Task followUp = openTask(OpportunitySalesFlow.TASK_FOLLOW_UP);
        refused = closeExpectingError(followUp);
        System.assert(refused.contains('receipt'), refused);

        insert new Receipt_Log__c(Opportunity__c = oppId, Amount__c = 4000, Type__c = 'Credit');
        close(openTask(OpportunitySalesFlow.TASK_FOLLOW_UP));

        Task confirm = openTask(OpportunitySalesFlow.TASK_PAYMENT_CONF);
        // Finance confirms it. Completed directly in the database here: the Finance-only gate has its own test.
        OpportunitySalesFlow.FINANCE_BYPASS_FOR_TEST = true;
        close(confirm);
        OpportunitySalesFlow.FINANCE_BYPASS_FOR_TEST = false;

        insert new SAP_Receipt__c(Name = 'SAP-1', Opportunity__c = oppId, Amount__c = 4000, Document_Type__c = 'DZ',
            Transaction_type__c = 'DEPOSIT');
        Test.stopTest();

        System.assertEquals(1, tasks(OpportunitySalesFlow.TASK_SCHEDULE_SIGN).size(),
            'The signing is scheduled once the confirmed payment is in SAP');
    }

    @isTest
    static void firstTrancheBalanceIsTheSecondRowLessPaymentsBeyondTheBookingAmount() {
        Id oppId = opp().Id;
        Set<Id> ids = new Set<Id>{ oppId };
        System.assertEquals(null, OpportunitySalesFlow.firstTrancheBalance(ids).get(oppId),
            'No schedule, no balance');

        // Inserted out of order: the sequence decides which row is the booking amount.
        insert new List<Payment_Schedule__c>{
            new Payment_Schedule__c(Name = 'Tranche 2', Opportunity__c = oppId, Installment_Sequence__c = 3,
                Agreement_Value__c = 9000, Tax_Amount__c = 0, Other_Charges__c = 0, Other_Tax_Amount__c = 0),
            new Payment_Schedule__c(Name = 'Tranche 1', Opportunity__c = oppId, Installment_Sequence__c = 2,
                Agreement_Value__c = 4000, Tax_Amount__c = 0, Other_Charges__c = 0, Other_Tax_Amount__c = 0),
            new Payment_Schedule__c(Name = 'Booking Amount', Opportunity__c = oppId, Installment_Sequence__c = 1,
                Agreement_Value__c = 1000, Tax_Amount__c = 0, Other_Charges__c = 0, Other_Tax_Amount__c = 0)
        };
        Map<Decimal, Decimal> rowBySequence = new Map<Decimal, Decimal>();
        for (Payment_Schedule__c row : [
            SELECT Installment_Sequence__c, Total_Amount_Inclusive_Of_Tax__c FROM Payment_Schedule__c
            WHERE Opportunity__c = :oppId
        ]) {
            rowBySequence.put(row.Installment_Sequence__c,
                row.Total_Amount_Inclusive_Of_Tax__c == null ? 0 : row.Total_Amount_Inclusive_Of_Tax__c);
        }
        Decimal bookingAmount = rowBySequence.get(1);
        Decimal tranche = rowBySequence.get(2);

        Test.startTest();
        // Before anything is paid, and once only the deposit is paid: the whole 1st tranche.
        System.assertEquals(tranche, OpportunitySalesFlow.firstTrancheBalance(ids).get(oppId));
        insert new Receipt_Log__c(Opportunity__c = oppId, Amount__c = bookingAmount, Type__c = 'Credit');
        System.assertEquals(tranche, OpportunitySalesFlow.firstTrancheBalance(ids).get(oppId),
            'The deposit pays the booking amount, not the tranche');

        // A part payment beyond the deposit reduces it; debits and case receipts do not.
        insert new List<Receipt_Log__c>{
            new Receipt_Log__c(Opportunity__c = oppId, Amount__c = 1500, Type__c = 'Credit'),
            new Receipt_Log__c(Opportunity__c = oppId, Amount__c = 700, Type__c = 'Debit')
        };
        System.assertEquals(tranche - 1500, OpportunitySalesFlow.firstTrancheBalance(ids).get(oppId));

        // Overpaid: never negative.
        insert new Receipt_Log__c(Opportunity__c = oppId, Amount__c = tranche, Type__c = 'Credit');
        System.assertEquals(0, OpportunitySalesFlow.firstTrancheBalance(ids).get(oppId));
        Test.stopTest();
    }

    // ====================================================================================
    // SW 26 - 28: schedule the signing -> SPA Signing -> signed -> Tranche Payment
    // ====================================================================================
    @isTest
    static void signingThroughToTranchePayment() {
        setStage(OpportunitySalesFlow.STAGE_SPA_CREATION);
        Task schedule = give(OpportunitySalesFlow.TASK_SCHEDULE_SIGN);

        Test.startTest();
        // SW 26.3: the signing appointment is on the booking before Schedule SPA Signing can close.
        insert new Event(WhatId = opp().Id, Subject = SpaSigningSchedule.EVENT_SUBJECT, Location = 'JKP Head Office',
            StartDateTime = Datetime.now().addDays(3), EndDateTime = Datetime.now().addDays(3).addHours(1));
        close(schedule);
        System.assertEquals(OpportunitySalesFlow.STAGE_SPA_SIGNING, opp().StageName);

        Task upload = openTask(OpportunitySalesFlow.TASK_SIGN_UPLOAD);
        String refused = closeExpectingError(upload);
        System.assert(refused.contains('SPA Signed Date'), refused);

        Opportunity o = opp();
        o.SPA_Signed_Date__c = Date.today().addDays(1);
        update o;
        refused = closeExpectingError(openTask(OpportunitySalesFlow.TASK_SIGN_UPLOAD));
        System.assert(refused.contains('future'), refused);

        o.SPA_Signed_Date__c = Date.today();
        update o;
        refused = closeExpectingError(openTask(OpportunitySalesFlow.TASK_SIGN_UPLOAD));
        System.assert(refused.contains('upload the signed SPA'), refused);

        addSignedSpa(o.Id);
        close(openTask(OpportunitySalesFlow.TASK_SIGN_UPLOAD));
        Test.stopTest();

        Opportunity after = opp();
        System.assertEquals(OpportunitySalesFlow.STAGE_TRANCHE, after.StageName);
        System.assertEquals(true, after.SPA_Signed__c);
    }

    /** The signed SPA in the booking's Property Documents. */
    private static void addSignedSpa(Id oppId) {
        Document__c folder = new Document__c(Name = 'Property Documents', Opportunity__c = oppId, Document_Id__c = 'FOLDER-1');
        insert folder;
        insert new Sub_Document__c(Name = 'Signed SPA.pdf', Document__c = folder.Id, Item_Id__c = 'ITEM-1');
    }

    @isTest
    static void anEscrowBookingNeedsOnlyTheSpaSignedDate() {
        setStage(OpportunitySalesFlow.STAGE_SPA_SIGNING);
        Opportunity o = opp();
        insert new Escrow_Account__c(Name = 'ESC-2', Opportunity__c = o.Id, Status__c = true);
        SignedSpaEscrowController.SigningContext ctx = SignedSpaEscrowController.getSigningContext(o.Id);
        Assert.isTrue(ctx.hasOpenTask);
        Assert.isNull(ctx.spaSignedDate);
        Assert.isNull(ctx.folderId, 'No Property Documents folder yet.');
        addSignedSpa(o.Id);
        ctx = SignedSpaEscrowController.getSigningContext(o.Id);
        Assert.isNotNull(ctx.folderId);
        Assert.areEqual('Signed SPA', ctx.fileName);
        Assert.areEqual('Signed SPA.pdf', ctx.signedFile);

        Test.startTest();
        try {
            SignedSpaEscrowController.updateSignedDates(o.Id, Date.today().addDays(3));
            Assert.fail('A future SPA Signed Date is refused.');
        } catch (AuraHandledException expected) {
            Assert.isNull([SELECT SPA_Signed_Date__c FROM Opportunity WHERE Id = :o.Id].SPA_Signed_Date__c, 'Nothing saved.');
        }
        SignedSpaEscrowController.updateSignedDates(o.Id, Date.today());
        Test.stopTest();
        Assert.areEqual(OpportunitySalesFlow.STAGE_TRANCHE, opp().StageName, 'The SPA is the only agreement signed.');
        Assert.isTrue(opp().SPA_Signed__c);
    }

    @isTest
    static void completedTaskInsertedDirectlyStillMovesTheStage() {
        setStage(OpportunitySalesFlow.STAGE_SPA_SIGNING);
        Test.startTest();
        insert new Task(Subject = OpportunitySalesFlow.TASK_SIGN_UPLOAD, WhatId = opp().Id, Status = 'Completed');
        Test.stopTest();
        System.assertEquals(OpportunitySalesFlow.STAGE_TRANCHE, opp().StageName);
    }

    @isTest
    static void stagesOnlyMoveForward() {
        System.assertEquals(true, OpportunitySalesFlow.isForward('Negotiation', OpportunitySalesFlow.STAGE_SPA_CREATION));
        System.assertEquals(false, OpportunitySalesFlow.isForward(OpportunitySalesFlow.STAGE_TRANCHE, OpportunitySalesFlow.STAGE_SPA_SIGNING));
        System.assertEquals(false, OpportunitySalesFlow.isForward(OpportunitySalesFlow.STAGE_CANCELLED, OpportunitySalesFlow.STAGE_TRANCHE));
        System.assertEquals(false, OpportunitySalesFlow.isForward(OpportunitySalesFlow.STAGE_SPA_SIGNING, OpportunitySalesFlow.STAGE_SPA_SIGNING));
    }

    @isTest
    static void otherSubjectsAreIgnored() {
        setStage(OpportunitySalesFlow.STAGE_SPA_SIGNING);
        Test.startTest();
        insert new Task(Subject = 'Some Other Task', WhatId = opp().Id, Status = 'Completed');
        Test.stopTest();
        System.assertEquals(OpportunitySalesFlow.STAGE_SPA_SIGNING, opp().StageName);
    }

    // ====================================================================================
    // The Next Action screen
    // ====================================================================================
    @isTest
    static void screenListsWhatIsMissingAndCompletes() {
        setStage(OpportunitySalesFlow.STAGE_SPA_CREATION);
        Task verify = openTask(OpportunitySalesFlow.TASK_VERIFY_DOCS);
        verify.OwnerId = UserInfo.getUserId();
        update verify;
        Task schedule = give(OpportunitySalesFlow.TASK_SCHEDULE_SIGN);

        Test.startTest();
        List<OpportunityTaskActionController.TaskView> views = OpportunityTaskActionController.load(opp().Id);
        Map<String, OpportunityTaskActionController.TaskView> bySubject = new Map<String, OpportunityTaskActionController.TaskView>();
        for (OpportunityTaskActionController.TaskView v : views) {
            bySubject.put(v.subject, v);
        }
        System.assertEquals('decision', bySubject.get(OpportunitySalesFlow.TASK_VERIFY_DOCS).kind);
        System.assertEquals(0, bySubject.get(OpportunitySalesFlow.TASK_VERIFY_DOCS).missing.size(),
            'The form asks for the decision itself');
        System.assertEquals(0, bySubject.get(OpportunitySalesFlow.TASK_SCHEDULE_SIGN).missing.size(),
            'The signing is arranged offline: nothing is missing');
        OpportunityTaskActionController.complete(verify.Id, OpportunitySalesFlow.DECISION_APPROVED, null, null);
        Test.stopTest();

        System.assertEquals('Completed', [SELECT Status FROM Task WHERE Id = :verify.Id].Status);
        System.assertEquals(1, tasks(OpportunitySalesFlow.TASK_LEGAL_SPA).size());
    }
}