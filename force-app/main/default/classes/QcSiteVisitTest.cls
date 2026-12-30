/**
 * Booking the external QC site visit also creates a Visit under the booking, for the chosen
 * date and time, once per request. No engineer or CS member is set, so nobody is notified.
 */
@IsTest
private class QcSiteVisitTest {

    private static QC_Request__c externalRequest(Boolean withBooking) {
        Project__c project = new Project__c(
            Name = 'Visit Project', Email__c = 'visit.project@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612
        );
        insert project;
        Block__c block = new Block__c(Name = 'Visit Block', Project__c = project.Id, DLP_Window__c = 365);
        insert block;
        Floor__c floor = new Floor__c(Block__c = block.Id, Project__c = project.Id, Floor_No__c = 1);
        insert floor;
        Unit__c home = new Unit__c(Unit_Name_Code__c = 'VISIT-1', Floor__c = floor.Id);
        insert home;
        QC_Request__c qc = new QC_Request__c(Unit__c = home.Id);
        if (withBooking) {
            Account buyer = new Account(Name = 'Visit Buyer');
            insert buyer;
            Opportunity sale = new Opportunity(
                Name = 'Visit Booking', AccountId = buyer.Id, Unit__c = home.Id,
                StageName = 'External QC', CloseDate = Date.today().addMonths(3)
            );
            insert sale;
            qc.Opportunity__c = sale.Id;
        }
        insert qc;
        QCRequestTriggerHandler.statusSetByAutomation = true;
        try {
            update new QC_Request__c(Id = qc.Id, QC_Request_Status__c = 'External QC Ready for Inspection');
        } finally {
            QCRequestTriggerHandler.statusSetByAutomation = false;
        }
        return [SELECT Id, Name, Opportunity__c, Opportunity__r.AccountId, Unit__c FROM QC_Request__c WHERE Id = :qc.Id];
    }

    @IsTest
    static void bookingTheSiteVisitCreatesAVisitUnderTheBooking() {
        QC_Request__c qc = externalRequest(true);
        Datetime visitAt = Datetime.newInstance(Date.today().addDays(3), Time.newInstance(10, 30, 0, 0));

        ChecklistFormController.saveSiteVisit(qc.Id, visitAt);

        List<Visit__c> visits = [
            SELECT Opportunity__c, Account__c, Unit__c, Project__c, Visit_Type__c, Status__c,
                   Visit_Date__c, Visit_Time__c, Purpose_Of_Visit__c, Lead__c
            FROM Visit__c WHERE Opportunity__c = :qc.Opportunity__c
        ];
        Assert.areEqual(1, visits.size());
        Visit__c v = visits[0];
        Assert.areEqual(qc.Opportunity__r.AccountId, v.Account__c);
        Assert.areEqual(qc.Unit__c, v.Unit__c);
        Assert.isNotNull(v.Project__c);
        Assert.areEqual('Site Visit', v.Visit_Type__c);
        Assert.areEqual('Upcoming', v.Status__c);
        Assert.areEqual(visitAt.date(), v.Visit_Date__c);
        Assert.areEqual(visitAt.time(), v.Visit_Time__c);
        Assert.areEqual('Other', v.Purpose_Of_Visit__c);
        Assert.isNull(v.Lead__c);
        Assert.areEqual(visitAt, [SELECT Site_Visit_Date_Time__c FROM QC_Request__c WHERE Id = :qc.Id].Site_Visit_Date_Time__c);

        // A second save on the same request books nothing new.
        ChecklistFormController.saveSiteVisit(qc.Id, visitAt.addDays(1));
        Assert.areEqual(1, [SELECT COUNT() FROM Visit__c WHERE Opportunity__c = :qc.Opportunity__c]);
    }

    private static void setStatus(Id qcId, String status, Integer handoverReworks) {
        QCRequestTriggerHandler.statusSetByAutomation = true;
        try {
            update new QC_Request__c(Id = qcId, QC_Request_Status__c = status,
                HandOver_Rework_Counter__c = handoverReworks);
        } finally {
            QCRequestTriggerHandler.statusSetByAutomation = false;
        }
    }

    private static Integer openExternalTasks(Id qcId) {
        return [SELECT COUNT() FROM Task WHERE WhatId = :qcId
                AND Subject = 'External QC Inspection' AND IsClosed = false];
    }

    @IsTest
    static void theQcManagersResetRaisesTheNextExternalQcTaskOnce() {
        QC_Request__c qc = externalRequest(true);
        setStatus(qc.Id, 'External QC Rectification In-Progress', 1);
        Assert.areEqual(0, openExternalTasks(qc.Id), 'Rectification alone raises no task.');

        setStatus(qc.Id, 'External QC Ready for Inspection', 1);
        Assert.areEqual(1, openExternalTasks(qc.Id), 'Moving back to Ready raises the task.');
        Task raised = [SELECT OwnerId FROM Task WHERE WhatId = :qc.Id AND Subject = 'External QC Inspection'];
        Assert.isNotNull(raised.OwnerId);

        // Another round trip while that task is still open does not add a second one.
        setStatus(qc.Id, 'External QC Rectification In-Progress', 2);
        setStatus(qc.Id, 'External QC Ready for Inspection', 2);
        Assert.areEqual(1, openExternalTasks(qc.Id));
    }

