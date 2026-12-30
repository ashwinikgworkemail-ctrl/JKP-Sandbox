/**
 * SW 21: CS approval draws the random compliance sample once per booking; a selected booking gets the Compliance
 * Check task, and its Passed / Failed outcome lands on the booking.
 */
@IsTest
private class ComplianceSamplingTest {

    private static final String OPP_NAME = 'Compliance Sample Booking';

    @TestSetup
    static void setup() {
        insert new Task_Master__c(
            Task_Subject__c = OpportunitySalesFlow.TASK_COMPLIANCE, Object_Type__c = 'Opportunity',
            Action_Type__c = 'Component', Action_URL__c = 'opportunityTaskAction', IsActive__c = true,
            Owner_Rule__c = OpportunitySalesFlow.OWNER_ROLE, Owner_Roles__c = 'Head_Compliance', Due_In_Days__c = 5,
            Sample_Percent__c = 50);
        insert new Opportunity(Name = OPP_NAME, StageName = 'Negotiation', CloseDate = Date.today().addDays(30));
    }

    private static Opportunity opp() {
        return [SELECT Id, Compliance_Check__c, Compliance_Checked_By__c, Compliance_Checked_On__c, Compliance_Findings__c
                FROM Opportunity WHERE Name = :OPP_NAME];
    }

    private static List<Task> complianceTasks() {
        return [SELECT Id, OwnerId, Status, Task_Master__c FROM Task
                WHERE WhatId = :opp().Id AND Subject = :OpportunitySalesFlow.TASK_COMPLIANCE];
    }

    /** The compliance task, handed to the running user so the "only your own task" rule lets the test close it. */
    private static Task myComplianceTask() {
        ComplianceSampling.drawForTest = 0.10;           // 10 < 50: selected
        OpportunitySalesFlow.raise(ComplianceSampling.sample(new Set<Id>{ opp().Id }));
        Task t = complianceTasks()[0];
        t.OwnerId = UserInfo.getUserId();
        update t;
        return t;
    }

    @IsTest
    static void approvingTheDocumentsDrawsTheSampleAndRaisesTheCheck() {
        update new Opportunity(Id = opp().Id, StageName = OpportunitySalesFlow.STAGE_SPA_CREATION);
        Task verify = [SELECT Id FROM Task WHERE WhatId = :opp().Id AND Subject = :OpportunitySalesFlow.TASK_VERIFY_DOCS LIMIT 1];
        verify.OwnerId = UserInfo.getUserId();
        update verify;
        ComplianceSampling.drawForTest = 0.10;

        Test.startTest();
        OpportunityTaskActionController.complete(verify.Id, OpportunitySalesFlow.DECISION_APPROVED, null, null);
        Test.stopTest();

        Assert.areEqual(ComplianceSampling.SELECTED, opp().Compliance_Check__c, 'The booking was drawn');
        List<Task> raised = complianceTasks();
        Assert.areEqual(1, raised.size(), 'A selected booking gets the Compliance Check task');
        Assert.isNotNull(raised[0].Task_Master__c, 'It is linked to its Task Master, which gives it the Next Action screen');
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :opp().Id AND Subject = :OpportunitySalesFlow.TASK_LEGAL_SPA],
            'The Legal SPA task is raised in parallel (SW 21.4)');
    }

    @IsTest
    static void aBookingOutsideTheSampleGetsNoTask() {
        ComplianceSampling.drawForTest = 0.90;           // 90 >= 50: not selected

        Test.startTest();
        ComplianceSampling.sample(new Set<Id>{ opp().Id });
        Test.stopTest();

        Assert.areEqual(ComplianceSampling.NOT_SELECTED, opp().Compliance_Check__c, 'Marked as not selected');
        Assert.areEqual(0, complianceTasks().size(), 'No task outside the sample');
    }

    @IsTest
    static void theSampleIsDrawnOnlyOnce() {
        ComplianceSampling.drawForTest = 0.90;
        ComplianceSampling.sample(new Set<Id>{ opp().Id });

        Test.startTest();
        // Rejected and approved again: a second approval must not give the booking another chance (SW 21.2).
        ComplianceSampling.drawForTest = 0.10;
        ComplianceSampling.sample(new Set<Id>{ opp().Id });
        Test.stopTest();

        Assert.areEqual(ComplianceSampling.NOT_SELECTED, opp().Compliance_Check__c, 'The first draw stands');
        Assert.areEqual(0, complianceTasks().size(), 'No task from a re-draw');
    }

    @IsTest
    static void blankSamplePercentChecksEveryBookingAndZeroNone() {
        Assert.isTrue(ComplianceSampling.isDrawn(null), 'Blank = every booking');
        ComplianceSampling.drawForTest = 0.0;
        Assert.isFalse(ComplianceSampling.isDrawn(0), '0% = none');
        ComplianceSampling.drawForTest = 0.999;
        Assert.isTrue(ComplianceSampling.isDrawn(100), '100% = all');
        Assert.areEqual(50, ComplianceSampling.samplePercent(), 'Read from the Task Master record');
    }

    @IsTest
    static void aPassIsRecordedOnTheBooking() {
        Task check = myComplianceTask();

        Test.startTest();
        OpportunityTaskActionController.complete(check.Id, OpportunitySalesFlow.DECISION_APPROVED, null, null);
        Test.stopTest();

        Opportunity after = opp();
        Assert.areEqual(ComplianceSampling.PASSED, after.Compliance_Check__c, 'Passed');
        Assert.areEqual(UserInfo.getUserId(), after.Compliance_Checked_By__c, 'Who checked');
        Assert.isNotNull(after.Compliance_Checked_On__c, 'When');
    }

    @IsTest
    static void aFailNeedsFindingsAndIsRecordedOnTheBooking() {
        Task check = myComplianceTask();

        Test.startTest();
        try {
            OpportunityTaskActionController.complete(check.Id, OpportunitySalesFlow.DECISION_REJECTED, null, null);
            Assert.fail('A failed check without findings must be refused');
        } catch (AuraHandledException e) {
            Assert.isTrue(true, 'Refused');
        }
        OpportunityTaskActionController.complete(check.Id, OpportunitySalesFlow.DECISION_REJECTED,
            'The NIC copy does not match the applicant name.', null);
        Test.stopTest();

        Opportunity after = opp();
        Assert.areEqual(ComplianceSampling.FAILED, after.Compliance_Check__c, 'Failed');
        Assert.areEqual('The NIC copy does not match the applicant name.', after.Compliance_Findings__c, 'The findings');
    }

    @IsTest
    static void theScreenOffersPassedOrFailedWithTheDocuments() {
        myComplianceTask();

        Test.startTest();
        List<OpportunityTaskActionController.TaskView> views = OpportunityTaskActionController.load(opp().Id);
        Test.stopTest();

        Assert.areEqual(1, views.size(), 'The compliance task is on the screen');
        Assert.areEqual('decision', views[0].kind, 'It takes a decision');
        Assert.isTrue(views[0].complianceCheck, 'Flagged as the compliance check, so the screen says Passed / Failed');
    }
}