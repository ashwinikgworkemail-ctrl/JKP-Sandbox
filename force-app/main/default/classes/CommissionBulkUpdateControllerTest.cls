@IsTest
private class CommissionBulkUpdateControllerTest {

    private static final Date STARTS = Date.newInstance(2026, 1, 1);
    private static final Date ENDS = Date.newInstance(2026, 12, 31);
    private static final Date SIGNED = Date.newInstance(2026, 6, 15);

    private static void iAmFinance() {
        CommissionTestData.setSetting(new Map<String, Object>{
            'Configure_Profiles__c' => [SELECT Profile.Name FROM User
                                        WHERE Id = :UserInfo.getUserId()].Profile.Name });
    }

    /** An approved claim waiting to be paid. */
    private static Commission_Claim__c approved(String projectName) {
        CommissionTestData.useCatalog();
        iAmFinance();
        Project__c project = CommissionTestData.project(projectName);
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        User payee = [SELECT Id FROM User WHERE IsActive = true LIMIT 1];
        Opportunity sale = new Opportunity(Name = 'Bulk sale ' + projectName, StageName = 'Prospecting',
            CloseDate = SIGNED.addDays(30), Project__c = project.Id, Sales_Member__c = payee.Id,
            Total_Amount_Including_Tax__c = 1000000);
        insert sale;
        sale.SPA_Signed_Date__c = SIGNED;
        update sale;
        Commission_Claim__c claim = [SELECT Id, Name, Expected_Commission__c FROM Commission_Claim__c
                                     WHERE Opportunity__c = :sale.Id AND Designation__c = 'Sales_Advisor' LIMIT 1];
        update new Commission_Claim__c(Id = claim.Id, Claim_Status__c = 'Approved',
            Payment_Status__c = 'Pending', Approved_Amount__c = claim.Expected_Commission__c);
        return [SELECT Id, Name, Expected_Commission__c FROM Commission_Claim__c WHERE Id = :claim.Id];
    }

    @IsTest
    static void theTemplateHoldsOnlyApprovedClaims() {
        Commission_Claim__c claim = approved('Bulk One');

        Test.startTest();
        CommissionBulkUpdateController.TemplateFile file =
            CommissionBulkUpdateController.downloadTemplate();
        Test.stopTest();

        System.assert(file.content.startsWith('Claim Number,'), 'the first row names the columns');
        System.assert(file.content.contains(claim.Name), 'the approved claim is in it');
        System.assertEquals(1, file.rows, 'and only the approved one');
        System.assert(file.content.contains('Approved'), 'carrying its status for Finance to change');
    }

    @IsTest
    static void aFilledInFileIsReadAndShownBeforeAnythingIsSaved() {
        Commission_Claim__c claim = approved('Bulk Two');
        String body = 'Claim Number,Sale,Designation,Paid To,Amount,Status,Payment Reference,Payment Date\n'
            + claim.Name + ',Sale,Sales Advisor,Someone,12000.00,Payment Released,CHQ-9001,2026-10-28';

        Test.startTest();
        CommissionBulkUpdateController.Preview preview = CommissionBulkUpdateController.readFile(body);
        Test.stopTest();

        System.assertEquals(1, preview.ready, 'the row can be saved');
        System.assertEquals(0, preview.problems, 'and has no problem');
        System.assertEquals('Approved', preview.rows[0].currentStatus, 'it shows where the claim is now');
        System.assertEquals('Payment Released', preview.rows[0].newStatus, 'and where it is going');
        System.assertEquals('Approved',
            [SELECT Claim_Status__c FROM Commission_Claim__c WHERE Id = :claim.Id][0].Claim_Status__c,
            'reading the file changes nothing');
    }

