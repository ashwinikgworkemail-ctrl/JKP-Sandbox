@IsTest
private class CaseRecordTypeSyncTest {

    private static Id recordTypeId(String developerName) {
        return Case.SObjectType.getDescribe()
            .getRecordTypeInfosByDeveloperName()
            .get(developerName)
            .getRecordTypeId();
    }

    @IsTest
    static void fillsTheRecordTypeFromTheType() {
        // What an API insert looks like: the caller knows the Type, not the record type.
        Case onlyType = new Case(Subject = 'From the ticket endpoint', Type = 'Deed of Assignment');

        CaseRecordTypeSync.reconcile(new List<Case>{ onlyType });

        Assert.areEqual(recordTypeId('Deed_of_Assignment'), onlyType.RecordTypeId,
            'A case that knows its Type should be given the matching record type.');
        Assert.areEqual('Deed of Assignment', onlyType.Type, 'Type should be left alone.');
    }

    @IsTest
    static void fillsTheTypeFromTheRecordType() {
        Case onlyRecordType = new Case(Subject = 'Typed by record type only',
                                       RecordTypeId = recordTypeId('DLP_Issue'));

        CaseRecordTypeSync.reconcile(new List<Case>{ onlyRecordType });

        Assert.areEqual('DLP Issue', onlyRecordType.Type,
            'A case that knows its record type should be given the matching Type.');
    }

    @IsTest
    static void leavesARetiredTypeOnMaster() {
        // "Other Addendum" was removed from the picklist but 9 live cases still hold it. There is
        // no record type for it, and inventing one would be a lie about the data.
        Case retired = new Case(Subject = 'Historic', Type = 'Other Addendum');

        CaseRecordTypeSync.reconcile(new List<Case>{ retired });

        Assert.isNull(retired.RecordTypeId, 'A Type no record type covers should stay on Master.');
        Assert.areEqual('Other Addendum', retired.Type, 'The historic Type should survive.');
    }

    @IsTest
    static void neverOverwritesWhatSomeoneSet() {
        // A deliberate mismatch: both sides are set, so neither is this class's business.
        Case deliberate = new Case(Subject = 'Set by hand', Type = 'Addendum',
                                   RecordTypeId = recordTypeId('Deed_of_Cancellation'));

        CaseRecordTypeSync.reconcile(new List<Case>{ deliberate });

        Assert.areEqual('Addendum', deliberate.Type, 'Type was already set.');
        Assert.areEqual(recordTypeId('Deed_of_Cancellation'), deliberate.RecordTypeId,
            'The record type was already set.');
    }

    @IsTest
    static void runsForAWholeBatch() {
        List<Case> batch = new List<Case>();
        for (Integer i = 0; i < 200; i++) {
            batch.add(new Case(Subject = 'Bulk ' + i, Type = 'Sale Order Cancellation'));
        }

        CaseRecordTypeSync.reconcile(batch);

        Id expected = recordTypeId('Sale_Order_Cancellation');
        for (Case record : batch) {
            Assert.areEqual(expected, record.RecordTypeId, 'Every case in the batch should be typed.');
        }
    }

    @IsTest
    static void theTriggerRunsIt() {
        // A DLP Issue raised with no unit is refused by the DLP lane - and that lane only acts on a case
        // whose Type is "DLP Issue". So the refusal proves the trigger filled Type in from the record
        // type, without starting any lane's tasks or SharePoint callouts.
        Case raised = new Case(Subject = 'Snagging', RecordTypeId = recordTypeId('DLP_Issue'));

        Test.startTest();
        String refusal;
        try {
            insert raised;
        } catch (DmlException e) {
            refusal = e.getDmlMessage(0);
        }
        Test.stopTest();

        Assert.isNotNull(refusal, 'A DLP Issue with no unit must be refused.');
        Assert.isTrue(refusal.contains('A DLP ticket is always raised against a unit'),
            'The DLP lane refused it, so the trigger had filled Type in from the record type: ' + refusal);
    }
}