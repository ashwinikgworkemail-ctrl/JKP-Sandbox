/** The two daily QC emails: the contractors' rectification reminder and the QC manager's 48 hour escalation. */
@IsTest
private class QcReminderBatchTest {

    private static QC_Request__c request() {
        Project__c project = new Project__c(Name = 'Reminder Project', Email__c = 'reminder.project@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
        insert project;
        Block__c block = new Block__c(Name = 'Reminder Block', Project__c = project.Id, DLP_Window__c = 365);
        insert block;
        Floor__c floor = new Floor__c(Block__c = block.Id, Project__c = project.Id, Floor_No__c = 1);
        insert floor;
        Unit__c home = new Unit__c(Unit_Name_Code__c = 'REMIND-1', Floor__c = floor.Id);
        insert home;
        insert new Contractor_Detail__c(Name = 'Reminder Contractor', Email__c = 'contractor@example.com',
            Project__c = project.Id);
        QC_Request__c qc = new QC_Request__c(Unit__c = home.Id);
        insert qc;
        return qc;
    }

    private static Boolean remindedAfter(Integer days) {
        QC_Request__c qc = request();
        QCRequestTriggerHandler.statusSetByAutomation = true;
        update new QC_Request__c(Id = qc.Id, QC_Request_Status__c = 'Internal QC Rectification In-Progress');
        update new QC_Request__c(Id = qc.Id, Rectification_Started_At__c = Datetime.now().addDays(-days),
            Rectification_Reminder_Sent__c = false);
        QCRequestTriggerHandler.statusSetByAutomation = false;

        Test.startTest();
        new QCRectificationReminderBatch().execute((SchedulableContext) null);
        Test.stopTest();
        return [SELECT Rectification_Reminder_Sent__c FROM QC_Request__c WHERE Id = :qc.Id].Rectification_Reminder_Sent__c;
    }

    @IsTest
    static void contractorsAreRemindedAfterFiveDays() {
        Assert.isTrue(remindedAfter(6), 'More than 5 days in rectification.');
    }

    @IsTest
    static void contractorsAreNotRemindedBeforeFiveDays() {
        Assert.isFalse(remindedAfter(3), 'Still within the 5 days.');
    }

    @IsTest
    static void anInspectionOpenForTwoDaysIsEscalatedToTheQcManager() {
        QC_Request__c qc = request();
        Task inspection = new Task(Subject = 'Internal QC Inspection', WhatId = qc.Id, Status = 'Not Started');
        insert inspection;
        Test.setCreatedDate(inspection.Id, Datetime.now().addDays(-3));

        Test.startTest();
        new BatchForQCTaskEscalation().execute((SchedulableContext) null);
        Test.stopTest();

        Assert.isTrue([SELECT QC_Manager_Escalation_Sent__c FROM Task WHERE Id = :inspection.Id].QC_Manager_Escalation_Sent__c,
            'The escalation email was found and sent.');
    }
}