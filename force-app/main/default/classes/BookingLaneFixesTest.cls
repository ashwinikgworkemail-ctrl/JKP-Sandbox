/**
 * The booking-lane fixes of 15 December 2026: the CS round-robin, the reason a stage move fails,
 * a cancelled booking freeing its unit, the primary applicant, the SPA signing screen and the
 * picklist-by-label lookup that replaced the UnitStatus constants.
 */
@IsTest
private class BookingLaneFixesTest {

    private static final String OPP_NAME = 'Lane Fix Booking';

    @TestSetup
    static void setup() {
        Project__c proj = new Project__c(Name = 'Lane Fix Project', Email__c = 'projects@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
        insert proj;
        Account customer = new Account(Name = 'Lane Fix Customer', Customer_Type__c = 'Individual');
        insert customer;
        // An SPA document list with nothing mandatory, so the document gate (SW 18) does not stand in the way here
        Document_Master__c spaList = new Document_Master__c(Name = SpaDocumentChecklist.MASTER_NAME + ' - Individual', Buyer_Type__c = 'Individual');
        insert spaList;
        insert new Document_category__c(Name = 'Offer Form', Document_Master__c = spaList.Id, Mandatory__c = false, Sort_Order__c = 1);
        insert new Opportunity(Name = OPP_NAME, StageName = 'Negotiation', CloseDate = Date.today().addDays(30),
            Project__c = proj.Id, AccountId = customer.Id);
    }

    private static Opportunity opp() {
        return [SELECT Id, StageName, OwnerId, CS_Member__c, AccountId, SPA_Signed__c FROM Opportunity WHERE Name = :OPP_NAME];
    }

    private static User user(String roleDeveloperName) {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1];
        String unique = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User u = new User(ProfileId = p.Id, LastName = 'Fix' + unique, Alias = 'fx' + unique.left(5),
            Email = 'fix' + unique + '@example.com', Username = 'fix' + unique + '@example.com.jkp',
            TimeZoneSidKey = 'Asia/Colombo', LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
        List<UserRole> roles = [SELECT Id FROM UserRole WHERE DeveloperName = :roleDeveloperName LIMIT 1];
        if (!roles.isEmpty()) {
            u.UserRoleId = roles[0].Id;
        }
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        return u;
    }

    private static void opportunityGroup(List<Assignment_Group_Member__c> members) {
        Assignment_Group__c grp = new Assignment_Group__c(Name = 'Opportunity Assignment',
            Supported_Sobject__c = 'Opportunity', IsActive__c = true);
        insert grp;
        for (Assignment_Group_Member__c m : members) {
            m.Assignment_Group__c = grp.Id;
            m.Active__c = true;
        }
        insert members;
    }

    private static Task give(String subject) {
        OpportunitySalesFlow.raise(new List<OpportunitySalesFlow.Raise>{
            new OpportunitySalesFlow.Raise(opp().Id, subject, null) });
        return [SELECT Id, Subject, Status FROM Task WHERE WhatId = :opp().Id AND Subject = :subject AND Status != 'Completed' LIMIT 1];
    }

    // ------------------------------------------------------------------------------------
    @IsTest
    static void roundRobinSkipsAMemberWithoutAnAssignmentIdAndKeepsTheAdvisorReading() {
        User noId = user('Executive_Customer_Service');
        User cs = user('Executive_Customer_Service');
        opportunityGroup(new List<Assignment_Group_Member__c>{
            new Assignment_Group_Member__c(Group_Member__c = noId.Id),
            new Assignment_Group_Member__c(Group_Member__c = cs.Id, Assignment_Id__c = 1)
        });
        Id advisor = opp().OwnerId;

        Test.startTest();
        Opportunity o = opp();
        o.StageName = OpportunitySalesFlow.STAGE_SPA_CREATION;
        update o;
        Test.stopTest();

        Opportunity after = opp();
        Assert.areEqual(cs.Id, after.OwnerId, 'the member with an Assignment Id gets the booking');
        Assert.areEqual(cs.Id, after.CS_Member__c);
        Assert.areEqual(1, [SELECT COUNT() FROM OpportunityShare WHERE OpportunityId = :after.Id
            AND UserOrGroupId = :advisor AND OpportunityAccessLevel = 'Read' AND RowCause = 'Manual'],
            'the previous owner keeps read-only access');
    }

    @IsTest
    static void theAdvisorBecomesTheSalesMemberWhenCsTakesOver() {
        User advisor = user('Investment_Advisor');
        User cs = user('Executive_Customer_Service');
        opportunityGroup(new List<Assignment_Group_Member__c>{
            new Assignment_Group_Member__c(Group_Member__c = cs.Id, Assignment_Id__c = 1)
        });
        Opportunity o = opp();
        o.OwnerId = advisor.Id;
        update o;

        Test.startTest();
        o.StageName = OpportunitySalesFlow.STAGE_SPA_CREATION;
        update o;
        Test.stopTest();

        Opportunity after = [SELECT OwnerId, Sales_Member__c FROM Opportunity WHERE Id = :o.Id];
        Assert.areEqual(cs.Id, after.OwnerId, 'CS owns the booking');
        Assert.areEqual(advisor.Id, after.Sales_Member__c, 'the advisor who owned it is its Sales Member');
    }

    @IsTest
    static void aPreviousOwnerOutsideTheAdvisorRoleIsNotMadeSalesMember() {
        User other = user('Sector_Head');
        User cs = user('Executive_Customer_Service');
        opportunityGroup(new List<Assignment_Group_Member__c>{
            new Assignment_Group_Member__c(Group_Member__c = cs.Id, Assignment_Id__c = 1)
        });
        Opportunity o = opp();
        o.OwnerId = other.Id;
        update o;

        Test.startTest();
        o.StageName = OpportunitySalesFlow.STAGE_SPA_CREATION;
        update o;
        Test.stopTest();

        Opportunity after = [SELECT OwnerId, Sales_Member__c FROM Opportunity WHERE Id = :o.Id];
        Assert.areEqual(cs.Id, after.OwnerId, 'the hand-over still happens');
        Assert.isNull(after.Sales_Member__c, 'the lookup filter only accepts Investment Advisors');
    }

    @IsTest
    static void aStageMoveThatFailsKeepsTheTaskOpenAndSaysWhy() {
        // Whom to put in the group is the administrator's choice (no filter on CS Member), but an inactive user
        // cannot own a booking, so the move to SPA Creation fails.
        User notCs = user('Executive_Customer_Service');
        opportunityGroup(new List<Assignment_Group_Member__c>{
            new Assignment_Group_Member__c(Group_Member__c = notCs.Id, Assignment_Id__c = 1)
        });
        Opportunity o = opp();
        o.StageName = OpportunitySalesFlow.STAGE_OFFER;
        update o;
        Task collectDocs = give(OpportunitySalesFlow.TASK_COLLECT_DOCS);
        System.runAs(new User(Id = UserInfo.getUserId())) {
            update new User(Id = notCs.Id, IsActive = false);
        }

        Test.startTest();
        collectDocs.Status = 'Completed';
        Database.SaveResult result = Database.update(collectDocs, false);
        Test.stopTest();

        Assert.isFalse(result.isSuccess());
        String message = result.getErrors()[0].getMessage();
        Assert.isTrue(message.contains('could not move to ' + OpportunitySalesFlow.STAGE_SPA_CREATION), message);
        Assert.areEqual(OpportunitySalesFlow.STAGE_OFFER, opp().StageName);
    }

    @IsTest
    static void aCancelledBookingFreesItsUnitUnlessAnotherBookingHoldsIt() {
        String onHold = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'On Hold');
        Unit__c freed = new Unit__c(Unit_Name_Code__c = 'FIX-1', Status__c = onHold);
        Unit__c heldElsewhere = new Unit__c(Unit_Name_Code__c = 'FIX-2', Status__c = onHold);
        insert new List<Unit__c>{ freed, heldElsewhere };
        Opportunity o = opp();
        o.Unit__c = freed.Id;
        update o;
        Opportunity first = new Opportunity(Name = 'Cancelled Twin', StageName = 'Negotiation',
            CloseDate = Date.today().addDays(30), Unit__c = heldElsewhere.Id);
        Opportunity live = new Opportunity(Name = 'Live Twin', StageName = OpportunitySalesFlow.STAGE_OFFER,
            CloseDate = Date.today().addDays(30), Unit__c = heldElsewhere.Id, Cost_Sheet_Finalised__c = true);
        insert new List<Opportunity>{ first, live };

        Test.startTest();
        o.StageName = OpportunitySalesFlow.STAGE_CANCELLED;
        first.StageName = OpportunitySalesFlow.STAGE_CANCELLED;
        update new List<Opportunity>{ o, first };
        Test.stopTest();

        Assert.areEqual(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'),
            [SELECT Status__c FROM Unit__c WHERE Id = :freed.Id].Status__c, 'the unit is available again');
        Assert.areEqual(onHold, [SELECT Status__c FROM Unit__c WHERE Id = :heldElsewhere.Id].Status__c,
            'a unit another live booking holds stays held');
    }

