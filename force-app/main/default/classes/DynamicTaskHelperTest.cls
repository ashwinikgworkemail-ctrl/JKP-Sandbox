/**
 * Next Action has to work for whoever owns the task, not only for the profiles that happen to have
 * been given access to the Task Master configuration object.
 *
 * This is the test that would have caught the wall Legal hit on 13 November: a perfectly well
 * tagged "Confirm Addendum" task telling Husni "Unable to find an active Task Master for this
 * Task", because the profile JKP - QA and QC cannot read Task_Master__c.
 */
@IsTest
private class DynamicTaskHelperTest {

    /** A user on a profile that has NO access to the Task Master object. */
    private static User somebodyWithoutConfigAccess() {
        Profile legal = [SELECT Id FROM Profile WHERE Name = 'JKP - QA and QC' LIMIT 1];
        User person = new User(
            ProfileId = legal.Id,
            Username = 'next.action.check@jkp.test.invalid',
            Alias = 'nextact',
            Email = 'next.action.check@example.invalid',
            LastName = 'Checker',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            TimeZoneSidKey = 'Asia/Colombo'
        );
        insert person;
        return person;
    }

    private static Task aTaggedTask(Id ownerId, Boolean active) {
        Task_Master__c master = new Task_Master__c(
            Object_Type__c = 'Case',
            Task_Subject__c = 'Confirm Addendum',
            Action_Type__c = 'Component',
            Action_URL__c = 'addendumNextAction',
            IsActive__c = active
        );
        insert master;
        Task job = new Task(
            Subject = 'Confirm Addendum',
            Status = 'Not Started',
            OwnerId = ownerId,
            Task_Master__c = master.Id
        );
        insert job;
        return job;
    }

    @IsTest
    static void theOwnerGetsTheirScreenEvenWithoutAccessToTheConfiguration() {
        User legal = somebodyWithoutConfigAccess();
        Task job = aTaggedTask(legal.Id, true);

        Task found;
        Test.startTest();
        System.runAs(legal) {
            found = DynamicTaskHelper.getCurrentTaskRecord(String.valueOf(job.Id));
        }
        Test.stopTest();

        Assert.isNotNull(found,
            'Legal owns this task, so Next Action must open it - whether or not their profile can '
                + 'read the Task Master object.');
        Assert.areEqual('addendumNextAction', found.Task_Master__r.Action_URL__c,
            'And it must carry the screen to open.');
        Assert.areEqual('Component', found.Task_Master__r.Action_Type__c,
            'And how to open it.');
    }

    @IsTest
    static void aTaskMasterThatHasBeenSwitchedOffOpensNothing() {
        User legal = somebodyWithoutConfigAccess();
        Task job = aTaggedTask(legal.Id, false);

        Task found;
        Test.startTest();
        System.runAs(legal) {
            found = DynamicTaskHelper.getCurrentTaskRecord(String.valueOf(job.Id));
        }
        Test.stopTest();

        Assert.isNull(found, 'An inactive Task Master should offer no screen.');
    }

    @IsTest
    static void aTaskWithNoTaskMasterOpensNothing() {
        User legal = somebodyWithoutConfigAccess();
        Task job = new Task(Subject = 'Something nobody configured', Status = 'Not Started',
                            OwnerId = legal.Id);
        insert job;

        Task found;
        Test.startTest();
        System.runAs(legal) {
            found = DynamicTaskHelper.getCurrentTaskRecord(String.valueOf(job.Id));
        }
        Test.stopTest();

        Assert.isNull(found, 'A task nobody configured a screen for should offer none.');
    }

    @IsTest
    static void nothingIsOfferedForABlankOrUnknownRecord() {
        Test.startTest();
        Assert.isNull(DynamicTaskHelper.getCurrentTaskRecord(null), 'Blank gives nothing.');
        Assert.isNull(DynamicTaskHelper.getCurrentTaskRecord(''), 'Empty gives nothing.');
        Assert.isNull(DynamicTaskHelper.getCurrentTaskRecord('00T000000000000AAA'),
            'An id that is not there gives nothing, rather than an error.');
        Test.stopTest();
    }
}