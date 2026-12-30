@isTest
private class OpportunityDepositStageTest {

    private static final String OPP_NAME = 'Deposit Stage Booking';
    private static final String OTHER_OPP = 'Deposit Stage Other Booking';

    @TestSetup
    static void setup() {
        User advisor = user('System Administrator', 'Investment_Advisor', 'DepositAdvisor');

        Project__c proj = new Project__c(
            Name = 'Deposit Stage Project', Email__c = 'projects@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612,
            Deposit_Collection_Threshold__c = 7
        );
        insert proj;
        insert new Bank_Detail__c(Project__c = proj.Id, Active__c = true,
            Account_Number__c = '900100', CurrencyIsoCode = 'LKR');
        List<Escrow_Account__c> pool = new List<Escrow_Account__c>();
        for (Integer i = 1; i <= 4; i++) {
            pool.add(new Escrow_Account__c(Name = 'ESC-' + i, Project__c = proj.Id, Status__c = true,
                Account_Number__c = 700 + i, CurrencyIsoCode = 'LKR'));
        }
        insert pool;

        List<Unit__c> units = new List<Unit__c>{
            new Unit__c(Unit_Name_Code__c = 'DEP-1', Status__c = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'On Hold')),
            new Unit__c(Unit_Name_Code__c = 'DEP-2', Status__c = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'On Hold'))
        };
        insert units;

        List<Opportunity> opps = new List<Opportunity>{
            new Opportunity(Name = OPP_NAME, StageName = 'Negotiation', CloseDate = Date.today().addDays(30),
                Project__c = proj.Id, Sales_Member__c = advisor.Id, Unit__c = units[0].Id, CurrencyIsoCode = 'LKR'),
            new Opportunity(Name = OTHER_OPP, StageName = 'Negotiation', CloseDate = Date.today().addDays(30),
                Project__c = proj.Id, Sales_Member__c = advisor.Id, Unit__c = units[1].Id, CurrencyIsoCode = 'LKR')
        };
        insert opps;
        insert new List<Cost_Sheet__c>{
            new Cost_Sheet__c(Opportunity__c = opps[0].Id, Unit__c = units[0].Id, finalize_CostSheet__c = true),
            new Cost_Sheet__c(Opportunity__c = opps[1].Id, Unit__c = units[1].Id, finalize_CostSheet__c = true)
        };
    }

    // ------------------------------------------------------------------------------------
    private static Opportunity opp() {
        return opp(OPP_NAME);
    }

    private static Opportunity opp(String name) {
        return [
            SELECT Id, StageName, Bank_Detail__c, Collection_Account_Type__c, Offer_Letter_Issued_Date__c,
                   Deposit_Window_Days__c, Deposit_Due_Date__c, Number_Of_Extension__c, Extended_Deposit_Date__c,
                   Revocation_Reason__c, Offer_Letter_Revoked_On__c, Unit__c, Unit__r.Status__c, Project__c
            FROM Opportunity WHERE Name = :name
        ];
    }

    private static List<Escrow_Account__c> escrowOf(Id oppId) {
        return [SELECT Id, Name, Status__c, Deactivated_On__c FROM Escrow_Account__c WHERE Opportunity__c = :oppId ORDER BY Name];
    }

    private static List<Task> tasks(Id oppId, String subject) {
        return [
            SELECT Id, Subject, Status, OwnerId, Description, Receipt__c
            FROM Task WHERE WhatId = :oppId AND Subject = :subject ORDER BY CreatedDate ASC, Id ASC
        ];
    }

    private static Task openTask(Id oppId, String subject) {
        for (Task t : tasks(oppId, subject)) {
            if (t.Status != 'Completed') {
                return t;
            }
        }
        System.assert(false, 'Expected an open "' + subject + '" task');
        return null;
    }

    /** The task becomes the running user's, so the "only your own task" rule lets this test close it. */
    private static void closeAsMine(Task t, String decision, String reason, String response) {
        update new Task(Id = t.Id, OwnerId = UserInfo.getUserId());
        update new Task(Id = t.Id, Status = 'Completed', Decision__c = decision, Decision_Reason__c = reason,
            Customer_Response__c = response);
    }

    private static String closeExpectingError(Task t, String response) {
        update new Task(Id = t.Id, OwnerId = UserInfo.getUserId());
        try {
            update new Task(Id = t.Id, Status = 'Completed', Customer_Response__c = response);
        } catch (DmlException e) {
            return e.getDmlMessage(0);
        }
        System.assert(false, 'Closing "' + t.Subject + '" should have been refused');
        return null;
    }

    /** At the deposit stage with a virtual or escrow account mapped and the letter issued. */
    private static Opportunity issued(String accountType) {
        Opportunity o = opp();
        if (accountType == OpportunityDepositStage.ACCOUNT_ESCROW) {
            OpportunityDepositStage.mapEscrowAccount(o.Id, o.Unit__c);
        } else {
            OpportunityDepositStage.mapVirtualAccount(o.Id);
        }
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_OFFER);
        OpportunityDepositStage.GENERATE_DOCUMENT = false;
        DocGenController.GenerateResult r = OpportunityDepositStage.issueOfferLetter(o.Id);
        System.assertEquals(true, r.isSuccess);
        return opp();
    }

    /** The extension request waiting on the booking, if any. */
    private static ProcessInstance pendingExtension(Id oppId) {
        List<ProcessInstance> found = [
            SELECT Id, ProcessDefinition.DeveloperName FROM ProcessInstance
            WHERE TargetObjectId = :oppId AND Status = 'Pending'
        ];
        return found.isEmpty() ? null : found[0];
    }

    /** Decides the pending extension as an approver would on the standard approval screen. */
    private static void decide(Id oppId, String action, String comments) {
        ProcessInstanceWorkitem item = [
            SELECT Id FROM ProcessInstanceWorkitem WHERE ProcessInstance.TargetObjectId = :oppId LIMIT 1
        ];
        Approval.ProcessWorkitemRequest req = new Approval.ProcessWorkitemRequest();
        req.setWorkitemId(item.Id);
        req.setAction(action);
        req.setComments(comments);
        Approval.process(req);
    }

    private static void scheduleDeposit(Id oppId, Decimal bookingAmount) {
        insert new List<Payment_Schedule__c>{
            new Payment_Schedule__c(Name = 'Booking Amount', Opportunity__c = oppId, Installment_Sequence__c = 1,
                Agreement_Value__c = bookingAmount, Tax_Amount__c = 0, Other_Charges__c = 0, Other_Tax_Amount__c = 0),
            new Payment_Schedule__c(Name = 'Tranche 1', Opportunity__c = oppId, Installment_Sequence__c = 2,
                Agreement_Value__c = bookingAmount * 4, Tax_Amount__c = 0, Other_Charges__c = 0, Other_Tax_Amount__c = 0)
        };
    }

    private static Decimal bookingAmount(Id oppId) {
        return [
            SELECT Total_Amount_Inclusive_Of_Tax__c FROM Payment_Schedule__c
            WHERE Opportunity__c = :oppId AND Installment_Sequence__c = 1
        ].Total_Amount_Inclusive_Of_Tax__c;
    }

    /** Makes the booking overdue and runs the daily check. */
    private static Task overdue(Id oppId) {
        update new Opportunity(Id = oppId, Deposit_Due_Date__c = Date.today().addDays(-1));
        OpportunityDepositStage.raiseOverdue(new Set<Id>{ oppId });
        return openTask(oppId, OpportunitySalesFlow.TASK_OVERDUE);
    }

    private static User user(String profileName, String roleDeveloperName, String lastName) {
        Profile p = [SELECT Id FROM Profile WHERE Name = :profileName LIMIT 1];
        String unique = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User u = new User(
            ProfileId = p.Id, LastName = lastName, Alias = 'dp' + unique.left(5),
            Email = 'dep' + unique + '@example.com', Username = 'dep' + unique + '@example.com.jkp',
            TimeZoneSidKey = 'Asia/Colombo', LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
        List<UserRole> roles = [SELECT Id FROM UserRole WHERE DeveloperName = :roleDeveloperName LIMIT 1];
        if (!roles.isEmpty()) {
            u.UserRoleId = roles[0].Id;
        }
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        return u;
    }

    // ====================================================================================
    // SW 10: mapping the collection account
    // ====================================================================================
    @isTest
    static void virtualAccountIsTheProjectsOneForTheCurrency() {
        Opportunity o = opp();
        Test.startTest();
        Id mapped = OpportunityDepositStage.mapVirtualAccount(o.Id);
        Test.stopTest();

        o = opp();
        System.assertEquals(mapped, o.Bank_Detail__c);
        System.assertEquals(OpportunityDepositStage.ACCOUNT_VIRTUAL, o.Collection_Account_Type__c);

        // The same virtual account serves the other booking too (SW 10.10: shared).
        Opportunity other = opp(OTHER_OPP);
        System.assertEquals(mapped, OpportunityDepositStage.mapVirtualAccount(other.Id));

        // Nothing in USD: blocked.
        update new Opportunity(Id = other.Id, CurrencyIsoCode = 'USD', Bank_Detail__c = null);
        try {
            OpportunityDepositStage.mapVirtualAccount(other.Id);
            System.assert(false, 'No USD virtual account should block the mapping');
        } catch (OpportunityDepositStage.DepositException e) {
            System.assert(e.getMessage().contains('USD'), e.getMessage());
        }
    }

    @isTest
    static void escrowIsDrawnFromThePoolOncePerBooking() {
        Opportunity o = opp();
        Opportunity other = opp(OTHER_OPP);
        Test.startTest();
        Id first = OpportunityDepositStage.mapEscrowAccount(o.Id, o.Unit__c);
        Id again = OpportunityDepositStage.mapEscrowAccount(o.Id, o.Unit__c);
        Id second = OpportunityDepositStage.mapEscrowAccount(other.Id, other.Unit__c);
        Test.stopTest();

        System.assertEquals(first, again, 'Finalising again keeps the escrow account already held');
        System.assertNotEquals(first, second, 'Each booking gets its own escrow account');
        System.assertEquals(OpportunityDepositStage.ACCOUNT_ESCROW, opp().Collection_Account_Type__c);
        System.assertEquals(null, opp().Bank_Detail__c);

        // Changing to Without Escrow before any letter gives the escrow account back to the pool.
        OpportunityDepositStage.mapVirtualAccount(o.Id);
        System.assertEquals(0, escrowOf(o.Id).size());
        System.assertEquals(null, [SELECT Opportunity__c FROM Escrow_Account__c WHERE Id = :first].Opportunity__c);

        // An escrow account cannot be moved to another booking.
        try {
            update new Escrow_Account__c(Id = second, Opportunity__c = o.Id);
            System.assert(false, 'Moving an escrow account should be refused');
        } catch (DmlException e) {
            System.assert(e.getDmlMessage(0).contains('already mapped'), e.getDmlMessage(0));
        }
    }

    @isTest
    static void anEmptyPoolBlocksTheMapping() {
        Opportunity o = opp();
        update markAllUsed();
        Test.startTest();
        try {
            OpportunityDepositStage.mapEscrowAccount(o.Id, o.Unit__c);
            System.assert(false, 'An empty pool should block the mapping');
        } catch (OpportunityDepositStage.DepositException e) {
            System.assert(e.getMessage().contains('No free escrow account'), e.getMessage());
        }
        Test.stopTest();
    }

    private static List<Escrow_Account__c> markAllUsed() {
        List<Escrow_Account__c> all = [SELECT Id FROM Escrow_Account__c];
        for (Escrow_Account__c e : all) {
            e.Status__c = false;
            e.Deactivated_On__c = Datetime.now();
        }
        return all;
    }

    // ====================================================================================
    // SW 11 / 12: issuing the offer letter
    // ====================================================================================
    @isTest
    static void theFirstLetterStartsTheClockBooksTheUnitAndLocksTheAccount() {
        Test.startTest();
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        Test.stopTest();

        System.assertEquals(Date.today(), o.Offer_Letter_Issued_Date__c);
        System.assertEquals(7, o.Deposit_Window_Days__c, 'The project window is copied onto the booking');
        System.assertEquals(Date.today().addDays(7), o.Deposit_Due_Date__c);
        System.assertEquals(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Booked'), o.Unit__r.Status__c, 'Booked when the letter issues (SW 11.4)');

        // A later change on the project does not move the deposit in flight (SW 12.4a).
        update new Project__c(Id = o.Project__c, Deposit_Collection_Threshold__c = 30);
        System.assertEquals(Date.today().addDays(7), opp().Deposit_Due_Date__c);

        // Locked: neither the mapping code nor anyone editing the booking can change the account.
        try {
            OpportunityDepositStage.mapEscrowAccount(o.Id, o.Unit__c);
            System.assert(false, 'The mapping should be locked');
        } catch (OpportunityDepositStage.DepositException e) {
            System.assert(e.getMessage().contains('locked'), e.getMessage());
        }
        try {
            update new Opportunity(Id = o.Id, Bank_Detail__c = null);
            System.assert(false, 'Editing the account on the booking should be refused');
        } catch (DmlException e) {
            System.assert(e.getDmlMessage(0).contains('locked'), e.getDmlMessage(0));
        }

        // Issued but never sent (the screen was closed, or the generation failed): it can be generated again.
        OpportunityDepositStage.LetterState unsent = OfferLetterIssueController.getState(o.Id);
        System.assertEquals(true, unsent.issued);
        System.assertEquals(false, unsent.sent);
        System.assertEquals(true, OfferLetterIssueController.issue(o.Id).isSuccess);
        System.assertEquals(Date.today(), opp().Offer_Letter_Issued_Date__c);

        // Once it reached the customer there is no second one.
        update new Opportunity(Id = o.Id, Offer_Letter_Sent__c = true, Offer_Letter_Sent_Date__c = Date.today());
        try {
            OfferLetterIssueController.issue(o.Id);
            System.assert(false, 'The offer letter is issued once');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('already issued'), e.getMessage());
        }
        OpportunityDepositStage.LetterState state = OfferLetterIssueController.getState(o.Id);
        System.assertEquals(true, state.issued);
        System.assertEquals(0, state.blockers.size());
        System.assertEquals(OpportunityDepositStage.finalisedCostSheet(o.Id).Name, state.costSheetName);
        System.assert(state.accountLabel.contains('900100'), state.accountLabel);
    }

    @isTest
    static void negotiationLettersAreForAnyCostSheetAndChangeNothing() {
        Opportunity o = opp();
        Cost_Sheet__c option = new Cost_Sheet__c(Opportunity__c = o.Id, Unit__c = o.Unit__c);
        Cost_Sheet__c refused = new Cost_Sheet__c(Opportunity__c = o.Id, Unit__c = o.Unit__c,
            Senior_Manager_Sales_Approval_Status__c = 'Rejected');
        insert new List<Cost_Sheet__c>{ option, refused };
        OpportunityDepositStage.GENERATE_DOCUMENT = false;

        Test.startTest();
        OfferLetterIssueController.DraftScreen screen = OfferLetterIssueController.getCostSheets(o.Id);
        System.assertEquals(true, screen.atNegotiation);
        // Only approved prices are offered (the rejected one is left out of the list)
        System.assertEquals(2, screen.costSheets.size());
        // As many letters as Sales needs, for whichever cost sheet they pick.
        System.assertEquals(true, OfferLetterIssueController.generateForCostSheet(o.Id, option.Id).isSuccess);
        System.assertEquals(true, OfferLetterIssueController.generateForCostSheet(o.Id, option.Id).isSuccess);
        try {
            OfferLetterIssueController.generateForCostSheet(o.Id, refused.Id);
            System.assert(false, 'A rejected price is not offered');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('rejected'), e.getMessage());
        }
        // The real generation passes the offer-letter guard (and stops at the template, absent in tests).
        DocGenController.GenerateResult real = DocGenController.generateOfferLetterForCostSheet(o.Id, option.Id);
        Test.stopTest();

        if (real.isSuccess != true) {
            System.assert(!real.errorMessage.contains('Issue Offer Letter step'), real.errorMessage);
        }
        o = opp();
        System.assertEquals(null, o.Offer_Letter_Issued_Date__c, 'A Negotiation letter starts no clock');
        System.assertEquals(null, o.Deposit_Due_Date__c);
        System.assertEquals(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'On Hold'), o.Unit__r.Status__c, 'Nor books the unit');

        // Past Negotiation, the offer letter only comes from Issue Offer Letter.
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_OFFER);
        System.assertEquals(false, OfferLetterIssueController.getCostSheets(o.Id).atNegotiation);
        try {
            OfferLetterIssueController.generateForCostSheet(o.Id, option.Id);
            System.assert(false, 'Only at Negotiation');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Issue Offer Letter'), e.getMessage());
        }
    }

    /** The Un-finalise Cost Sheet permission for the running user (setup DML kept apart). */
    private static void grantUnfinalise() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            PermissionSet ps = new PermissionSet(Name = 'Unfinalise_Test_' + String.valueOf(Crypto.getRandomInteger()).replace('-', ''),
                Label = 'Unfinalise test');
            insert ps;
            insert new SetupEntityAccess(ParentId = ps.Id,
                SetupEntityId = [SELECT Id FROM CustomPermission WHERE DeveloperName = 'Unfinalise_Cost_Sheet'].Id);
            insert new PermissionSetAssignment(PermissionSetId = ps.Id, AssigneeId = UserInfo.getUserId());
        }
    }

    @isTest
    static void theOfferLetterNeedsAFinalisedCostSheet() {
        Opportunity o = opp();
        OpportunityDepositStage.mapVirtualAccount(o.Id);
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_OFFER);
        grantUnfinalise();
        Id finalisedId = OpportunityDepositStage.finalisedCostSheet(o.Id).Id;
        System.runAs(new User(Id = UserInfo.getUserId())) {   // a fresh context sees the permission just granted
            update new Cost_Sheet__c(Id = finalisedId, finalize_CostSheet__c = false);
        }
        Test.startTest();
        List<String> blockers = OfferLetterIssueController.getState(o.Id).blockers;
        Test.stopTest();
        System.assertEquals(1, blockers.size());
        System.assert(blockers[0].contains('finalised'), blockers[0]);
    }

    @isTest
    static void noLetterWithoutAWindowOrAnAnswer() {
        Opportunity o = opp();
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_OFFER);
        update new Project__c(Id = o.Project__c, Deposit_Collection_Threshold__c = null);
        Test.startTest();
        try {
            OfferLetterIssueController.issue(o.Id);
            System.assert(false, 'Issuing should be blocked');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('deposit collection window'), e.getMessage());
            System.assert(e.getMessage().contains('With or Without Escrow'), e.getMessage());
        }
        Test.stopTest();
        System.assertEquals(2, OfferLetterIssueController.getState(o.Id).blockers.size());
    }

    @isTest
    static void aFailedLetterKeepsNothingAndOnlyTheStepCanGenerateIt() {
        Opportunity o = opp();
        OpportunityDepositStage.mapVirtualAccount(o.Id);
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_OFFER);

        Test.startTest();
        DocGenController.GenerateResult direct = DocGenController.generateDocument(o.Id, OpportunityDepositStage.OFFER_LETTER_KEY, null, null);
        DocGenController.GenerateResult viaStep = OpportunityDepositStage.issueOfferLetter(o.Id);
        Test.stopTest();

        System.assertEquals(false, direct.isSuccess);
        System.assert(direct.errorMessage.contains('Issue Offer Letter'), direct.errorMessage);
        if (viaStep.isSuccess != true) {
            // No template in a test context: the letter cannot start, so nothing was kept.
            System.assertEquals(null, opp().Offer_Letter_Issued_Date__c);
            System.assertEquals(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'On Hold'), opp().Unit__r.Status__c);
        } else {
            System.assertEquals(Date.today(), opp().Offer_Letter_Issued_Date__c);
        }
    }

    @isTest
    static void issueOfferLetterWaitsForTheEscrowAnswer() {
        Opportunity o = opp();
        Test.startTest();
        update new Opportunity(Id = o.Id, StageName = OpportunitySalesFlow.STAGE_OFFER);
        System.assertEquals(0, tasks(o.Id, OpportunitySalesFlow.TASK_ISSUE_OFFER).size(), 'Not before the answer (SW 10.8)');
        OpportunityDepositStage.mapVirtualAccount(o.Id);
        Test.stopTest();
        System.assertEquals(1, tasks(o.Id, OpportunitySalesFlow.TASK_ISSUE_OFFER).size());
    }

    // ====================================================================================
    // SW 12: receipts
    // ====================================================================================
    @isTest
    static void aDepositReceiptOffTheOutstandingAmountNeedsAVarianceNote() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        scheduleDeposit(o.Id, 5000);
        Decimal deposit = bookingAmount(o.Id);

        Test.startTest();
        try {
            DepositOverdueController.createReceipt(o.Id, 2000, 'Credit', null, 'CEFTS', null, null, null, null, true);
            System.assert(false, 'A part payment without a note should be refused');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('Remark'), e.getMessage());
        }
        DepositOverdueController.createReceipt(o.Id, 2000, 'Credit', Date.today(), 'CEFTS', 'REF-1', 'Customer Bank - Sampath', 'Customer paid in two parts', null, true);
        // Exactly what is left: no note needed.
        insert new Receipt_Log__c(Opportunity__c = o.Id, Amount__c = deposit - 2000, Type__c = 'Credit');
        Test.stopTest();

        for (Receipt_Log__c r : [SELECT Bank_Detail__c, Receipt_Date__c FROM Receipt_Log__c WHERE Opportunity__c = :o.Id]) {
            System.assertEquals(o.Bank_Detail__c, r.Bank_Detail__c, 'The account paid into is recorded (SW 12.5)');
            System.assertEquals(Date.today(), r.Receipt_Date__c);
        }
        System.assertEquals(0, OpportunityDepositStage.depositOutstanding(new Set<Id>{ o.Id }).get(o.Id));
    }

    // ====================================================================================
    // SW 13: the daily overdue check
    // ====================================================================================
    @isTest
    static void theDailyCheckRaisesOverdueOnlyWhenLateAndUnpaid() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        scheduleDeposit(o.Id, 5000);
        update new Opportunity(Id = o.Id, Deposit_Due_Date__c = Date.today().addDays(-1));

        Test.startTest();
        Database.executeBatch(new BatchForDepositCollectionReminder());
        Test.stopTest();

        List<Task> raised = tasks(o.Id, OpportunitySalesFlow.TASK_OVERDUE);
        System.assertEquals(1, raised.size());
        System.assertEquals([SELECT Id FROM User WHERE LastName = 'DepositAdvisor'].Id, raised[0].OwnerId);
        System.assert(raised[0].Description.contains('extension 1 of 3'), raised[0].Description);

        // Run again: no duplicate. Not yet due: nothing.
        OpportunityDepositStage.raiseOverdue(new Set<Id>{ o.Id });
        System.assertEquals(1, tasks(o.Id, OpportunitySalesFlow.TASK_OVERDUE).size());
        update new Opportunity(Id = o.Id, Deposit_Due_Date__c = Date.today().addDays(1));
        OpportunityDepositStage.raiseOverdue(new Set<Id>{ o.Id });
        System.assertEquals(1, tasks(o.Id, OpportunitySalesFlow.TASK_OVERDUE).size());
    }

    @isTest
    static void theDepositPaidInFullClosesTheOverdueTask() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        scheduleDeposit(o.Id, 5000);
        Task late = overdue(o.Id);

        Test.startTest();
        insert new Receipt_Log__c(Opportunity__c = o.Id, Amount__c = bookingAmount(o.Id), Type__c = 'Credit');
        Test.stopTest();

        Task after = [SELECT Status, Description FROM Task WHERE Id = :late.Id];
        System.assertEquals('Completed', after.Status);
        System.assert(after.Description.contains('received in full'), after.Description);
        System.assertEquals(OpportunitySalesFlow.STAGE_OFFER, opp().StageName, 'Closing it by the system routes nothing');
    }

    // ====================================================================================
    // SW 13 / 15: no response revokes everything at once
    // ====================================================================================
    @isTest
    static void noResponseRevokesTheLetterReleasesTheUnitAndKillsTheEscrow() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_ESCROW);
        Task late = overdue(o.Id);
        update new Task(Id = late.Id, OwnerId = UserInfo.getUserId());

        Test.startTest();
        DepositOverdueController.OverdueView view = DepositOverdueController.load(o.Id);
        System.assertEquals(true, view.hasOpenTask);
        System.assertEquals(0, view.extensionsGranted);
        DepositOverdueController.recordCustomerResponse(o.Id, OpportunityDepositStage.RESPONSE_NO_RESPONSE);
        Test.stopTest();

        o = opp();
        System.assertEquals(OpportunitySalesFlow.STAGE_CANCELLED, o.StageName);
        System.assertEquals(OpportunityDepositStage.REVOKED_NO_RESPONSE, o.Revocation_Reason__c);
        System.assertNotEquals(null, o.Offer_Letter_Revoked_On__c);
        System.assertEquals(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'), o.Unit__r.Status__c, 'The unit is quotable again (SW 15.4)');
        for (Escrow_Account__c e : escrowOf(o.Id)) {
            System.assertEquals(false, e.Status__c, 'The escrow account is deactivated for good');
            System.assertNotEquals(null, e.Deactivated_On__c);
            try {
                update new Escrow_Account__c(Id = e.Id, Status__c = true);
                System.assert(false, 'A deactivated escrow account can never be used again');
            } catch (DmlException ex) {
                System.assert(ex.getDmlMessage(0).contains('never be used again'), ex.getDmlMessage(0));
            }
        }
        System.assertEquals('Completed', openOrClosed(o.Id, OpportunitySalesFlow.TASK_ISSUE_OFFER).Status,
            'Nothing is left to do on a revoked booking');
    }

    private static Task openOrClosed(Id oppId, String subject) {
        return tasks(oppId, subject)[0];
    }

    @isTest
    static void revokingAVirtualBookingReleasesTheAccount() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        Id virtualAccount = o.Bank_Detail__c;
        Test.startTest();
        OpportunityDepositStage.revoke(new Map<Id, String>{ o.Id => OpportunityDepositStage.REVOKED_NOT_PAYING });
        Test.stopTest();

        System.assertEquals(null, opp().Bank_Detail__c, 'Released from the booking');
        System.assertEquals(true, [SELECT Active__c FROM Bank_Detail__c WHERE Id = :virtualAccount].Active__c,
            'A virtual account is never deactivated (D-31)');
    }

    // ====================================================================================
    // SW 14: the extension ladder - the standard approval processes
    // ====================================================================================
    @isTest
    static void anApprovedExtensionMovesTheDueDateSevenDays() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        Task late = overdue(o.Id);
        Date previousDue = opp().Deposit_Due_Date__c;

        Test.startTest();
        closeAsMine(late, null, null, OpportunityDepositStage.RESPONSE_EXTENSION);
        ProcessInstance pending = pendingExtension(o.Id);
        System.assertNotEquals(null, pending, 'Sent into the approval process');
        System.assertEquals('Deposit_Extension_1', pending.ProcessDefinition.DeveloperName);
        System.assertEquals(OpportunitySalesFlow.userForRoles(new List<String>{ 'Senior_Manager_Sales' }),
            [SELECT Extension_Approver__c FROM Opportunity WHERE Id = :o.Id].Extension_Approver__c,
            'The 1st extension goes to the Head of Department');
        // While it is being decided: shown as pending, no new overdue task.
        System.assertEquals(true, DepositOverdueController.load(o.Id).extensionPending);
        OpportunityDepositStage.raiseOverdue(new Set<Id>{ o.Id });
        System.assertEquals(1, tasks(o.Id, OpportunitySalesFlow.TASK_OVERDUE).size());

        decide(o.Id, 'Approve', 'One more week');
        Test.stopTest();

        o = opp();
        System.assertEquals(1, o.Number_Of_Extension__c);
        System.assertEquals(previousDue.addDays(7), o.Deposit_Due_Date__c, 'Exactly 7 days from the previous due date');
        System.assertEquals(o.Deposit_Due_Date__c, o.Extended_Deposit_Date__c);
        System.assertEquals(OpportunitySalesFlow.STAGE_OFFER, o.StageName);
        System.assertEquals(null, pendingExtension(o.Id), 'Decided: no longer pending (and so unlocked)');
        System.assertEquals('Approved', [SELECT Approval_Status_TE_HOD__c FROM Opportunity WHERE Id = :o.Id].Approval_Status_TE_HOD__c);
    }

    @isTest
    static void theThirdExtensionGoesToTheCfoAndFcAndIsTheLast() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        update new Opportunity(Id = o.Id, Number_Of_Extension__c = 2);
        Task late = overdue(o.Id);

        Test.startTest();
        closeAsMine(late, null, null, OpportunityDepositStage.RESPONSE_EXTENSION);
        System.assertEquals('Deposit_Extension_3', pendingExtension(o.Id).ProcessDefinition.DeveloperName);
        Opportunity approvers = [SELECT Extension_Approver__c, Extension_Approver_2__c FROM Opportunity WHERE Id = :o.Id];
        Id cfo = OpportunitySalesFlow.userForRoles(new List<String>{ 'Chief_Financial_Officer_Property_Group' });
        Id fc = OpportunitySalesFlow.userForRoles(new List<String>{ 'Financial_Controller_Property_Group' });
        if (cfo != null && fc != null && cfo != fc) {
            System.assertEquals(cfo, approvers.Extension_Approver__c);
            System.assertEquals(fc, approvers.Extension_Approver_2__c, 'The CFO and the FC both get it; the first response stands');
        }
        decide(o.Id, 'Approve', null);
        Test.stopTest();

        System.assertEquals(3, opp().Number_Of_Extension__c);

        // A 4th is a governed exception.
        Task fourth = overdue(o.Id);
        String refused = closeExpectingError(fourth, OpportunityDepositStage.RESPONSE_EXTENSION);
        System.assert(refused.contains('governed exception'), refused);
    }

    @isTest
    static void aRejectedExtensionRevokesTheLetter() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_ESCROW);
        Task late = overdue(o.Id);
        closeAsMine(late, null, null, OpportunityDepositStage.RESPONSE_EXTENSION);

        Test.startTest();
        decide(o.Id, 'Reject', 'Two extensions on another unit already');
        Test.stopTest();

        o = opp();
        System.assertEquals(OpportunitySalesFlow.STAGE_CANCELLED, o.StageName);
        System.assertEquals(OpportunityDepositStage.REVOKED_EXTENSION_NO, o.Revocation_Reason__c);
        System.assertEquals(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'), o.Unit__r.Status__c, 'Released in the same save');
        for (Escrow_Account__c e : escrowOf(o.Id)) {
            System.assertEquals(false, e.Status__c);
        }
    }

    @isTest
    static void aRejectionAfterTheDepositIsPaidRevokesNothing() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        scheduleDeposit(o.Id, 5000);
        Task late = overdue(o.Id);
        closeAsMine(late, null, null, OpportunityDepositStage.RESPONSE_EXTENSION);

        Test.startTest();
        insert new Receipt_Log__c(Opportunity__c = o.Id, Amount__c = bookingAmount(o.Id), Type__c = 'Credit');
        decide(o.Id, 'Reject', 'Not needed any more');
        Test.stopTest();

        System.assertEquals(OpportunitySalesFlow.STAGE_OFFER, opp().StageName, 'Paid in full while it was pending');
    }

    @isTest
    static void notPayingAfterAnExtensionIsRecordedAsSuch() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        update new Opportunity(Id = o.Id, Number_Of_Extension__c = 1);
        Task late = overdue(o.Id);
        Test.startTest();
        closeAsMine(late, null, null, OpportunityDepositStage.RESPONSE_NOT_PAYING);
        Test.stopTest();
        System.assertEquals(OpportunityDepositStage.REVOKED_UNPAID_EXTENDED, opp().Revocation_Reason__c);
    }

    // ====================================================================================
    // SW 16: Finance confirmation
    // ====================================================================================
    @isTest
    static void financeConfirmationStampsTheReceiptAndEmailsTheCustomer() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        insert new Receipt_Log__c(Opportunity__c = o.Id, Amount__c = 1000, Type__c = 'Credit');
        Task confirm = openTask(o.Id, OpportunitySalesFlow.TASK_DEPOSIT_CONF);

        Test.startTest();
        OpportunitySalesFlow.FINANCE_BYPASS_FOR_TEST = true;
        closeAsMine(confirm, null, null, null);
        OpportunitySalesFlow.FINANCE_BYPASS_FOR_TEST = false;
        Test.stopTest();

        Receipt_Log__c r = [SELECT Confirmed_By__c, Confirmed_On__c FROM Receipt_Log__c WHERE Id = :confirm.Receipt__c];
        System.assertEquals(UserInfo.getUserId(), r.Confirmed_By__c);
        System.assertNotEquals(null, r.Confirmed_On__c);

        // The booking has no customer contact, so the email cannot go: CS is asked to resend it.
        Task resend = openTask(o.Id, OpportunitySalesFlow.TASK_RESEND_EMAIL);
        System.assertEquals(confirm.Receipt__c, resend.Receipt__c);
        closeAsMine(resend, null, null, null);
        System.assertEquals(2, tasks(o.Id, OpportunitySalesFlow.TASK_RESEND_EMAIL).size(), 'Still failing: asked again');
    }

    @isTest
    static void theCustomerIsEmailedWhenThereIsAContact() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        Account a = new Account(Name = 'Deposit Customer');
        insert a;
        Contact c = new Contact(LastName = 'Customer', Email = 'customer@example.com', AccountId = a.Id);
        insert c;
        update new Opportunity(Id = o.Id, AccountId = a.Id);
        insert new OpportunityContactRole(OpportunityId = o.Id, ContactId = c.Id, IsPrimary = true);
        Receipt_Log__c receipt = new Receipt_Log__c(Opportunity__c = o.Id, Amount__c = 1000, Type__c = 'Credit');
        insert receipt;

        Test.startTest();
        OpportunityDepositStage.sendPaymentConfirmation(new Set<Id>{ receipt.Id });
        Integer sends = Limits.getEmailInvocations();
        Test.stopTest();

        // Sent, or (deliverability off in this org) handed to CS to resend: never silently dropped.
        Boolean resendRaised = !tasks(o.Id, OpportunitySalesFlow.TASK_RESEND_EMAIL).isEmpty();
        System.assert(sends > 0 || resendRaised, 'The email was neither sent nor handed to CS');
    }

    // ====================================================================================
    // SW 17: Sold
    // ====================================================================================
    @isTest
    static void theUnitIsSoldWhenTheSalesOrderIsInSap() {
        Opportunity o = issued(OpportunityDepositStage.ACCOUNT_VIRTUAL);
        Test.startTest();
        update new Opportunity(Id = o.Id, SAP_Sales_Order_No__c = 'SO-1001');
        Test.stopTest();
        System.assertEquals(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Sold'), opp().Unit__r.Status__c);
        System.assertEquals(1, tasks(o.Id, OpportunitySalesFlow.TASK_COLLECT_DOCS).size());
    }
}