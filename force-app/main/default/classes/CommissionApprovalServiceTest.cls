@IsTest
private class CommissionApprovalServiceTest {

    private static final Date STARTS = Date.newInstance(2026, 1, 1);
    private static final Date ENDS = Date.newInstance(2026, 12, 31);
    private static final Date SIGNED = Date.newInstance(2026, 6, 15);

    /** The running user is Finance for these tests, by profile rather than by role. */
    private static void iAmFinance() {
        String profileName = [SELECT Profile.Name FROM User WHERE Id = :UserInfo.getUserId()].Profile.Name;
        CommissionTestData.setSetting(new Map<String, Object>{
            'Configure_Profiles__c' => profileName,
            'Approve_Profiles__c' => profileName
        });
    }

    private static Commission_Claim__c claimed(String projectName, Id payeeId) {
        CommissionTestData.useCatalog();
        iAmFinance();
        Project__c project = CommissionTestData.project(projectName);
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Opportunity sale = new Opportunity(
            Name = 'Approval test', StageName = 'Prospecting', CloseDate = SIGNED.addDays(30),
            Project__c = project.Id, Sales_Member__c = payeeId, Total_Amount_Including_Tax__c = 1000000);
        insert sale;
        sale.SPA_Signed_Date__c = SIGNED;
        update sale;
        Commission_Claim__c claim = [SELECT Id FROM Commission_Claim__c
                                     WHERE Opportunity__c = :sale.Id AND Designation__c = 'Sales_Advisor'];
        // claimed by the payee, not by the person who will approve it
        update new Commission_Claim__c(Id = claim.Id, Claim_Status__c = 'Claimed',
            Claim_Date__c = Date.today(), Claimed_By__c = payeeId);
        return [SELECT Id, Name, Claim_Status__c, Expected_Commission__c FROM Commission_Claim__c WHERE Id = :claim.Id];
    }

    private static Commission_Claim__c reread(Id claimId) {
        return [SELECT Claim_Status__c, Payment_Status__c, Approved_Amount__c, Approved_By__c, Approved_On__c,
                       Rejection_Reason__c, Payment_Reference__c, Payment_Date__c, Claim_Date__c, Claimed_By__c
                FROM Commission_Claim__c WHERE Id = :claimId];
    }

    private static User payee() {
        return [SELECT Id FROM User WHERE IsActive = true AND Id != :UserInfo.getUserId() LIMIT 1];
    }

    @IsTest
    static void financeApprovesAClaimAndItWaitsToBePaid() {
        Commission_Claim__c claim = claimed('Appr One', payee().Id);

        Test.startTest();
        CommissionApprovalService.Result result =
            CommissionApprovalService.approve(new List<Id>{ claim.Id }, null);
        Test.stopTest();

        System.assertEquals(1, result.done, 'the claim was approved');
        Commission_Claim__c after = reread(claim.Id);
        System.assertEquals('Approved', after.Claim_Status__c, 'it is approved');
        System.assertEquals('Pending', after.Payment_Status__c, 'and waiting to be paid');
        System.assertEquals(claim.Expected_Commission__c, after.Approved_Amount__c,
            'the approved amount defaults to what was claimed');
        System.assertEquals(UserInfo.getUserId(), after.Approved_By__c, 'who decided is written down');
        System.assertNotEquals(null, after.Approved_On__c, 'and when');
    }

    @IsTest
    static void rejectingSendsItBackToThePayeeWithTheReason() {
        Commission_Claim__c claim = claimed('Appr Two', payee().Id);

        Test.startTest();
        CommissionApprovalService.Result result =
            CommissionApprovalService.reject(new List<Id>{ claim.Id }, 'The site visit was not logged.');
        Test.stopTest();

        System.assertEquals(1, result.done, 'the claim was sent back');
        Commission_Claim__c after = reread(claim.Id);
        System.assertEquals('Eligible', after.Claim_Status__c,
            'a rejected claim goes back to claimable, it is not a dead end');
        System.assertEquals('The site visit was not logged.', after.Rejection_Reason__c,
            'the payee can read why');
        System.assertEquals(null, after.Claim_Date__c, 'and it is unclaimed again');
    }

    @IsTest
    static void rejectingWithoutAReasonIsRefused() {
        Commission_Claim__c claim = claimed('Appr Three', payee().Id);

        Test.startTest();
        CommissionApprovalService.Result result =
            CommissionApprovalService.reject(new List<Id>{ claim.Id }, '   ');
        Test.stopTest();

        System.assertEquals(0, result.done, 'nothing happened');
        System.assert(result.problems[0].contains('reason'), 'and it asks for the reason: ' + result.problems[0]);
        System.assertEquals('Claimed', reread(claim.Id).Claim_Status__c, 'the claim is untouched');
    }

