/**
 * DLP dates are entered when Internal QC is completed, saved on the unit, and pulled onto the
 * unit's bookings (copied) and QC Requests (formula).
 */
@IsTest
private class UnitDlpSyncTest {

    private static Unit__c unit(Integer windowDays) {
        Project__c project = new Project__c(
            Name = 'DLP Project', Email__c = 'dlp.project@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612
        );
        insert project;
        Block__c block = new Block__c(Name = 'DLP Block', Project__c = project.Id, DLP_Window__c = windowDays);
        insert block;
        Floor__c floor = new Floor__c(Block__c = block.Id, Project__c = project.Id, Floor_No__c = 1);
        insert floor;
        Unit__c home = new Unit__c(Unit_Name_Code__c = 'DLP-1', Floor__c = floor.Id);
        insert home;
        return home;
    }

    private static Opportunity booking(Id unitId, String stage) {
        Account buyer = new Account(Name = 'DLP Buyer ' + stage);
        insert buyer;
        Opportunity sale = new Opportunity(
            Name = 'DLP Booking ' + stage, AccountId = buyer.Id, Unit__c = unitId,
            StageName = stage, CloseDate = Date.today().addMonths(3)
        );
        insert sale;
        return sale;
    }

    @IsTest
    static void completingInternalQcSavesDlpOnTheUnitAndPullsItEverywhere() {
        Unit__c home = unit(365);
        Opportunity live = booking(home.Id, 'Tranche Payment');
        Opportunity cancelled = booking(home.Id, 'Cancelled');
        QC_Request__c qc = new QC_Request__c(Unit__c = home.Id);
        insert qc;

        ChecklistFormController.DlpDateWrapper preview = ChecklistFormController.getDlpDatePreview(qc.Id);
        Assert.areEqual(365, preview.dlpWindowDays);
        Assert.areEqual(Date.today().addDays(15), preview.dlpStartDate);
        Assert.areEqual(preview.dlpStartDate.addDays(365), preview.dlpEndDate);

        Date dlpStart = Date.today().addDays(20);
        Date dlpEnd = dlpStart.addDays(300);
        ChecklistFormController.completeInternalQc(qc.Id, dlpStart, dlpEnd);

        Unit__c after = [SELECT DLP_Start_Date__c, DLP_End_Date__c, Internal_QC_Done__c FROM Unit__c WHERE Id = :home.Id];
        Assert.areEqual(dlpStart, after.DLP_Start_Date__c);
        Assert.areEqual(dlpEnd, after.DLP_End_Date__c);
        Assert.isTrue(after.Internal_QC_Done__c);

        QC_Request__c done = [SELECT QC_Request_Status__c, DLP_Start_Date__c, DLP_End_Date__c FROM QC_Request__c WHERE Id = :qc.Id];
        Assert.areEqual('Internal QC Completed', done.QC_Request_Status__c);
        Assert.areEqual(dlpStart, done.DLP_Start_Date__c);
        Assert.areEqual(dlpEnd, done.DLP_End_Date__c);

        Opportunity synced = [SELECT DLP_Start_Date__c, DLP_End_Date__c FROM Opportunity WHERE Id = :live.Id];
        Assert.areEqual(dlpStart, synced.DLP_Start_Date__c);
        Assert.areEqual(dlpEnd, synced.DLP_End_Date__c);
        Assert.isNull([SELECT DLP_Start_Date__c FROM Opportunity WHERE Id = :cancelled.Id].DLP_Start_Date__c);

        // A second look shows the unit's own dates, not a fresh proposal.
        ChecklistFormController.DlpDateWrapper again = ChecklistFormController.getDlpDatePreview(qc.Id);
        Assert.areEqual(dlpStart, again.dlpStartDate);
        Assert.areEqual(dlpEnd, again.dlpEndDate);
    }

    @IsTest
    static void refusesDatesTheWrongWayRound() {
        Unit__c home = unit(365);
        QC_Request__c qc = new QC_Request__c(Unit__c = home.Id);
        insert qc;
        try {
            ChecklistFormController.completeInternalQc(qc.Id, Date.today().addDays(10), Date.today());
            Assert.fail('An end date before the start date must be refused.');
        } catch (AuraHandledException e) {
            Assert.areNotEqual('Internal QC Completed',
                [SELECT QC_Request_Status__c FROM QC_Request__c WHERE Id = :qc.Id].QC_Request_Status__c);
        }
    }

    @IsTest
    static void aBookingMadeLaterTakesTheUnitsDates() {
        Unit__c home = unit(365);
        Date dlpStart = Date.newInstance(2027, 3, 1);
        Date dlpEnd = Date.newInstance(2028, 3, 1);
        update new Unit__c(Id = home.Id, DLP_Start_Date__c = dlpStart, DLP_End_Date__c = dlpEnd);

        Opportunity sale = booking(home.Id, 'Tranche Payment');
        Opportunity saved = [SELECT DLP_Start_Date__c, DLP_End_Date__c FROM Opportunity WHERE Id = :sale.Id];
        Assert.areEqual(dlpStart, saved.DLP_Start_Date__c);
        Assert.areEqual(dlpEnd, saved.DLP_End_Date__c);

        // Correcting the unit carries through to the booking.
        update new Unit__c(Id = home.Id, DLP_End_Date__c = dlpEnd.addDays(30),
            DLP_Override_Reason__c = 'Handover moved by a month');
        Assert.areEqual(dlpEnd.addDays(30), [SELECT DLP_End_Date__c FROM Opportunity WHERE Id = :sale.Id].DLP_End_Date__c);
    }
}