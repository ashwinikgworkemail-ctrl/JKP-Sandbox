/**
 * BRD SW 03 - 05: On Spot discounts approved level by level (with the L2/L3 counter-amount), Special discounts and
 * Discount Masters approved by the Financial Controller, and a finalised cost sheet staying as it was finalised.
 */
@IsTest
private class DiscountFlowsTest {

    private static final String L1 = 'Senior Manager Sales';
    private static final String L2 = 'Chief Commercial Officer GMC';
    private static final String L3 = 'Sector Head GMC';

    @TestSetup
    static void setup() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            UserRole fcRole = [SELECT Id FROM UserRole WHERE DeveloperName = 'Financial_Controller_Property_Group' LIMIT 1];
            insert new List<User>{ user('dfl1', null), user('dfl2', null), user('dfl3', null), user('dffc', fcRole.Id) };
        }
        Project__c proj = new Project__c(Name = 'Discount Project', Email__c = 'projects@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
        insert proj;
        insert new List<Project_Roles__c>{
            new Project_Roles__c(Project__c = proj.Id, Roles__c = L1, User__c = byAlias('dfl1')),
            new Project_Roles__c(Project__c = proj.Id, Roles__c = L2, User__c = byAlias('dfl2')),
            new Project_Roles__c(Project__c = proj.Id, Roles__c = L3, User__c = byAlias('dfl3'))
        };
        Discount_Master__c master = new Discount_Master__c(Project__c = proj.Id);
        insert master;
        insert new List<Discount_LineItem__c>{
            new Discount_LineItem__c(Discount_Master__c = master.Id, Minimum__c = 1, Maximum__c = 1000, Roles__c = L1),
            new Discount_LineItem__c(Discount_Master__c = master.Id, Minimum__c = 1001, Maximum__c = 5000, Roles__c = L2),
            new Discount_LineItem__c(Discount_Master__c = master.Id, Minimum__c = 5001, Maximum__c = 10000, Roles__c = L3)
        };
        update new Discount_Master__c(Id = master.Id, Status__c = 'Approved', Active__c = true);

        Block__c block = new Block__c(Name = 'Discount Tower', Project__c = proj.Id);
        insert block;
        Payment_Scheme__c scheme = new Payment_Scheme__c(Name = 'Discount Plan', Project__c = proj.Id, Block__c = block.Id, IsStandard__c = true);
        insert scheme;
        insert new Opportunity(Name = 'Discount Booking', StageName = 'Negotiation', CloseDate = Date.today().addDays(30),
            Project__c = proj.Id, CurrencyIsoCode = 'LKR');
    }

    private static User user(String alias, Id roleId) {
        Profile p = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1];
        String unique = alias + String.valueOf(Crypto.getRandomInteger()).replace('-', '').left(6);
        return new User(ProfileId = p.Id, UserRoleId = roleId, LastName = 'Approver ' + alias, Alias = alias,
            Email = unique + '@example.com', Username = unique + '@example.com.jkpdisc', EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US', TimeZoneSidKey = 'Asia/Colombo');
    }

    private static Id byAlias(String alias) {
        return [SELECT Id FROM User WHERE Alias = :alias AND LastName LIKE 'Approver%' LIMIT 1].Id;
    }

    private static Cost_Sheet__c sheet(Decimal discount, String type) {
        Opportunity o = [SELECT Id FROM Opportunity WHERE Name = 'Discount Booking'];
        Cost_Sheet__c cs = new Cost_Sheet__c(Opportunity__c = o.Id, Discount_Amount__c = discount, Discount_Type__c = type,
            Payment_Scheme__c = [SELECT Id FROM Payment_Scheme__c WHERE Name = 'Discount Plan'].Id);
        insert cs;
        return cs;
    }

    private static Cost_Sheet__c reload(Id csId) {
        return [SELECT Id, Discount_Approval_Status__c, Approval_Level__c, Required_Approval_Levels__c, Next_Approver__c,
                       Discount_Amount__c, Counter_Discount_Amount__c, Senior_Manager_Sales_Approval_Status__c,
                       Chief_Commercial_Approval_Status__c, Discount_Type__c
                FROM Cost_Sheet__c WHERE Id = :csId];
    }

    @IsTest
    static void onSpotGoesLevelByLevelAndAnL2CounterApproves() {
        Cost_Sheet__c cs = sheet(3000, CostSheetDiscount.TYPE_ON_SPOT);
        Assert.isTrue(CostSheetDiscount.start(cs.Id));
        cs = reload(cs.Id);
        Assert.areEqual(CostSheetDiscount.STATUS_PENDING, cs.Discount_Approval_Status__c);
        Assert.areEqual(2, cs.Required_Approval_Levels__c, '3,000 falls in the second slab');
        Assert.areEqual(byAlias('dfl1'), cs.Next_Approver__c, 'level 1 first');
        Assert.isFalse(CostSheetDiscount.isApproved(cs));

        Test.startTest();
        System.runAs(new User(Id = byAlias('dfl1'))) {
            Assert.isTrue(CostSheetDiscountController.getDecision(cs.Id).canDecide);
            CostSheetDiscountController.decide(cs.Id, true, null, 'fine');
        }
        Test.stopTest();   // the queueable sends it on to level 2

        cs = reload(cs.Id);
        Assert.areEqual(2, cs.Approval_Level__c);
        Assert.areEqual(byAlias('dfl2'), cs.Next_Approver__c);

        System.runAs(new User(Id = byAlias('dfl2'))) {
            try {
                CostSheetDiscount.decide(cs.Id, false, null, 'no');
                Assert.fail('L2 cannot reject without the amount it approves');
            } catch (CostSheetDiscount.DiscountException expected) {
                Assert.isTrue(expected.getMessage().contains('approve'), expected.getMessage());
            }
            CostSheetDiscount.decide(cs.Id, false, 800, 'too much');
        }
        Assert.areEqual(800, reload(cs.Id).Counter_Discount_Amount__c);
        CostSheetDiscount.applyCounter(cs.Id);
        cs = reload(cs.Id);
        Assert.areEqual(CostSheetDiscount.STATUS_APPROVED, cs.Discount_Approval_Status__c, '800 needs only level 1, already through');
        Assert.areEqual(800, cs.Discount_Amount__c);
        Assert.isNull(CostSheetDiscount.notApprovedReason(cs));
    }

    @IsTest
    static void aLevelOneRejectionEndsTheRequest() {
        Cost_Sheet__c cs = sheet(500, CostSheetDiscount.TYPE_ON_SPOT);
        CostSheetDiscount.start(cs.Id);
        System.runAs(new User(Id = byAlias('dfl1'))) {
            CostSheetDiscount.decide(cs.Id, false, null, 'no');
        }
        cs = reload(cs.Id);
        Assert.areEqual(CostSheetDiscount.STATUS_REJECTED, cs.Discount_Approval_Status__c);
        Assert.isTrue(CostSheetDiscount.notApprovedReason(cs).contains('rejected'));
    }

    @IsTest
    static void specialAndNoDiscountNeedNoApprovalAndOnlyOneMasterIsActive() {
        Cost_Sheet__c special = sheet(2000, CostSheetDiscount.TYPE_SPECIAL);
        Cost_Sheet__c none = sheet(0, null);
        Assert.isFalse(CostSheetDiscount.start(special.Id));
        Assert.isFalse(CostSheetDiscount.start(none.Id));
        Assert.areEqual(CostSheetDiscount.STATUS_APPROVED, reload(special.Id).Discount_Approval_Status__c);
        Assert.areEqual(CostSheetDiscount.STATUS_NOT_REQUIRED, reload(none.Id).Discount_Approval_Status__c);

        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'Discount Project'].Id;
        Assert.isTrue(CostSheetDiscount.onSpotAvailable(projectId));
        Assert.areEqual(3, CostSheetDiscount.activeSlabs(projectId).size());
        Assert.areEqual(3, CostSheetDiscount.levelsFor(CostSheetDiscount.activeSlabs(projectId), 7000));

        Discount_Master__c second = new Discount_Master__c(Project__c = projectId);
        insert second;
        Assert.areEqual(OpportunitySalesFlow.userForRoles(DiscountGovernance.FC_ROLES),
            [SELECT Next_Approver__c FROM Discount_Master__c WHERE Id = :second.Id].Next_Approver__c, 'the Financial Controller approves');
        second.Active__c = true;
        Database.SaveResult notApproved = Database.update(second, false);
        Assert.isFalse(notApproved.isSuccess(), 'active only once approved');
        second.Status__c = 'Approved';
        Database.SaveResult clash = Database.update(second, false);
        Assert.isFalse(clash.isSuccess(), 'one active per project');

        // A slab change on the approved master sends it back to Draft
        Discount_Master__c active = [SELECT Id FROM Discount_Master__c WHERE Project__c = :projectId AND Active__c = true];
        update new Discount_LineItem__c(Id = [SELECT Id FROM Discount_LineItem__c WHERE Discount_Master__c = :active.Id LIMIT 1].Id,
            Maximum__c = 900);
        Discount_Master__c reopened = [SELECT Status__c, Active__c FROM Discount_Master__c WHERE Id = :active.Id];
        Assert.areEqual('Draft', reopened.Status__c);
        Assert.isFalse(reopened.Active__c);
    }

    @IsTest
    static void aDiscountFlowAppliesOnlyWithinItsDates() {
        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'Discount Project'].Id;
        Discount_Master__c current = [SELECT Id FROM Discount_Master__c WHERE Project__c = :projectId AND Active__c = true];

        // New dates on an approved flow need a new approval
        update new Discount_Master__c(Id = current.Id, Start_Date__c = Date.today().addDays(-30), End_Date__c = Date.today().addDays(-1));
        Discount_Master__c reopened = [SELECT Status__c, Active__c FROM Discount_Master__c WHERE Id = :current.Id];
        Assert.areEqual('Draft', reopened.Status__c);
        Assert.isFalse(reopened.Active__c);
        update new Discount_Master__c(Id = current.Id, Status__c = 'Approved', Active__c = true);
        Assert.isFalse(CostSheetDiscount.onSpotAvailable(projectId), 'a flow that has ended gives no On Spot discount');

        Discount_Master__c next = new Discount_Master__c(Project__c = projectId);
        insert next;
        Database.SaveResult noStart = Database.update(new Discount_Master__c(Id = next.Id, Status__c = 'Pending'), false);
        Assert.isFalse(noStart.isSuccess(), 'the Start Date is needed to send it for approval');
        Database.SaveResult backwards = Database.update(new Discount_Master__c(Id = next.Id,
            Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(-5)), false);
        Assert.isFalse(backwards.isSuccess(), 'the End Date cannot be before the Start Date');

        update new Discount_Master__c(Id = next.Id, Start_Date__c = Date.today());
        insert new Discount_LineItem__c(Discount_Master__c = next.Id, Minimum__c = 1, Maximum__c = 9000, Roles__c = L1);
        update new Discount_Master__c(Id = next.Id, Status__c = 'Approved', Active__c = true);
        Assert.isTrue(CostSheetDiscount.onSpotAvailable(projectId), 'the flow in force today applies');
        Assert.areEqual(1, CostSheetDiscount.activeSlabs(projectId).size(), 'the slabs of the flow in force');

        Discount_Master__c overlapping = new Discount_Master__c(Project__c = projectId, Start_Date__c = Date.today().addDays(10));
        insert overlapping;
        Database.SaveResult clash = Database.update(new Discount_Master__c(Id = overlapping.Id, Status__c = 'Approved', Active__c = true), false);
        Assert.isFalse(clash.isSuccess(), 'the open-ended flow already covers those dates');
    }

    @IsTest
    static void theCostSheetDocumentIsOnlyMadeForAnApprovedSheet() {
        Cost_Sheet__c cs = sheet(3000, CostSheetDiscount.TYPE_ON_SPOT);
        CostSheetDiscount.start(cs.Id);
        Id oppId = [SELECT Id FROM Opportunity WHERE Name = 'Discount Booking'].Id;
        DocGenController.GenerateResult result = DocGenController.generateCostSheetLetter(oppId, cs.Id);
        Assert.isFalse(result.isSuccess, 'a discount awaiting approval does not go to the customer');
        Assert.isTrue(result.errorMessage.contains('approved cost sheet'), result.errorMessage);
    }

    @IsTest
    static void aSpecialDiscountIsRecordedThroughItsApproval() {
        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'Discount Project'].Id;
        Special_Discount__c sd = new Special_Discount__c(Project__c = projectId, Discount_Type__c = 'Percentage',
            Discount_Percentage__c = 5, Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(30));
        insert sd;
        sd = [SELECT Id, Status__c, Next_Approver__c, OwnerId FROM Special_Discount__c WHERE Id = :sd.Id];
        Assert.areEqual('Draft', sd.Status__c);
        Assert.areEqual(OpportunitySalesFlow.userForRoles(DiscountGovernance.FC_ROLES), sd.Next_Approver__c);

        Database.SaveResult noUnits = Database.update(new Special_Discount__c(Id = sd.Id, Status__c = 'Pending Approval'), false);
        Assert.isFalse(noUnits.isSuccess(), 'not without units');

        // Tag a unit and submit: the approval row opens; the units are then fixed
        Block__c block = [SELECT Id FROM Block__c WHERE Name = 'Discount Tower'];
        Floor__c floor = new Floor__c(Floor_No__c = 1, Block__c = block.Id, Project__c = projectId);
        insert floor;
        List<Unit__c> units = new List<Unit__c>{
            new Unit__c(Unit_Name_Code__c = 'SD-101', Floor__c = floor.Id, Material_Code__c = 'MAT-SD-101', Sales_Organization__c = '5055'),
            new Unit__c(Unit_Name_Code__c = 'SD-102', Floor__c = floor.Id, Material_Code__c = 'MAT-SD-102', Sales_Organization__c = '5055')
        };
        insert units;
        insert new Special_Discount_Unit__c(Special_Discount__c = sd.Id, Unit__c = units[0].Id);
        update new Special_Discount__c(Id = sd.Id, Status__c = 'Pending Approval');
        Assert.areEqual(1, [SELECT COUNT() FROM Special_Discount_Approval__c WHERE Special_Discount__c = :sd.Id AND Status__c = 'Pending']);
        Database.SaveResult locked = Database.insert(new Special_Discount_Unit__c(Special_Discount__c = sd.Id, Unit__c = units[1].Id), false);
        Assert.isFalse(locked.isSuccess(), 'units are fixed while it is with the approver');
        update new Special_Discount__c(Id = sd.Id, Status__c = 'Approved');
        Assert.areEqual('Approved', [SELECT Status__c FROM Special_Discount_Approval__c WHERE Special_Discount__c = :sd.Id].Status__c);
        Assert.isNotNull(CostSheetDiscount.specialFor(units[0].Id, Date.today()), 'the approved discount applies to its unit');
        Assert.areEqual(50, CostSheetDiscount.specialAmount(CostSheetDiscount.specialFor(units[0].Id, Date.today()), 1000, 'LKR'));
    }

    @IsTest
    static void theRecordedApprovalRowFollowsTheDecision() {
        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'Discount Project'].Id;
        Special_Discount__c sd = new Special_Discount__c(Project__c = projectId, Discount_Type__c = 'Percentage',
            Discount_Percentage__c = 5, Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(30));
        insert sd;
        sd = [SELECT Id, Status__c, Next_Approver__c, OwnerId FROM Special_Discount__c WHERE Id = :sd.Id];

        // Recorded through the status moves the approval process makes
        DiscountGovernance.afterSpecial(
            new List<Special_Discount__c>{ new Special_Discount__c(Id = sd.Id, Status__c = 'Pending Approval', Next_Approver__c = sd.Next_Approver__c, OwnerId = sd.OwnerId) },
            new Map<Id, Special_Discount__c>{ sd.Id => new Special_Discount__c(Id = sd.Id, Status__c = 'Draft') });
        Special_Discount_Approval__c row = [SELECT Status__c, User__c, Approval_Level__c FROM Special_Discount_Approval__c WHERE Special_Discount__c = :sd.Id];
        Assert.areEqual('Pending', row.Status__c);
        Assert.areEqual(1, row.Approval_Level__c);

        update new Special_Discount__c(Id = sd.Id, Status__c = 'Approved');
        DiscountGovernance.afterSpecial(
            new List<Special_Discount__c>{ new Special_Discount__c(Id = sd.Id, Status__c = 'Approved', OwnerId = sd.OwnerId) },
            new Map<Id, Special_Discount__c>{ sd.Id => new Special_Discount__c(Id = sd.Id, Status__c = 'Pending Approval') });
        Assert.areEqual('Approved', [SELECT Status__c FROM Special_Discount_Approval__c WHERE Id = :row.Id].Status__c);
        Assert.isNotNull([SELECT Approved_Date__c FROM Special_Discount__c WHERE Id = :sd.Id].Approved_Date__c);
    }

    @IsTest
    static void theDecisionPanelOnlyActsForTheApproverHoldingIt() {
        Cost_Sheet__c cs = sheet(500, CostSheetDiscount.TYPE_ON_SPOT);
        CostSheetDiscount.start(cs.Id);
        CostSheetDiscount.Decision d = CostSheetDiscountController.getDecision(cs.Id);
        Assert.isFalse(d.canDecide, 'the running user does not hold it');
        Assert.areEqual(1, d.level);
        try {
            CostSheetDiscountController.decide(cs.Id, true, null, null);
            Assert.fail('only the approver holding it');
        } catch (AuraHandledException expected) {
            Assert.isTrue(true);
        }
    }

    @IsTest
    static void aFinalisedSheetStaysAsFinalisedAndAgedRequestsAreReminded() {
        Cost_Sheet__c cs = sheet(0, null);
        update new Cost_Sheet__c(Id = cs.Id, finalize_CostSheet__c = true);
        Database.SaveResult edit = Database.update(new Cost_Sheet__c(Id = cs.Id, Discount_Amount__c = 10), false);
        Assert.isFalse(edit.isSuccess(), 'read-only once finalised');
        Database.SaveResult undo = Database.update(new Cost_Sheet__c(Id = cs.Id, finalize_CostSheet__c = false), false);
        Assert.isFalse(undo.isSuccess(), 'un-finalising needs the permission');

        Cost_Sheet__c waiting = sheet(500, CostSheetDiscount.TYPE_ON_SPOT);
        CostSheetDiscount.start(waiting.Id);
        update new Cost_Sheet__c(Id = waiting.Id, Approval_Pending_Since__c = System.now().addDays(-3));
        Test.startTest();
        Assert.areEqual(1, CostSheetDiscount.remindAgedApprovers());
        new CostSheetDiscountReminder().execute(null);
        Test.stopTest();
    }
}