    @IsTest
    static void nobodyCanApproveAClaimTheyRaisedThemselves() {
        Commission_Claim__c claim = claimed('Appr Four', payee().Id);
        // the running user raised it on the payee's behalf
        update new Commission_Claim__c(Id = claim.Id, Claimed_By__c = UserInfo.getUserId());

        Test.startTest();
        CommissionApprovalService.Result result =
            CommissionApprovalService.approve(new List<Id>{ claim.Id }, null);
        Test.stopTest();

        System.assertEquals(0, result.done, 'you cannot pass your own claim');
        System.assert(result.problems[0].contains('claimed by you'), result.problems[0]);
    }

    @IsTest
    static void anUnclaimedClaimCannotBeApproved() {
        CommissionTestData.useCatalog();
        iAmFinance();
        Project__c project = CommissionTestData.project('Appr Five');
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Opportunity sale = new Opportunity(Name = 'Still eligible', StageName = 'Prospecting',
            CloseDate = SIGNED.addDays(30), Project__c = project.Id,
            Sales_Member__c = payee().Id, Total_Amount_Including_Tax__c = 1000000);
        insert sale;
        sale.SPA_Signed_Date__c = SIGNED;
        update sale;
        Commission_Claim__c eligible = [SELECT Id FROM Commission_Claim__c
                                        WHERE Opportunity__c = :sale.Id AND Designation__c = 'Sales_Advisor'];

        Test.startTest();
        CommissionApprovalService.Result result =
            CommissionApprovalService.approve(new List<Id>{ eligible.Id }, null);
        Test.stopTest();

        System.assertEquals(0, result.done, 'no step may be skipped');
        System.assert(result.problems[0].contains('Eligible'), result.problems[0]);
    }

    @IsTest
    static void releaseNeedsApprovalFirstAndAPaymentReference() {
        Commission_Claim__c claim = claimed('Appr Six', payee().Id);

        Test.startTest();
        CommissionApprovalService.Result tooEarly =
            CommissionApprovalService.release(new List<Id>{ claim.Id }, 'CHQ-1', null);
        CommissionApprovalService.approve(new List<Id>{ claim.Id }, null);
        CommissionApprovalService.Result noReference =
            CommissionApprovalService.release(new List<Id>{ claim.Id }, '  ', null);
        CommissionApprovalService.Result good =
            CommissionApprovalService.release(new List<Id>{ claim.Id }, 'CHQ-00412', Date.today());
        Test.stopTest();

        System.assertEquals(0, tooEarly.done, 'an unapproved claim cannot be released');
        System.assertEquals(0, noReference.done, 'and never without a payment reference');
        System.assertEquals(1, good.done, 'with both in place it is released');
        Commission_Claim__c after = reread(claim.Id);
        System.assertEquals('Payment Released', after.Claim_Status__c, 'the path finished');
        System.assertEquals('Paid', after.Payment_Status__c, 'the money has gone');
        System.assertEquals('CHQ-00412', after.Payment_Reference__c, 'the reference is kept');
        System.assertEquals(Date.today(), after.Payment_Date__c, 'and the day it was paid');
    }

    @IsTest
    static void theTotalPaidOnASaleCannotPassWhatTheSaleEarns() {
        CommissionTestData.useCatalog();
        iAmFinance();
        Project__c project = CommissionTestData.project('Appr Seven');
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Opportunity sale = new Opportunity(Name = 'Cap test', StageName = 'Prospecting',
            CloseDate = SIGNED.addDays(30), Project__c = project.Id,
            Sales_Member__c = payee().Id, Total_Amount_Including_Tax__c = 1000000);
        insert sale;
        sale.SPA_Signed_Date__c = SIGNED;
        update sale;
        Commission_Claim__c claim = [SELECT Id, Calculated_Commission__c FROM Commission_Claim__c
                                     WHERE Opportunity__c = :sale.Id AND Designation__c = 'Sales_Advisor'];
        // this one stage asks for more than the whole fee the designation earned on the sale
        update new Commission_Claim__c(Id = claim.Id, Claim_Status__c = 'Claimed',
            Claim_Date__c = Date.today(), Claimed_By__c = payee().Id,
            Expected_Commission__c = claim.Calculated_Commission__c + 0.01);

        Test.startTest();
        CommissionApprovalService.Result result =
            CommissionApprovalService.approve(new List<Id>{ claim.Id }, null);
        Test.stopTest();

        System.assertEquals(0, result.done, 'the cap blocks it');
        System.assert(result.problems[0].contains('never pass what was earned'),
            'and says the total can never pass what was earned: ' + result.problems[0]);
    }

    @IsTest
    static void nothingChosenIsSaidPlainly() {
        Test.startTest();
        CommissionApprovalService.Result result =
            CommissionApprovalService.approve(new List<Id>(), null);
        Test.stopTest();
        System.assertEquals(0, result.done, 'nothing to do');
        System.assert(!result.problems.isEmpty(), 'and the screen is told');
    }
}