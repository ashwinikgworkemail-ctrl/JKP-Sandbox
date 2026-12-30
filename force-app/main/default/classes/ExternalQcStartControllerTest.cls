/**
 * Start External QC on a booking at Tranche Payment, carrying the unit's QC Request on from
 * Internal QC. The CS member is a throwaway user in the Executive Customer Service role, so no
 * real user is ever handed a task, even one rolled back.
 */
@IsTest
private class ExternalQcStartControllerTest {

    private static final Date UNIT_DLP_START = Date.newInstance(2027, 1, 15);
    private static final Date UNIT_DLP_END = Date.newInstance(2028, 1, 15);

    private static User csMember() {
        return throwawayUser('Executive Customer Service', 'cs');
    }

    /** A user in the given role who exists only inside the test. */
    private static User throwawayUser(String roleName, String tag) {
        List<UserRole> roles = [SELECT Id FROM UserRole WHERE Name = :roleName LIMIT 1];
        String key = String.valueOf(Crypto.getRandomInteger()).replace('-', '');
        User u = new User(
            FirstName = 'Ext QC', LastName = tag + ' ' + key,
            Alias = tag.left(2) + key.left(5), Email = 'extqc.' + tag + '.' + key + '@example.com',
            Username = 'extqc.' + tag + '.' + key + '@example.com.test',
            ProfileId = UserInfo.getProfileId(), UserRoleId = roles.isEmpty() ? null : roles[0].Id,
            TimeZoneSidKey = 'Asia/Colombo', LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US'
        );
        // A user is set-up data; inserting it beside bookings needs its own context.
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        return u;
    }

    /** A unit whose Internal QC has set its DLP dates (they live on the unit). */
    private static Unit__c unitWithDlpWindow(Integer windowDays) {
        return unitWithDlpWindow(windowDays, true);
    }

    private static Unit__c unitWithDlpWindow(Integer windowDays, Boolean withDlpDates) {
        Project__c project = new Project__c(
            Name = 'Ext QC Project',
            Email__c = 'extqc.project@example.com',
            Location__Latitude__s = 6.9271,
            Location__Longitude__s = 79.8612
        );
        insert project;
        Block__c block = new Block__c(Name = 'Ext QC Block', Project__c = project.Id, DLP_Window__c = windowDays);
        insert block;
        Floor__c floor = new Floor__c(Block__c = block.Id, Project__c = project.Id, Floor_No__c = 1);
        insert floor;
        Unit__c home = new Unit__c(Unit_Name_Code__c = 'EXTQC-1', Floor__c = floor.Id);
        if (withDlpDates) {
            home.DLP_Start_Date__c = UNIT_DLP_START;
            home.DLP_End_Date__c = UNIT_DLP_END;
        }
        insert home;
        return home;
    }

    private static Opportunity booking(Id unitId, String stage, Id csMemberId) {
        Account buyer = new Account(Name = 'Ext QC Buyer');
        insert buyer;
        Opportunity sale = new Opportunity(
            Name = 'Ext QC Booking', AccountId = buyer.Id, Unit__c = unitId,
            StageName = stage, CloseDate = Date.today().addMonths(3), CS_Member__c = csMemberId
        );
        insert sale;
        return sale;
    }

    private static QC_Request__c request(Id unitId, String status) {
        QC_Request__c qc = new QC_Request__c(Unit__c = unitId);
        insert qc;
        if (status != null) {
            QCRequestTriggerHandler.statusSetByAutomation = true;
            try {
                update new QC_Request__c(Id = qc.Id, QC_Request_Status__c = status);
            } finally {
                QCRequestTriggerHandler.statusSetByAutomation = false;
            }
        }
        return qc;
    }

    @IsTest
    static void refusesWhileInternalQcIsPending() {
        User cs = csMember();
        Unit__c home = unitWithDlpWindow(365);
        Opportunity sale = booking(home.Id, 'Tranche Payment', cs.Id);
        request(home.Id, 'Internal QC Ready for Inspection');

        ExternalQcStartController.StartInfo info = ExternalQcStartController.getStartInfo(sale.Id);
        Assert.isFalse(info.canStart);
        Assert.areEqual(ExternalQcStartController.INTERNAL_QC_PENDING, info.message);
        Assert.isFalse([SELECT Internal_QC_Done__c FROM Opportunity WHERE Id = :sale.Id].Internal_QC_Done__c);

        try {
            ExternalQcStartController.startExternalQc(sale.Id);
            Assert.fail('Start External QC must refuse while Internal QC is pending.');
        } catch (AuraHandledException e) {
            Assert.areEqual(ExternalQcStartController.INTERNAL_QC_PENDING, e.getMessage());
        }
        Assert.areEqual('Tranche Payment', [SELECT StageName FROM Opportunity WHERE Id = :sale.Id].StageName);
    }

