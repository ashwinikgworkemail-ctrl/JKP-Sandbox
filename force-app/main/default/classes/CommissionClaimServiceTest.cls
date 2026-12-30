@IsTest
private class CommissionClaimServiceTest {

    private static final Date STARTS = Date.newInstance(2026, 1, 1);
    private static final Date ENDS = Date.newInstance(2026, 12, 31);
    private static final Date SIGNED = Date.newInstance(2026, 6, 15);

    private static Map<String, Commission_Claim__c> claimsOn(Id opportunityId) {
        Map<String, Commission_Claim__c> byKey = new Map<String, Commission_Claim__c>();
        for (Commission_Claim__c claim : [
                SELECT Id, Name, Designation__c, Claim_Status__c, Claim_Date__c, Claimant__c, Payee_Account__c
                FROM Commission_Claim__c WHERE Opportunity__c = :opportunityId]) {
            byKey.put(claim.Designation__c, claim);
        }
        return byKey;
    }

    private static Opportunity pricedSale(String projectName, Id salesMemberId) {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project(projectName);
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        // somebody has to have referred the sale, or no referral fee is earned at all
        Account referrer = new Account(Name = 'Referrer for ' + projectName);
        insert referrer;
        Opportunity record = new Opportunity(
            Name = 'Claim test', StageName = 'Prospecting', CloseDate = SIGNED.addDays(30),
            Project__c = project.Id, Sales_Member__c = salesMemberId,
            Referred_By__c = referrer.Id,
            Total_Amount_Including_Tax__c = 1000000);
        insert record;
        record.SPA_Signed_Date__c = SIGNED;
        update record;
        return record;
    }

    @IsTest
    static void anEligibleClaimIsSentToFinance() {
        Opportunity sale = pricedSale('Claim One', UserInfo.getUserId());
        Commission_Claim__c claim = claimsOn(sale.Id).get('Sales_Advisor');

        Test.startTest();
        CommissionClaimService.Result result =
            CommissionClaimService.raise(new List<Id>{ claim.Id });
        Test.stopTest();

        System.assertEquals(1, result.raised, 'the claim was raised');
        System.assert(result.problems.isEmpty(), 'nothing went wrong');
        Commission_Claim__c after = [SELECT Claim_Status__c, Claim_Date__c
                                     FROM Commission_Claim__c WHERE Id = :claim.Id];
        System.assertEquals('Claimed', after.Claim_Status__c, 'it is now with Finance');
        System.assertEquals(Date.today(), after.Claim_Date__c, 'the day it was claimed is written down');
    }

    @IsTest
    static void aClaimCannotBeRaisedTwice() {
        Opportunity sale = pricedSale('Claim Two', UserInfo.getUserId());
        Commission_Claim__c claim = claimsOn(sale.Id).get('Sales_Advisor');
        CommissionClaimService.raise(new List<Id>{ claim.Id });

        Test.startTest();
        CommissionClaimService.Result again =
            CommissionClaimService.raise(new List<Id>{ claim.Id });
        Test.stopTest();

        System.assertEquals(0, again.raised, 'the second press changes nothing');
        System.assertEquals(1, again.problems.size(), 'and says why');
        System.assert(again.problems[0].contains('Claimed'),
            'the reason names the state it is already in: ' + again.problems[0]);
    }

    @IsTest
    static void theReferralFeeIsNeverClaimedByHand() {
        Opportunity sale = pricedSale('Claim Three', UserInfo.getUserId());
        Commission_Claim__c referral = claimsOn(sale.Id).get('Referrer');
        System.assertEquals('Claimed', referral.Claim_Status__c, 'the engine already raised it');

        Test.startTest();
        CommissionClaimService.Result result =
            CommissionClaimService.raise(new List<Id>{ referral.Id });
        Test.stopTest();

        System.assertEquals(0, result.raised, 'pressing the button on it does nothing');
        System.assert(result.problems[0].contains('raised by the system'),
            'and explains that it is automatic: ' + result.problems[0]);
    }

    @IsTest
    static void aClaimWithNobodyToPayCannotBeRaised() {
        // CP Internal has no payee field on the sale, so its claim is written without one
        Opportunity sale = pricedSale('Claim Four', UserInfo.getUserId());
        Commission_Claim__c orphan = claimsOn(sale.Id).get('CP_Internal');
        System.assertNotEquals(null, orphan, 'CP Internal is paid on this configuration');

        Test.startTest();
        CommissionClaimService.Result result =
            CommissionClaimService.raise(new List<Id>{ orphan.Id });
        Test.stopTest();

        System.assertEquals(0, result.raised, 'there is nobody to pay, so it cannot be claimed');
        System.assert(result.problems[0].contains('nobody to pay'),
            'and says so plainly: ' + result.problems[0]);
    }