    @IsTest
    static void theFirstBookingIsRequiredAndAReinspectionMayBookAgain() {
        QC_Request__c qc = externalRequest(true);
        ChecklistFormController.SiteVisitView firstRound = ChecklistFormController.getSiteVisit(qc.Id);
        Assert.isTrue(firstRound.isExternal);
        Assert.isFalse(firstRound.alreadyBooked, 'The first visit must be booked.');
        Assert.isFalse(firstRound.rebookOffered);

        Datetime visitAt = Datetime.now().addDays(2);
        ChecklistFormController.saveSiteVisit(qc.Id, visitAt);
        Visit__c firstVisit = [SELECT Id FROM Visit__c WHERE Opportunity__c = :qc.Opportunity__c];
        // The first visit was booked well before the rectification round began.
        Test.setCreatedDate(firstVisit.Id, Datetime.now().addDays(-5));
        Assert.isFalse(ChecklistFormController.getSiteVisit(qc.Id).rebookOffered);

        // External rectification, then the QC Manager sends it back for re-inspection.
        setStatus(qc.Id, 'External QC Rectification In-Progress', 1);
        setStatus(qc.Id, 'External QC Ready for Inspection', 1);

        ChecklistFormController.SiteVisitView reinspection = ChecklistFormController.getSiteVisit(qc.Id);
        Assert.isTrue(reinspection.alreadyBooked);
        Assert.isTrue(reinspection.rebookOffered, 'The re-inspection offers a new booking.');

        ChecklistFormController.saveSiteVisit(qc.Id, visitAt.addDays(3));
        Assert.areEqual(2, [SELECT COUNT() FROM Visit__c WHERE Opportunity__c = :qc.Opportunity__c],
            'The re-inspection visit is booked under the booking too.');
        Assert.isFalse(ChecklistFormController.getSiteVisit(qc.Id).rebookOffered,
            'Once booked for this round, the popup is not offered again.');
    }

    /** A request as saveSiteVisit reads it; built from JSON because User.Name cannot be set. */
    private static QC_Request__c bookedRequest(Id engineerId, Id csMemberId, String sharedAddress) {
        return (QC_Request__c) JSON.deserialize(
            '{"attributes":{"type":"QC_Request__c"},'
            + '"Inspection_Engineer__c":"' + engineerId + '",'
            + '"Inspection_Engineer__r":{"attributes":{"type":"User"},"Name":"Shevan Engineer","Email":"' + sharedAddress + '"},'
            + '"CS_Member__c":"' + csMemberId + '",'
            + '"CS_Member__r":{"attributes":{"type":"User"},"Name":"Yuthini CS","Email":"' + sharedAddress + '"},'
            + '"Opportunity__r":{"attributes":{"type":"Opportunity"},'
            + '"Account":{"attributes":{"type":"Account"},"Name":"The Buyer","Email__c":"buyer@example.com"}}}',
            QC_Request__c.class);
    }

    @IsTest
    static void theEngineerIsToldEvenWhenSharingAMailboxWithTheCsMember() {
        Id engineer = UserInfo.getUserId();
        Id csMember = [SELECT Id FROM User WHERE Id != :engineer AND IsActive = true LIMIT 1].Id;

        List<ChecklistFormController.SiteVisitRecipient> people =
            ChecklistFormController.siteVisitRecipients(bookedRequest(engineer, csMember, 'team@example.com'));

        Assert.areEqual(3, people.size(), 'Engineer, CS member and customer each get their own email.');
        Assert.areEqual('Shevan Engineer', people[0].name);
        Assert.areEqual('Yuthini CS', people[1].name);
        Assert.areEqual('The Buyer', people[2].name);
    }

    @IsTest
    static void oneUserInBothRolesIsToldOnce() {
        Id sameUser = UserInfo.getUserId();

        List<ChecklistFormController.SiteVisitRecipient> people =
            ChecklistFormController.siteVisitRecipients(bookedRequest(sameUser, sameUser, 'me@example.com'));

        Assert.areEqual(2, people.size(), 'The engineer once, and the customer.');
    }

    @IsTest
    static void aRequestWithoutABookingStillBooksTheDate() {
        QC_Request__c qc = externalRequest(false);
        Datetime visitAt = Datetime.now().addDays(2);

        ChecklistFormController.saveSiteVisit(qc.Id, visitAt);

        Assert.areEqual(visitAt, [SELECT Site_Visit_Date_Time__c FROM QC_Request__c WHERE Id = :qc.Id].Site_Visit_Date_Time__c);
        Assert.areEqual(0, [SELECT COUNT() FROM Visit__c WHERE Unit__c = :qc.Unit__c]);
    }
}