    @IsTest
    static void aNewBookingStartsWithItsCustomerAsThePrimaryApplicant() {
        Opportunity o = opp();
        List<Applicant__c> applicants = [SELECT Account__c, IsPrimary__c FROM Applicant__c WHERE Opportunity__c = :o.Id];
        Assert.areEqual(1, applicants.size());
        Assert.areEqual(o.AccountId, applicants[0].Account__c);
        Assert.isTrue(applicants[0].IsPrimary__c);

        Account later = new Account(Name = 'Later Customer');
        insert later;
        Opportunity noAccount = new Opportunity(Name = 'No Account Yet', StageName = 'Negotiation', CloseDate = Date.today().addDays(30));
        insert noAccount;
        Assert.areEqual(0, [SELECT COUNT() FROM Applicant__c WHERE Opportunity__c = :noAccount.Id]);
        noAccount.AccountId = later.Id;
        update noAccount;
        Assert.areEqual(1, [SELECT COUNT() FROM Applicant__c WHERE Opportunity__c = :noAccount.Id AND Account__c = :later.Id AND IsPrimary__c = true]);
    }

    @IsTest
    static void signingNeedsOnlyTheSpaDateAndMovesToTranchePayment() {
        Opportunity o = opp();
        o.StageName = OpportunitySalesFlow.STAGE_SPA_SIGNING;
        update o;
        Task upload = give(OpportunitySalesFlow.TASK_SIGN_UPLOAD);

        SignedSpaEscrowController.SigningContext ctx = SignedSpaEscrowController.getSigningContext(o.Id);
        Assert.isTrue(ctx.hasOpenTask);

        Document__c folder = new Document__c(Name = 'Property Documents', Opportunity__c = o.Id, Document_Id__c = 'FOLDER-1');
        insert folder;
        insert new Sub_Document__c(Name = 'Signed SPA.pdf', Document__c = folder.Id, Item_Id__c = 'ITEM-1');

        Test.startTest();
        try {
            SignedSpaEscrowController.updateSignedDates(o.Id, Date.today().addDays(3));
            Assert.fail('a future SPA date is refused by the task gate');
        } catch (AuraHandledException expected) {
            Assert.isNull([SELECT SPA_Signed_Date__c FROM Opportunity WHERE Id = :o.Id].SPA_Signed_Date__c, 'nothing saved');
        }
        SignedSpaEscrowController.updateSignedDates(o.Id, Date.today());
        Test.stopTest();

        Opportunity after = opp();
        Assert.areEqual(OpportunitySalesFlow.STAGE_TRANCHE, after.StageName);
        Assert.isTrue(after.SPA_Signed__c);
        Assert.areEqual('Completed', [SELECT Status FROM Task WHERE Id = :upload.Id].Status);
    }

