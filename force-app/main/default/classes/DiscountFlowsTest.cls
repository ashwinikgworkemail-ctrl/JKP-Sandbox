/**
 * BRD SW 03 - 05: On Spot discounts approved level by level (with the L2/L3 counter-amount), Special discounts and
 * Discount Masters approved by the Financial Controller, and a finalised cost sheet staying as it was finalised.
 * The approvers are users without admin rights: an admin may submit anything, which hides a wrong submitter.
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
            List<User> approvers = new List<User>{ user('dfl1', null), user('dfl2', null), user('dfl3', null), user('dffc', fcRole.Id) };
            insert approvers;
            PermissionSet access = new PermissionSet(Name = 'Discount_Flows_Test', Label = 'Discount Flows Test');
            insert access;
            List<ObjectPermissions> rights = new List<ObjectPermissions>();
            for (String objectName : new List<String>{ 'Cost_Sheet__c', 'Special_Discount__c', 'Discount_Master__c' }) {
                rights.add(new ObjectPermissions(ParentId = access.Id, SobjectType = objectName, PermissionsRead = true, PermissionsEdit = true));
            }
            insert rights;
            List<PermissionSetAssignment> assignments = new List<PermissionSetAssignment>();
            for (User approver : approvers) {
                assignments.add(new PermissionSetAssignment(PermissionSetId = access.Id, AssigneeId = approver.Id));
            }
            insert assignments;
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
        Profile p = [SELECT Id FROM Profile WHERE Name = 'Standard User' LIMIT 1];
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

    /** The user the open approval request of this record waits for; null when none is open. */
    private static Id waitingFor(Id recordId) {
        List<ProcessInstanceWorkitem> items = [SELECT ActorId FROM ProcessInstanceWorkitem WHERE ProcessInstance.TargetObjectId = :recordId];
        return items.isEmpty() ? null : items[0].ActorId;
    }

    /** The steps Approval History shows for this record, oldest request first: "step name: status". */
    private static List<String> history(Id recordId) {
        List<String> steps = new List<String>();
        for (ProcessInstanceNode step : [
            SELECT ProcessNodeName, NodeStatus FROM ProcessInstanceNode WHERE ProcessInstance.TargetObjectId = :recordId ORDER BY Id
        ]) {
            steps.add(step.ProcessNodeName + ': ' + step.NodeStatus);
        }
        return steps;
    }

    private static void submit(Id recordId) {
        Approval.ProcessSubmitRequest request = new Approval.ProcessSubmitRequest();
        request.setObjectId(recordId);
        request.setComments('please approve');
        Assert.isTrue(Approval.process(request).isSuccess());
    }

    /** Approve or Reject with the standard button, as the user the request waits for. */
    private static void standardButton(Id recordId, String action, String comments) {
        ProcessInstanceWorkitem item = [SELECT Id, ActorId FROM ProcessInstanceWorkitem WHERE ProcessInstance.TargetObjectId = :recordId];
        System.runAs(new User(Id = item.ActorId)) {
            Approval.ProcessWorkitemRequest request = new Approval.ProcessWorkitemRequest();
            request.setWorkitemId(item.Id);
            request.setAction(action);
            request.setComments(comments);
            Assert.isTrue(Approval.process(request).isSuccess());
        }
    }

    private static void approveAs(String alias, Id costSheetId) {
        System.runAs(new User(Id = byAlias(alias))) {
            CostSheetDiscountController.decide(costSheetId, true, null, 'fine');
        }
    }

    @IsTest
    static void threeLevelsAreThreeStepsOfOneRequest() {
        Cost_Sheet__c cs = sheet(7000, CostSheetDiscount.TYPE_ON_SPOT);
        Assert.isTrue(CostSheetDiscount.start(cs.Id), 'saving the cost sheet starts its approval');
        Assert.areEqual(3, reload(cs.Id).Required_Approval_Levels__c, '7,000 falls in the third slab');

        Assert.areEqual(byAlias('dfl1'), waitingFor(cs.Id));
        approveAs('dfl1', cs.Id);
        Assert.areEqual(2, reload(cs.Id).Approval_Level__c);
        Assert.areEqual(byAlias('dfl2'), waitingFor(cs.Id), 'level 2 only after level 1');
        standardButton(cs.Id, 'Approve', 'fine');
        Assert.areEqual(byAlias('dfl3'), waitingFor(cs.Id), 'level 3 only after level 2');
        Assert.isFalse(CostSheetDiscount.isApproved(reload(cs.Id)));
        approveAs('dfl3', cs.Id);

        Assert.areEqual(CostSheetDiscount.STATUS_APPROVED, reload(cs.Id).Discount_Approval_Status__c);
        Assert.isNull(waitingFor(cs.Id));
        Assert.areEqual(1, [SELECT COUNT() FROM ProcessInstance WHERE TargetObjectId = :cs.Id], 'one request');
        Assert.areEqual(new List<String>{ 'Level 1 Approval: Approved', 'Level 2 Approval: Approved', 'Level 3 Approval: Approved' }, history(cs.Id));
    }

    @IsTest
    static void oneLevelIsOneStep() {
        Cost_Sheet__c cs = sheet(500, CostSheetDiscount.TYPE_ON_SPOT);
        CostSheetDiscount.start(cs.Id);
        approveAs('dfl1', cs.Id);
        Assert.areEqual(CostSheetDiscount.STATUS_APPROVED, reload(cs.Id).Discount_Approval_Status__c);
        Assert.isNull(waitingFor(cs.Id), 'the first slab needs level 1 only');
        Assert.areEqual(new List<String>{ 'Level 1 Approval: Approved' }, history(cs.Id));
    }

    @IsTest
    static void anL2CounterThatStillNeedsL3GoesOnToL3() {
        Cost_Sheet__c cs = sheet(7000, CostSheetDiscount.TYPE_ON_SPOT);
        CostSheetDiscount.start(cs.Id);
        approveAs('dfl1', cs.Id);
        Test.startTest();
        System.runAs(new User(Id = byAlias('dfl2'))) {
            CostSheetDiscount.decide(cs.Id, false, 6000, 'this much');
        }
        Test.stopTest();   // the queueable, still as the level 2 approver, sends the counter-amount on

        cs = reload(cs.Id);
        Assert.areEqual(6000, cs.Discount_Amount__c);
        Assert.areEqual(3, cs.Approval_Level__c);
        Assert.areEqual(byAlias('dfl3'), waitingFor(cs.Id), 'levels 1 and 2 are not asked again');
        approveAs('dfl3', cs.Id);
        Assert.areEqual(CostSheetDiscount.STATUS_APPROVED, reload(cs.Id).Discount_Approval_Status__c);
        Assert.areEqual(new List<String>{ 'Level 1 Approval: Approved', 'Level 2 Approval: Rejected', 'Level 3 Approval: Approved' }, history(cs.Id));
    }

    @IsTest
    static void aCounterThatCannotGoOnChangesNothingOnTheSheet() {
        Cost_Sheet__c cs = sheet(7000, CostSheetDiscount.TYPE_ON_SPOT);
        CostSheetDiscount.start(cs.Id);
        approveAs('dfl1', cs.Id);
        // Level 3 loses its approver while the request is with level 2
        delete [SELECT Id FROM Project_Roles__c WHERE Roles__c = :L3];
        Test.startTest();
        System.runAs(new User(Id = byAlias('dfl2'))) {
            CostSheetDiscount.decide(cs.Id, false, 6000, 'this much');
        }
        Test.stopTest();

        cs = reload(cs.Id);
        Assert.areEqual(7000, cs.Discount_Amount__c, 'the new amount is not half applied');
        Assert.areEqual(2, cs.Approval_Level__c);
        Assert.isNull(waitingFor(cs.Id));
        Assert.isFalse(CostSheetDiscount.isApproved(cs), 'and the sheet cannot be finalised');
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

        System.runAs(new User(Id = byAlias('dfl1'))) {
            Assert.isTrue(CostSheetDiscountController.getDecision(cs.Id).canDecide);
            CostSheetDiscountController.decide(cs.Id, true, null, 'fine');
        }
        cs = reload(cs.Id);
        Assert.areEqual(2, cs.Approval_Level__c);
        Assert.areEqual(byAlias('dfl2'), cs.Next_Approver__c);

        Test.startTest();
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
        Test.stopTest();   // the queueable puts the counter-amount through the check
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
    static void aSpecialDiscountAppliesOnceTheFinancialControllerApproves() {
        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'Discount Project'].Id;
        Special_Discount__c sd = new Special_Discount__c(Project__c = projectId, Discount_Type__c = 'Percentage',
            Discount_Percentage__c = 5, Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(30));
        insert sd;
        sd = [SELECT Id, Status__c, Next_Approver__c, OwnerId FROM Special_Discount__c WHERE Id = :sd.Id];
        Assert.areEqual('Draft', sd.Status__c);
        Assert.areEqual(OpportunitySalesFlow.userForRoles(DiscountGovernance.FC_ROLES), sd.Next_Approver__c);
        update new Special_Discount__c(Id = sd.Id, Next_Approver__c = byAlias('dffc'));

        try {
            submit(sd.Id);
            Assert.fail('not without units');
        } catch (DmlException expected) {
            Assert.isTrue(expected.getMessage().contains('Tag the units'), expected.getMessage());
        }

        // Tag a unit and submit: the units are then fixed
        Block__c block = [SELECT Id FROM Block__c WHERE Name = 'Discount Tower'];
        Floor__c floor = new Floor__c(Floor_No__c = 1, Block__c = block.Id, Project__c = projectId);
        insert floor;
        List<Unit__c> units = new List<Unit__c>{
            new Unit__c(Unit_Name_Code__c = 'SD-101', Floor__c = floor.Id, Material_Code__c = 'MAT-SD-101', Sales_Organization__c = '5055'),
            new Unit__c(Unit_Name_Code__c = 'SD-102', Floor__c = floor.Id, Material_Code__c = 'MAT-SD-102', Sales_Organization__c = '5055')
        };
        insert units;
        insert new Special_Discount_Unit__c(Special_Discount__c = sd.Id, Unit__c = units[0].Id);
        submit(sd.Id);
        Assert.areEqual('Pending Approval', [SELECT Status__c FROM Special_Discount__c WHERE Id = :sd.Id].Status__c);
        Assert.areEqual(byAlias('dffc'), waitingFor(sd.Id));
        Assert.isNull(CostSheetDiscount.specialFor(units[0].Id, Date.today()), 'not before it is approved');
        Database.SaveResult locked = Database.insert(new Special_Discount_Unit__c(Special_Discount__c = sd.Id, Unit__c = units[1].Id), false);
        Assert.isFalse(locked.isSuccess(), 'units are fixed while it is with the approver');

        standardButton(sd.Id, 'Approve', 'agreed');
        sd = [SELECT Status__c, Approved_by__c, Approved_Date__c FROM Special_Discount__c WHERE Id = :sd.Id];
        Assert.areEqual('Approved', sd.Status__c);
        Assert.areEqual(byAlias('dffc'), sd.Approved_by__c);
        Assert.isNotNull(sd.Approved_Date__c);
        Assert.areEqual(new List<String>{ 'Financial Controller Approval: Approved' }, history(sd.Id));
        Assert.isNotNull(CostSheetDiscount.specialFor(units[0].Id, Date.today()), 'the approved discount applies to its unit');
        Assert.areEqual(50, CostSheetDiscount.specialAmount(CostSheetDiscount.specialFor(units[0].Id, Date.today()), 1000, 'LKR'));
    }

    @IsTest
    static void aRejectedSpecialDiscountShowsTheReasonAndCanBeSentAgain() {
        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'Discount Project'].Id;
        Special_Discount__c sd = new Special_Discount__c(Project__c = projectId, Discount_Type__c = 'Percentage', Next_Approver__c = byAlias('dffc'),
            Discount_Percentage__c = 5, Start_Date__c = Date.today(), End_Date__c = Date.today().addDays(30));
        insert sd;
        Floor__c floor = new Floor__c(Floor_No__c = 1, Block__c = [SELECT Id FROM Block__c WHERE Name = 'Discount Tower'].Id, Project__c = projectId);
        insert floor;
        Unit__c unit = new Unit__c(Unit_Name_Code__c = 'SD-201', Floor__c = floor.Id, Material_Code__c = 'MAT-SD-201', Sales_Organization__c = '5055');
        insert unit;
        insert new Special_Discount_Unit__c(Special_Discount__c = sd.Id, Unit__c = unit.Id);

        submit(sd.Id);
        standardButton(sd.Id, 'Reject', 'too high');
        Assert.areEqual('Rejected', [SELECT Status__c FROM Special_Discount__c WHERE Id = :sd.Id].Status__c);
        Assert.areEqual('too high', [SELECT Comments FROM ProcessInstanceStep
            WHERE ProcessInstance.TargetObjectId = :sd.Id AND StepStatus = 'Rejected'].Comments, 'the reason is in Approval History');
        submit(sd.Id);
        standardButton(sd.Id, 'Approve', 'now fine');
        Assert.areEqual('Approved', [SELECT Status__c FROM Special_Discount__c WHERE Id = :sd.Id].Status__c);
        Assert.areEqual(new List<String>{ 'Financial Controller Approval: Rejected', 'Financial Controller Approval: Approved' }, history(sd.Id));
    }

    /** Units of Discount Tower with these codes, in this order. */
    private static List<Id> newUnits(List<String> codes) {
        Floor__c floor = new Floor__c(Floor_No__c = 1, Block__c = [SELECT Id FROM Block__c WHERE Name = 'Discount Tower'].Id,
            Project__c = [SELECT Id FROM Project__c WHERE Name = 'Discount Project'].Id);
        insert floor;
        List<Unit__c> units = new List<Unit__c>();
        for (String code : codes) {
            units.add(new Unit__c(Unit_Name_Code__c = code, Floor__c = floor.Id, Material_Code__c = 'MAT-' + code, Sales_Organization__c = '5055'));
        }
        insert units;
        List<Id> ids = new List<Id>();
        for (Unit__c unit : units) {
            ids.add(unit.Id);
        }
        return ids;
    }

    /** A Draft special discount for these units, valid from and to so many days from today. */
    private static Id offer(String name, Integer fromDay, Integer toDay, List<Id> unitIds) {
        Special_Discount__c sd = new Special_Discount__c(Special_Discount_Name__c = name, Discount_Type__c = 'Percentage', Discount_Percentage__c = 5,
            Project__c = [SELECT Id FROM Project__c WHERE Name = 'Discount Project'].Id, Next_Approver__c = byAlias('dffc'),
            Start_Date__c = Date.today().addDays(fromDay), End_Date__c = Date.today().addDays(toDay));
        insert sd;
        List<Special_Discount_Unit__c> tags = new List<Special_Discount_Unit__c>();
        for (Id unitId : unitIds) {
            tags.add(new Special_Discount_Unit__c(Special_Discount__c = sd.Id, Unit__c = unitId));
        }
        insert tags;
        return sd.Id;
    }

    /** Why this special discount cannot be submitted. */
    private static String whyNotSubmitted(Id offerId) {
        try {
            submit(offerId);
        } catch (DmlException refused) {
            Assert.areEqual('Draft', [SELECT Status__c FROM Special_Discount__c WHERE Id = :offerId].Status__c);
            return refused.getMessage();
        }
        Assert.fail('it should not have been submitted');
        return null;
    }

    private static void assertRefused(String reason, Boolean isSuccess, List<Database.Error> errors) {
        Assert.isFalse(isSuccess, reason);
        Assert.isTrue(errors[0].getMessage().contains(reason), errors[0].getMessage());
    }

    /** A second special discount for a unit is refused when it shares a day with one that is approved or with the approver. */
    @IsTest
    static void aUnitIsInOnlyOneSpecialDiscountAtATime() {
        List<Id> units = newUnits(new List<String>{ 'SD-301', 'SD-302' });
        Id first = offer('First Offer', 0, 30, new List<Id>{ units[0] });
        update new Special_Discount__c(Id = first, Status__c = 'Approved');
        Id second = offer('Second Offer', 30, 60, units);
        Id third = offer('Third Offer', 40, 50, new List<Id>{ units[1] });

        Test.startTest();
        String reason = whyNotSubmitted(second);
        Assert.isTrue(reason.contains(': SD-301 in SD-') && reason.contains(' First Offer (approved, ' + CommissionFormat.dateText(Date.today())
            + ' to ' + CommissionFormat.dateText(Date.today().addDays(30)) + ')'), 'names the unit, the other discount and its dates: ' + reason);
        Assert.isFalse(reason.contains('SD-302'), 'only the unit that is taken: ' + reason);

        update new Special_Discount__c(Id = second, Start_Date__c = Date.today().addDays(31));
        submit(second);   // from the day after the first one ends

        reason = whyNotSubmitted(third);
        Assert.isTrue(reason.contains(': SD-302 in SD-') && reason.contains(' Second Offer (pending approval, '), 'waiting counts as well: ' + reason);
        update new Special_Discount__c(Id = second, Status__c = 'Cancelled');
        submit(third);    // a cancelled one gives its units back
        Test.stopTest();
        Assert.areEqual('Pending Approval', [SELECT Status__c FROM Special_Discount__c WHERE Id = :third].Status__c);
    }

    /** Not even an admin can give a unit two special discounts for the same days: by the dates, the units or the status. */
    @IsTest
    static void anAdminCannotGiveAUnitTwoSpecialDiscountsEither() {
        List<Id> units = newUnits(new List<String>{ 'SD-401', 'SD-402', 'SD-403' });
        Id first = offer('First Offer', 0, 30, new List<Id>{ units[0] });
        Id second = offer('Second Offer', 31, 60, new List<Id>{ units[0] });
        Id third = offer('Third Offer', 0, 60, new List<Id>{ units[1] });
        update new List<Special_Discount__c>{ new Special_Discount__c(Id = first, Status__c = 'Approved'),
            new Special_Discount__c(Id = second, Status__c = 'Approved'), new Special_Discount__c(Id = third, Status__c = 'Approved') };

        Test.startTest();
        String reason = 'SD-401 in SD-';
        Database.SaveResult result = Database.update(new Special_Discount__c(Id = first, End_Date__c = Date.today().addDays(31)), false);
        assertRefused(reason, result.isSuccess(), result.getErrors());

        try {
            SpecialDiscountUnitController.saveUnits(third, new List<Id>{ units[0] });
            Assert.fail('SD-401 is in two others already');
        } catch (AuraHandledException refused) {
            Assert.isTrue(refused.getMessage().contains(reason) && refused.getMessage().contains('First Offer')
                && refused.getMessage().contains('Second Offer'), 'the unit screen says why: ' + refused.getMessage());
        }
        Assert.areEqual(1, SpecialDiscountUnitController.saveUnits(third, new List<Id>{ units[2] }), 'a free unit can be added');

        update new Special_Discount__c(Id = first, Status__c = 'Cancelled');
        update new Special_Discount__c(Id = second, Start_Date__c = Date.today());
        result = Database.update(new Special_Discount__c(Id = first, Status__c = 'Approved'), false);
        assertRefused(reason, result.isSuccess(), result.getErrors());
        Test.stopTest();
    }

    /** Once approved it is closed to everyone, its owner and the approver included, except the two admin profiles. */
    @IsTest
    static void onlyAnAdminChangesAnApprovedSpecialDiscount() {
        List<User> admins = new List<User>{ user('dfadm', null), user('dfsys', null) };
        admins[0].ProfileId = [SELECT Id FROM Profile WHERE Name = 'JKP - Admin'].Id;
        admins[1].ProfileId = [SELECT Id FROM Profile WHERE Name = 'System Administrator' AND PermissionsModifyAllData = true LIMIT 1].Id;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert admins;
        }
        List<Id> units = newUnits(new List<String>{ 'SD-501', 'SD-502', 'SD-503' });
        Id offerId = offer('Approved Offer', 0, 30, new List<Id>{ units[0] });
        update new Special_Discount__c(Id = offerId, OwnerId = byAlias('dffc'));   // the owner may delete it as well
        submit(offerId);
        standardButton(offerId, 'Approve', 'agreed');
        Id tagId = [SELECT Id FROM Special_Discount_Unit__c WHERE Special_Discount__c = :offerId].Id;

        Test.startTest();
        System.runAs(new User(Id = byAlias('dffc'))) {
            String reason = 'Only an admin can change it';
            for (Special_Discount__c change : new List<Special_Discount__c>{ new Special_Discount__c(Id = offerId, Discount_Percentage__c = 50),
                    new Special_Discount__c(Id = offerId, End_Date__c = Date.today().addDays(300)), new Special_Discount__c(Id = offerId, Status__c = 'Cancelled') }) {
                Database.SaveResult changed = Database.update(change, false);
                assertRefused(reason, changed.isSuccess(), changed.getErrors());
            }
            Database.DeleteResult deleted = Database.delete(offerId, false);
            assertRefused(reason, deleted.isSuccess(), deleted.getErrors());
            Database.SaveResult added = Database.insert(new Special_Discount_Unit__c(Special_Discount__c = offerId, Unit__c = units[1]), false);
            assertRefused(reason, added.isSuccess(), added.getErrors());
            deleted = Database.delete(tagId, false);
            assertRefused(reason, deleted.isSuccess(), deleted.getErrors());
        }
        for (Integer i = 0; i < admins.size(); i++) {
            System.runAs(admins[i]) {
                update new Special_Discount__c(Id = offerId, Discount_Percentage__c = 7 + i);
                insert new Special_Discount_Unit__c(Special_Discount__c = offerId, Unit__c = units[1 + i]);
            }
            Special_Discount__c sd = [SELECT Status__c, Discount_Percentage__c FROM Special_Discount__c WHERE Id = :offerId];
            Assert.areEqual('Approved', sd.Status__c, 'no new approval is needed');
            Assert.areEqual(7 + i, sd.Discount_Percentage__c);
        }
        System.runAs(admins[0]) {
            delete new Special_Discount_Unit__c(Id = tagId);
            delete new Special_Discount__c(Id = offerId);
        }
        Test.stopTest();
        Assert.areEqual(0, [SELECT COUNT() FROM Special_Discount__c WHERE Id = :offerId]);
    }

    /** The unit screen offers the units of the project's towers that are not in this special discount yet. */
    @IsTest
    static void theUnitScreenOffersTheUnitsThatAreNotTaggedYet() {
        List<Id> units = newUnits(new List<String>{ 'SD-601', 'SD-602' });
        Id offerId = offer('Screen Offer', 0, 30, new List<Id>{ units[0] });
        Id towerId = [SELECT Id FROM Block__c WHERE Name = 'Discount Tower'].Id;
        SpecialDiscountUnitController.InitialDataResponse filters = SpecialDiscountUnitController.getInitialData(offerId);
        Assert.areEqual(2, filters.blockOptions.size(), 'all towers, and Discount Tower');
        Assert.areEqual(2, filters.floorOptions.size(), 'all floors, and the one of the units');
        Assert.areEqual(2, SpecialDiscountUnitController.getFloors(offerId, towerId).size());
        SpecialDiscountUnitController.UnitPageResponse page =
            SpecialDiscountUnitController.getUnits(offerId, towerId, null, 'ALL', 'SD-6', 1, 50);
        Assert.areEqual(1, page.totalCount);
        Assert.areEqual('SD-602', page.units[0].unitCode);
        Assert.areEqual(1, SpecialDiscountUnitController.saveUnits(offerId, units), 'only the new one is added');
    }

    @IsTest
    static void aDiscountMasterIsApprovedThroughItsProcess() {
        Project__c other = new Project__c(Name = 'Second Discount Project', Email__c = 'projects@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
        insert other;
        Discount_Master__c master = new Discount_Master__c(Project__c = other.Id, Start_Date__c = Date.today(), Next_Approver__c = byAlias('dffc'));
        insert master;
        insert new Discount_LineItem__c(Discount_Master__c = master.Id, Minimum__c = 1, Maximum__c = 1000, Roles__c = L1);
        submit(master.Id);
        Assert.areEqual(byAlias('dffc'), waitingFor(master.Id));
        Assert.isFalse(CostSheetDiscount.onSpotAvailable(other.Id), 'no On Spot discount before the approval');
        standardButton(master.Id, 'Approve', 'agreed');
        Assert.areEqual(new List<String>{ 'Financial Controller Approval: Approved' }, history(master.Id));
        update new Discount_Master__c(Id = master.Id, Active__c = true);
        Assert.isTrue(CostSheetDiscount.onSpotAvailable(other.Id));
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