    @IsTest
    static void savingWritesTheRowsThatWereShown() {
        Commission_Claim__c claim = approved('Bulk Three');
        String body = 'Claim Number,Sale,Designation,Paid To,Amount,Status,Payment Reference,Payment Date\n'
            + claim.Name + ',Sale,Sales Advisor,Someone,12000.00,Payment Released,CHQ-9002,2026-10-28';
        CommissionBulkUpdateController.Preview preview = CommissionBulkUpdateController.readFile(body);

        Test.startTest();
        CommissionBulkUpdateController.Preview saved =
            CommissionBulkUpdateController.save(JSON.serialize(preview.rows));
        Test.stopTest();

        System.assertEquals(1, saved.ready, 'the claim was paid');
        Commission_Claim__c after = [SELECT Claim_Status__c, Payment_Status__c, Payment_Reference__c,
                                            Payment_Date__c FROM Commission_Claim__c WHERE Id = :claim.Id];
        System.assertEquals('Payment Released', after.Claim_Status__c, 'the path finished');
        System.assertEquals('Paid', after.Payment_Status__c, 'the money has gone');
        System.assertEquals('CHQ-9002', after.Payment_Reference__c, 'with the reference from the file');
        System.assertEquals(Date.newInstance(2026,10,28), after.Payment_Date__c, 'and the date');
    }

    @IsTest
    static void everyWayARowCanBeWrongIsExplained() {
        Commission_Claim__c claim = approved('Bulk Four');
        String body = 'Claim Number,Sale,Designation,Paid To,Amount,Status,Payment Reference,Payment Date\n'
            + 'CLM-99999,Sale,X,Y,1,Payment Released,CHQ-1,\n'                       // no such claim
            + claim.Name + ',Sale,X,Y,1,Payment Released,,\n'                        // no reference
            + claim.Name + ',Sale,X,Y,1,Payment Released,CHQ-2,\n'                   // the same claim twice
            + claim.Name + '-X,Sale,X,Y,1,Approved,CHQ-3,';                          // unknown + unchanged

        Test.startTest();
        CommissionBulkUpdateController.Preview preview = CommissionBulkUpdateController.readFile(body);
        Test.stopTest();

        System.assertEquals(0, preview.ready, 'nothing in that file can be saved');
        System.assertEquals(4, preview.problems, 'and every row says why');
        System.assert(preview.rows[0].problem.contains('No claim'), preview.rows[0].problem);
        System.assert(preview.rows[1].problem.contains('payment reference'), preview.rows[1].problem);
        System.assert(preview.rows[2].problem.contains('more than once'), preview.rows[2].problem);
    }

    @IsTest
    static void aStatusAnApprovedClaimCannotMoveToIsRefused() {
        Commission_Claim__c claim = approved('Bulk Five');
        String body = 'Claim Number,Sale,Designation,Paid To,Amount,Status,Payment Reference,Payment Date\n'
            + claim.Name + ',Sale,X,Y,1,Cancelled,CHQ-4,';

        Test.startTest();
        CommissionBulkUpdateController.Preview preview = CommissionBulkUpdateController.readFile(body);
        Test.stopTest();

        System.assertEquals(0, preview.ready, 'it cannot be saved');
        System.assert(preview.rows[0].problem.contains('Payment Released'),
            'and the message says what it can become: ' + preview.rows[0].problem);
    }

    @IsTest
    static void aFileThatIsNotTheTemplateIsRefused() {
        CommissionTestData.useCatalog();
        iAmFinance();
        Test.startTest();
        CommissionBulkUpdateController.Preview preview =
            CommissionBulkUpdateController.readFile('Name,Something\nA,B');
        Test.stopTest();
        System.assert(preview.rows.isEmpty(), 'nothing is read');
        System.assert(preview.message.contains('template'), preview.message);
    }

    @IsTest
    static void onlyFinanceMayDoAnyOfThis() {
        CommissionTestData.useCatalog();
        CommissionTestData.setSetting(new Map<String, Object>{
            'Configure_Profiles__c' => 'Nobody', 'Configure_Roles__c' => 'Nobody',
            'Approve_Profiles__c' => 'Nobody', 'Approve_Roles__c' => 'Nobody' });

        Test.startTest();
        CommissionBulkUpdateController.TemplateFile file = CommissionBulkUpdateController.downloadTemplate();
        CommissionBulkUpdateController.Preview read = CommissionBulkUpdateController.readFile('Claim Number,x\na,b');
        CommissionBulkUpdateController.Preview saved = CommissionBulkUpdateController.save('[]');
        Test.stopTest();

        System.assertEquals(null, file.content, 'no template');
        System.assert(file.message.contains('Only Finance'), file.message);
        System.assert(read.message.contains('Only Finance'), read.message);
        System.assert(saved.message.contains('Only Finance'), saved.message);
    }
}