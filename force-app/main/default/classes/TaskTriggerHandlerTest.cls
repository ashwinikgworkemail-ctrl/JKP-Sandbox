@isTest
private class TaskTriggerHandlerTest {

    // The SPA Signing & Upload -> Tranche Payment tests moved to OpportunitySalesFlowTest with the
    // rest of the Opportunity sales lane. What is left here is Payment Clearance.

    @TestSetup
    static void setupData() {
        // The booking's CS member.
        User cs = new User(
            ProfileId = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1].Id,
            UserRoleId = [SELECT Id FROM UserRole WHERE DeveloperName = 'Executive_Customer_Service' LIMIT 1].Id,
            LastName = 'ClearanceCS', Alias = 'clrcs', Email = 'clearance.cs@example.com',
            Username = 'clearance.cs.' + String.valueOf(Crypto.getRandomInteger()).replace('-', '') + '@example.com.jkp',
            TimeZoneSidKey = 'Asia/Colombo', LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US'
        );
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert cs;
        }
        insert new Opportunity(
            Name = 'Clearance Test',
            StageName = 'Tranche Payment',
            CloseDate = Date.today().addDays(30),
            CS_Member__c = cs.Id
        );
    }

    private static Id csId() {
        return [SELECT Id FROM User WHERE LastName = 'ClearanceCS' LIMIT 1].Id;
    }

    private static Opportunity getOpp() {
        return [SELECT Id FROM Opportunity WHERE Name = 'Clearance Test' LIMIT 1];
    }

    @isTest
    static void closingPaymentClearanceRaisesSalesDeedOnce() {
        Opportunity opp = getOpp();
        Task clearance = new Task(Subject = 'Payment Clearance', WhatId = opp.Id, Status = 'Not Started');
        insert clearance;

        Test.startTest();
        clearance.Status = 'Completed';
        update clearance;
        // A second clearance must not raise a second deed task.
        Task again = new Task(Subject = 'Payment Clearance', WhatId = opp.Id, Status = 'Not Started');
        insert again;
        again.Status = 'Completed';
        update again;
        Test.stopTest();

        List<Task> deeds = [SELECT OwnerId FROM Task WHERE WhatId = :opp.Id AND Subject = 'Sales Deed & Registration'];
        System.assertEquals(1, deeds.size());
        System.assertEquals(csId(), deeds[0].OwnerId, 'Raised to the CS Member');
    }

    @isTest
    static void aBookingWithoutACsMemberStillGetsItsReminder() {
        Opportunity opp = getOpp();
        update new Opportunity(Id = opp.Id, CS_Member__c = null);
        Task clearance = new Task(Subject = 'Payment Clearance', WhatId = opp.Id, Status = 'Not Started');
        insert clearance;
        Test.startTest();
        clearance.Status = 'Completed';
        update clearance;
        Test.stopTest();
        Task deed = [SELECT Status, OwnerId FROM Task WHERE WhatId = :opp.Id AND Subject = 'Sales Deed & Registration'];
        String ownerRole = [SELECT UserRole.DeveloperName FROM User WHERE Id = :deed.OwnerId].UserRole?.DeveloperName;
        Assert.isTrue(OpportunitySalesFlow.ROLE_CS.contains(ownerRole), 'Raised to Customer Service, not to: ' + ownerRole);
        deed.Status = 'Completed';
        update deed;
        Assert.areEqual('Completed', [SELECT Status FROM Task WHERE Id = :deed.Id].Status, 'Completed by hand');
    }

    @isTest
    static void otherTasksRaiseNothing() {
        Opportunity opp = getOpp();
        Test.startTest();
        Task other = new Task(Subject = 'Some Other Task', WhatId = opp.Id, Status = 'Not Started');
        insert other;
        other.Status = 'Completed';
        update other;
        Test.stopTest();
        System.assertEquals(0, [SELECT COUNT() FROM Task WHERE WhatId = :opp.Id AND Subject = 'Sales Deed & Registration']);
    }
}