    @IsTest
    static void refusesWhenTheUnitHasNoRequest() {
        User cs = csMember();
        Unit__c home = unitWithDlpWindow(365);
        Opportunity sale = booking(home.Id, 'Tranche Payment', cs.Id);

        ExternalQcStartController.StartInfo info = ExternalQcStartController.getStartInfo(sale.Id);
        Assert.isFalse(info.canStart);
        Assert.areEqual(ExternalQcStartController.INTERNAL_QC_PENDING, info.message);
    }

    @IsTest
    static void refusesBeforeTranchePayment() {
        User cs = csMember();
        Unit__c home = unitWithDlpWindow(365);
        Opportunity sale = booking(home.Id, 'SPA Signing', cs.Id);
        request(home.Id, 'Internal QC Completed');

        ExternalQcStartController.StartInfo info = ExternalQcStartController.getStartInfo(sale.Id);
        Assert.isFalse(info.canStart);
        Assert.isTrue(('' + info.message).contains('Tranche Payment'), ('' + info.message));
    }

    @IsTest
    static void startsExternalQcOnTheSameRequest() {
        User cs = csMember();
        Unit__c home = unitWithDlpWindow(365);
        // The unit's Internal QC finished before the booking existed.
        QC_Request__c qc = request(home.Id, 'Internal QC Completed');
        Assert.isTrue([SELECT Internal_QC_Done__c FROM Unit__c WHERE Id = :home.Id].Internal_QC_Done__c);

        Opportunity sale = booking(home.Id, 'Tranche Payment', cs.Id);
        Assert.isTrue([SELECT Internal_QC_Done__c FROM Opportunity WHERE Id = :sale.Id].Internal_QC_Done__c);

        ExternalQcStartController.StartInfo info = ExternalQcStartController.getStartInfo(sale.Id);
        Assert.isTrue(info.canStart, ('' + info.message));
        Assert.areEqual(qc.Id, info.qcRequestId);
        Assert.areEqual(UNIT_DLP_START, info.dlpStartDate);
        Assert.areEqual(UNIT_DLP_END, info.dlpEndDate);

        ExternalQcStartController.startExternalQc(sale.Id);

        QC_Request__c after = [SELECT Opportunity__c, CS_Member__c, QC_Request_Status__c FROM QC_Request__c WHERE Id = :qc.Id];
        Assert.areEqual(sale.Id, after.Opportunity__c);
        Assert.areEqual(cs.Id, after.CS_Member__c);
        Assert.areEqual('Internal QC Completed', after.QC_Request_Status__c);

        List<Task> vpl = [SELECT OwnerId FROM Task WHERE WhatId = :qc.Id AND Subject = 'VPL & Ext QC'];
        Assert.areEqual(1, vpl.size());
        Assert.areEqual(cs.Id, vpl[0].OwnerId);

        Opportunity moved = [SELECT StageName, DLP_Start_Date__c, DLP_End_Date__c FROM Opportunity WHERE Id = :sale.Id];
        Assert.areEqual('External QC', moved.StageName);
        Assert.areEqual(UNIT_DLP_START, moved.DLP_Start_Date__c);
        Assert.areEqual(UNIT_DLP_END, moved.DLP_End_Date__c);
    }

    @IsTest
    static void refusesWhenTheUnitHasNoDlpDates() {
        User cs = csMember();
        Unit__c home = unitWithDlpWindow(365, false);
        request(home.Id, 'Internal QC Completed');
        Opportunity sale = booking(home.Id, 'Tranche Payment', cs.Id);

        ExternalQcStartController.StartInfo info = ExternalQcStartController.getStartInfo(sale.Id);
        Assert.isFalse(info.canStart);
        Assert.isTrue(('' + info.message).startsWith('DLP dates are not set'), '' + info.message);
    }