    @IsTest
    static void scheduleSpaSigningNeedsTheSigningEvent() {
        Opportunity o = opp();
        o.StageName = OpportunitySalesFlow.STAGE_SPA_CREATION;
        update o;
        Task schedule = give(OpportunitySalesFlow.TASK_SCHEDULE_SIGN);
        schedule.Status = 'Completed';
        Database.SaveResult refused = Database.update(schedule, false);
        Assert.isFalse(refused.isSuccess(), 'SW 26.3: not without the appointment');
        Assert.isTrue(refused.getErrors()[0].getMessage().contains('schedule the signing'), refused.getErrors()[0].getMessage());

        insert new Event(WhatId = o.Id, Subject = SpaSigningSchedule.EVENT_SUBJECT, Location = 'JKP Head Office',
            StartDateTime = Datetime.now().addDays(2), EndDateTime = Datetime.now().addDays(2).addHours(1));
        update schedule;
        Assert.areEqual(OpportunitySalesFlow.STAGE_SPA_SIGNING, opp().StageName);
    }

    @IsTest
    static void followUpPaymentOffersTheReceiptFormInsteadOfListingItAsMissing() {
        Opportunity o = opp();
        o.StageName = OpportunitySalesFlow.STAGE_SPA_CREATION;
        update o;
        Task followUp = give(OpportunitySalesFlow.TASK_FOLLOW_UP);

        OpportunityTaskActionController.TaskView view;
        for (OpportunityTaskActionController.TaskView v : OpportunityTaskActionController.load(o.Id)) {
            if (v.id == followUp.Id) {
                view = v;
            }
        }
        Assert.areEqual('receipt', view.kind);
        Assert.isTrue(view.receiptNeeded, 'no receipt yet, so the screen asks for one');
        Assert.isFalse(view.missing.contains(OpportunitySalesFlow.GAP_FOLLOW_UP_RECEIPT),
            'the form records the receipt, so it is not listed as a gap');
    }