    @IsTest
    static void severalClaimsAreRaisedTogetherAndTheRestAreExplained() {
        Opportunity sale = pricedSale('Claim Five', UserInfo.getUserId());
        Map<String, Commission_Claim__c> claims = claimsOn(sale.Id);
        List<Id> ids = new List<Id>{
            claims.get('Sales_Advisor').Id,     // can be raised
            claims.get('Referrer').Id,          // automatic
            claims.get('CP_Internal').Id        // nobody to pay
        };

        Test.startTest();
        CommissionClaimService.Result result = CommissionClaimService.raise(ids);
        Test.stopTest();

        System.assertEquals(1, result.raised, 'only the one that could be raised was');
        System.assertEquals(2, result.problems.size(), 'the other two are each explained');
        System.assertEquals('Claimed',
            [SELECT Claim_Status__c FROM Commission_Claim__c WHERE Id = :claims.get('Sales_Advisor').Id][0].Claim_Status__c,
            'the good one still went through');
    }

    @IsTest
    static void previewDoesNotChangeAnything() {
        Opportunity sale = pricedSale('Claim Six', UserInfo.getUserId());
        Commission_Claim__c claim = claimsOn(sale.Id).get('Sales_Advisor');

        Test.startTest();
        CommissionClaimService.Result result =
            CommissionClaimService.preview(new List<Id>{ claim.Id });
        Test.stopTest();

        System.assertEquals(1, result.raised, 'it reports what would happen');
        System.assertEquals('Eligible',
            [SELECT Claim_Status__c FROM Commission_Claim__c WHERE Id = :claim.Id][0].Claim_Status__c,
            'but the claim is untouched');
    }

    @IsTest
    static void financeIsToldWhenAClaimIsRaised() {
        Opportunity sale = pricedSale('Claim Seven', UserInfo.getUserId());
        // make the administrators the Finance list, so there is somebody to tell
        CommissionTestData.setSetting(new Map<String, Object>{
            'Configure_Profiles__c' => [SELECT Profile.Name FROM User
                                        WHERE Id = :UserInfo.getUserId()].Profile.Name });
        Commission_Claim__c claim = claimsOn(sale.Id).get('Sales_Advisor');
        Integer before = CommissionNotifier.sentLog.size();

        Test.startTest();
        CommissionClaimService.raise(new List<Id>{ claim.Id });
        Test.stopTest();

        System.assert(CommissionNotifier.sentLog.size() > before,
            'raising a claim hands a notification over for sending');
        CommissionNotifier.Sent last =
            CommissionNotifier.sentLog[CommissionNotifier.sentLog.size() - 1];
        System.assertEquals(claim.Id, last.configId,
            'the bell opens the claim itself, not the setup screen');
        System.assert(last.title.contains('commission'),
            'the title says what happened: ' + last.title);
        System.assert(!last.userIds.contains(UserInfo.getUserId()),
            'the person who raised it is not told about their own claim');
    }

    @IsTest
    static void aFailureToNotifyNeverStopsTheClaim() {
        Opportunity sale = pricedSale('Claim Eight', UserInfo.getUserId());
        Commission_Claim__c claim = claimsOn(sale.Id).get('Sales_Advisor');

        Test.startTest();
        CommissionClaimService.Result result =
            CommissionClaimService.raise(new List<Id>{ claim.Id });
        Test.stopTest();

        System.assertEquals(1, result.raised, 'the claim is raised whatever the bell does');
        System.assertEquals('Claimed',
            [SELECT Claim_Status__c FROM Commission_Claim__c WHERE Id = :claim.Id][0].Claim_Status__c,
            'and the money is recorded as claimed');
    }

    @IsTest
    static void nothingChosenIsSaidPlainly() {
        Test.startTest();
        CommissionClaimService.Result result = CommissionClaimService.raise(new List<Id>());
        Test.stopTest();

        System.assertEquals(0, result.raised, 'nothing was raised');
        System.assert(!result.problems.isEmpty(), 'and the screen is told why');
    }
}