    @IsTest
    static void tellsWhenAlreadyStarted() {
        User cs = csMember();
        Unit__c home = unitWithDlpWindow(365);
        QC_Request__c qc = request(home.Id, 'Internal QC Completed');
        Opportunity sale = booking(home.Id, 'Tranche Payment', cs.Id);
        ExternalQcStartController.startExternalQc(sale.Id);

        // Put the booking back at Tranche Payment: the request is already under way.
        update new Opportunity(Id = sale.Id, StageName = 'Tranche Payment');
        ExternalQcStartController.StartInfo info = ExternalQcStartController.getStartInfo(sale.Id);
        Assert.isFalse(info.canStart);
        Assert.isTrue(('' + info.message).startsWith('External QC has already been started'), ('' + info.message));
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :qc.Id AND Subject = 'VPL & Ext QC']);
    }

    @IsTest
    static void taggingByHandStartsNothing() {
        User cs = csMember();
        Unit__c home = unitWithDlpWindow(365);
        QC_Request__c qc = request(home.Id, 'Internal QC Completed');
        Opportunity sale = booking(home.Id, 'Tranche Payment', cs.Id);

        update new QC_Request__c(Id = qc.Id, Opportunity__c = sale.Id);

        Assert.areEqual(0, [SELECT COUNT() FROM Task WHERE WhatId = :qc.Id AND Subject = 'VPL & Ext QC']);
        Assert.areEqual('Tranche Payment', [SELECT StageName FROM Opportunity WHERE Id = :sale.Id].StageName);
    }

    @IsTest
    static void markingAUnitTagsItsBookingAndCompletionTellsTheCsMember() {
        // Mark Internal QC emails and notifies whoever holds Senior Manager QA. Inside this test
        // that is a throwaway user: the real holders are taken out of the role (rolled back).
        System.runAs(new User(Id = UserInfo.getUserId())) {
            List<User> real = [
                SELECT Id FROM User WHERE UserRole.Name = 'Senior Manager QA' AND IsActive = true
            ];
            for (User u : real) {
                u.UserRoleId = null;
            }
            update real;
        }
        throwawayUser('Senior Manager QA', 'qm');
        User cs = csMember();
        Unit__c home = unitWithDlpWindow(365, false);
        Opportunity sale = booking(home.Id, 'Tranche Payment', cs.Id);

        UnitSelectorController.updateInternalQC(new List<Id>{ home.Id });

        QC_Request__c qc = [SELECT Id, Opportunity__c FROM QC_Request__c WHERE Unit__c = :home.Id];
        Assert.areEqual(sale.Id, qc.Opportunity__c, 'The unit\'s booking is tagged at creation.');
        Assert.areEqual('Tranche Payment', [SELECT StageName FROM Opportunity WHERE Id = :sale.Id].StageName);

        // Completing Internal QC saves the DLP dates on the unit and sends the CS member's bell.
        ChecklistFormController.completeInternalQc(qc.Id, UNIT_DLP_START, UNIT_DLP_END);
        Unit__c done = [SELECT Internal_QC_Done__c, DLP_Start_Date__c FROM Unit__c WHERE Id = :home.Id];
        Assert.isTrue(done.Internal_QC_Done__c);
        Assert.areEqual(UNIT_DLP_START, done.DLP_Start_Date__c);

        // Start External QC continues the same, already tagged, request.
        ExternalQcStartController.StartInfo info = ExternalQcStartController.getStartInfo(sale.Id);
        Assert.isTrue(info.canStart, '' + info.message);
        Assert.areEqual(qc.Id, info.qcRequestId);
    }

    @IsTest
    static void aUnitWithOnlyACancelledBookingIsNotTagged() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            List<User> real = [
                SELECT Id FROM User WHERE UserRole.Name = 'Senior Manager QA' AND IsActive = true
            ];
            for (User u : real) {
                u.UserRoleId = null;
            }
            update real;
        }
        throwawayUser('Senior Manager QA', 'qm');
        Unit__c home = unitWithDlpWindow(365, false);
        booking(home.Id, 'Cancelled', null);

        UnitSelectorController.updateInternalQC(new List<Id>{ home.Id });

        Assert.isNull([SELECT Opportunity__c FROM QC_Request__c WHERE Unit__c = :home.Id].Opportunity__c);
    }
}