    @IsTest
    static void followUpPaymentRecordsTheReceiptAndCompletesInOneStep() {
        Opportunity o = opp();
        o.StageName = OpportunitySalesFlow.STAGE_SPA_CREATION;
        update o;
        Task followUp = give(OpportunitySalesFlow.TASK_FOLLOW_UP);

        Test.startTest();
        OpportunityTaskActionController.completeWithReceipt(followUp.Id, 14337000, 'Credit', Date.today(),
            'CEFTS', 'TR1-001', 'Customer Bank - Sampath', null, null, true);
        Test.stopTest();

        Receipt_Log__c receipt = [SELECT Amount__c, Bank__c, Reference_Number__c FROM Receipt_Log__c WHERE Opportunity__c = :o.Id];
        Assert.areEqual(14337000, receipt.Amount__c);
        Assert.areEqual('Customer Bank - Sampath', receipt.Bank__c, 'Bank is the account the customer paid from');
        Assert.areEqual('Completed', [SELECT Status FROM Task WHERE Id = :followUp.Id].Status);
    }

    @IsTest
    static void aReceiptThatCannotBeSavedLeavesFollowUpPaymentOpen() {
        Opportunity o = opp();
        o.StageName = OpportunitySalesFlow.STAGE_SPA_CREATION;
        update o;
        Task followUp = give(OpportunitySalesFlow.TASK_FOLLOW_UP);
        try {
            OpportunityTaskActionController.completeWithReceipt(followUp.Id, 0, 'Credit', Date.today(), 'CEFTS', null, null, null, null, true);
            Assert.fail('a receipt without an amount is refused');
        } catch (AuraHandledException expected) {
            Assert.isTrue(expected.getMessage().contains('Amount'));
        }
        Assert.areNotEqual('Completed', [SELECT Status FROM Task WHERE Id = :followUp.Id].Status);
        Assert.areEqual(0, [SELECT COUNT() FROM Receipt_Log__c WHERE Opportunity__c = :o.Id]);
    }

    @IsTest
    static void theReceiptConfirmationFormatChecksChequeDetailsAndTheConfirmation() {
        Opportunity o = opp();
        o.StageName = OpportunitySalesFlow.STAGE_SPA_CREATION;
        update o;
        Task followUp = give(OpportunitySalesFlow.TASK_FOLLOW_UP);

        Map<String, List<Object>> refused = new Map<String, List<Object>>{
            'Payment Method' => new List<Object>{ null, 'TR1-001', null, true },
            'Cheque No.' => new List<Object>{ 'Cheque', null, 14337000, true },
            'Cheque Amount' => new List<Object>{ 'Cheque', 'CHQ-1', null, true },
            'supporting document' => new List<Object>{ 'CEFTS', 'TR1-001', null, false }
        };
        for (String expected : refused.keySet()) {
            List<Object> v = refused.get(expected);
            try {
                OpportunityTaskActionController.completeWithReceipt(followUp.Id, 14337000, 'Credit', Date.today(),
                    (String) v[0], (String) v[1], null, null, (Decimal) v[2], (Boolean) v[3]);
                Assert.fail('refused without ' + expected);
            } catch (AuraHandledException e) {
                Assert.isTrue(e.getMessage().contains(expected), e.getMessage());
            }
        }

        Test.startTest();
        OpportunityTaskActionController.completeWithReceipt(followUp.Id, 14337000, 'Credit', Date.today(),
            'Cheque', 'CHQ-1', 'Sampath - Colombo 03', null, 14337000, true);
        Test.stopTest();

        Receipt_Log__c receipt = [
            SELECT Cheque_Amount__c, Reference_Number__c, Supporting_Document_Confirmed__c, Customer_Name__c,
                   Project_Name__c, Unit_No__c, Opportunity__r.Account.Name, Opportunity__r.Project__r.Name,
                   Opportunity__r.Unit__r.Unit_Name_Code__c
            FROM Receipt_Log__c WHERE Opportunity__c = :o.Id
        ];
        Assert.areEqual(14337000, receipt.Cheque_Amount__c);
        Assert.areEqual('CHQ-1', receipt.Reference_Number__c);
        Assert.isTrue(receipt.Supporting_Document_Confirmed__c);
        Assert.areEqual(receipt.Opportunity__r.Account.Name, receipt.Customer_Name__c, 'customer comes from the booking');
        Assert.areEqual(receipt.Opportunity__r.Project__r.Name, receipt.Project_Name__c, 'project comes from the booking');
        Assert.areEqual(receipt.Opportunity__r.Unit__r.Unit_Name_Code__c, receipt.Unit_No__c, 'unit comes from the booking');
        Assert.areEqual([SELECT CurrencyIsoCode FROM Opportunity WHERE Id = :o.Id][0].get('CurrencyIsoCode'),
            [SELECT CurrencyIsoCode FROM Receipt_Log__c WHERE Opportunity__c = :o.Id][0].get('CurrencyIsoCode'),
            'the receipt is in the booking currency');
    }

    @IsTest
    static void picklistValuesAreFoundByTheirLabel() {
        Assert.areEqual('Z0', Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'));
        Assert.areEqual('Z5', Utility.getPicklistValueByLabel(Unit__c.Status__c, ' on hold '));
        try {
            Utility.getPicklistValueByLabel(Unit__c.Status__c, 'No Such Status');
            Assert.fail('an unknown label is an error, never a silent null');
        } catch (Utility.PicklistValueException expected) {
            Assert.isTrue(expected.getMessage().contains('No Such Status'));
        }
    }
}