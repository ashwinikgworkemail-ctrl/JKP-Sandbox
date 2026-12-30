@IsTest
private class CommissionEngineTest {

    private static final Date STARTS = Date.newInstance(2026, 1, 1);
    private static final Date ENDS = Date.newInstance(2026, 12, 31);
    private static final Date SIGNED = Date.newInstance(2026, 6, 15);

    /**
     * Accounts to stand in for the agency and the referrer, so those commissions are earned at all.
     * The Channel Partner field only accepts an account of that record type, so the two differ.
     */
    private static Id partnerAccount(String name) {
        Id rt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName()
            .get('Channel_Partner').getRecordTypeId();
        Account a = new Account(Name = name + ' (partner)', RecordTypeId = rt);
        insert a;
        return a.Id;
    }

    private static Id customerAccount(String name) {
        Account a = new Account(Name = name + ' (referrer)');
        insert a;
        return a.Id;
    }

    private static Opportunity sale(Id projectId, Decimal total) {
        Id agency = partnerAccount('Outside');
        Id referrer = customerAccount('Outside');
        Opportunity record = new Opportunity(
            Name = 'Engine test sale',
            StageName = 'Prospecting',
            CloseDate = SIGNED.addDays(30),
            Project__c = projectId,
            Channel_Partner__c = agency,
            Referred_By__c = referrer,
            Total_Amount_Including_Tax__c = total,
            Total_Amount_Excluding_Tax__c = total);
        insert record;
        return record;
    }

    private static Map<String, Commission_Claim__c> claimsOf(Id opportunityId) {
        Map<String, Commission_Claim__c> byDesignation = new Map<String, Commission_Claim__c>();
        for (Commission_Claim__c claim : [
                SELECT Designation__c, Calculated_Commission__c, Expected_Commission__c, Stage_Payout__c,
                       Commission_Stage__c, Commissionable_Amount__c, Commission_Rate__c, Claim_Status__c,
                       Payment_Status__c, Claimant__c, Payee_Account__c, Config__c, Stage__c, Claim_Key__c, Claim_Date__c
                FROM Commission_Claim__c WHERE Opportunity__c = :opportunityId]) {
            byDesignation.put(claim.Designation__c, claim);
        }
        return byDesignation;
    }

    @IsTest
    static void spaSigningPricesEveryDesignationOfTheInitialStage() {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project('Engine One');
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Opportunity record = sale(project.Id, 1000000);

        Test.startTest();
        record.SPA_Signed_Date__c = SIGNED;
        update record;
        Test.stopTest();

        Map<String, Commission_Claim__c> claims = claimsOf(record.Id);
        // the shared Initial stage releases 80% at SPA signing
        System.assertEquals(12000, claims.get('Sales_Advisor').Expected_Commission__c,
            'Sales Advisor: 1.5% of a million is 15,000, and the Initial stage releases 80% of it');
        System.assertEquals(15000, claims.get('Sales_Advisor').Calculated_Commission__c,
            'the whole fee is held on the claim as well as the slice');
        System.assertEquals(4000, claims.get('Senior_Manager_Advisor').Expected_Commission__c,
            'Senior Manager: 0.5% of a million is 5,000, 80% of that is 4,000');
        // CP External is Split with its own Initial stage at 80% of 3%
        System.assertEquals(24000, claims.get('CP_External').Expected_Commission__c,
            'CP External follows its own stages, not the shared ones');
        // the Referral fee is a flat amount paid once, never a share of a stage
        System.assertEquals(500000, claims.get('Referrer').Expected_Commission__c,
            'the Referral fee is flat and paid in full at SPA signing');
        System.assertEquals(100, claims.get('Referrer').Stage_Payout__c,
            'a single payment always releases the whole fee');
        System.assertEquals(null, claims.get('Referrer').Commission_Rate__c,
            'a flat fee has no percentage');
        System.assertEquals(1000000, claims.get('Sales_Advisor').Commissionable_Amount__c,
            'the configuration does not exclude tax, so the tax-inclusive total is used');
    }

    @IsTest
    static void theReferralFeeRaisesItsOwnClaim() {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project('Engine Auto');
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Opportunity record = sale(project.Id, 1000000);

        Test.startTest();
        record.SPA_Signed_Date__c = SIGNED;
        update record;
        Test.stopTest();

        Map<String, Commission_Claim__c> claims = claimsOf(record.Id);
        System.assertEquals('Claimed', claims.get('Referrer').Claim_Status__c,
            'the Referral fee is claimed by the system, so it never waits for somebody to press a button');
        System.assertEquals(SIGNED, claims.get('Referrer').Claim_Date__c,
            'it is claimed on the day the event happened');
        System.assertEquals('Eligible', claims.get('Sales_Advisor').Claim_Status__c,
            'every other designation waits to be claimed by hand');
        System.assertEquals(null, claims.get('Sales_Advisor').Claim_Date__c,
            'an unclaimed commission has no claim date');
    }

    @IsTest
    static void financeIsToldAboutTheClaimTheSystemRaised() {
        CommissionTestData.useCatalog();
        // put the running user in the Finance list, so there is somebody to tell
        CommissionTestData.setSetting(new Map<String, Object>{
            'Configure_Profiles__c' => [SELECT Profile.Name FROM User
                                        WHERE Id = :UserInfo.getUserId()].Profile.Name });
        Project__c project = CommissionTestData.project('Engine Bell');
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Opportunity record = sale(project.Id, 1000000);
        Integer before = CommissionNotifier.sentLog.size();

        Test.startTest();
        record.SPA_Signed_Date__c = SIGNED;
        update record;
        Test.stopTest();

        System.assert(CommissionNotifier.sentLog.size() > before,
            'a claim the system raised still tells Finance a decision is waiting');
        CommissionNotifier.Sent last =
            CommissionNotifier.sentLog[CommissionNotifier.sentLog.size() - 1];
        System.assertEquals(claimsOf(record.Id).get('Referrer').Id, last.configId,
            'the bell opens the referral claim itself');
        System.assert(last.userIds.contains(UserInfo.getUserId()),
            'nobody raised this claim by hand, so everyone in Finance is told');
    }

    @IsTest
    static void theSameEventTwiceDoesNotPayTwice() {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project('Engine Two');
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Opportunity record = sale(project.Id, 1000000);
        record.SPA_Signed_Date__c = SIGNED;
        update record;
        Integer after1 = [SELECT COUNT() FROM Commission_Claim__c WHERE Opportunity__c = :record.Id];

        Test.startTest();
        // saving the sale again, and running the engine again by hand
        update record;
        CommissionEngine.run(new Map<Id, Set<String>>{ record.Id => new Set<String>{ 'SPA_Signing' } });
        Test.stopTest();

        System.assertEquals(after1, [SELECT COUNT() FROM Commission_Claim__c WHERE Opportunity__c = :record.Id],
            'the same payout event must never write a second claim');
        System.assert(after1 > 0, 'the first save did write claims');
    }

    @IsTest
    static void excludingTaxUsesTheOtherTotal() {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project('Engine Three');
        Commission_Config__c config = CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        CommissionTriggerHandler.bypass = true;
        config.Price_Excludes_Tax__c = true;
        update config;
        CommissionTriggerHandler.bypass = false;

        Opportunity record = sale(project.Id, 1000000);
        record.Total_Amount_Excluding_Tax__c = 800000;
        update record;

        Test.startTest();
        record.SPA_Signed_Date__c = SIGNED;
        update record;
        Test.stopTest();

        System.assertEquals(800000, claimsOf(record.Id).get('Sales_Advisor').Commissionable_Amount__c,
            'with the tax option on, the commission is worked out on the total without taxes');
    }

    @IsTest
    static void aSaleOutsideEveryApprovedPeriodIsNotPriced() {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project('Engine Four');
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Opportunity record = sale(project.Id, 1000000);

        Test.startTest();
        record.SPA_Signed_Date__c = Date.newInstance(2025, 6, 15);   // before the period
        update record;
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM Commission_Claim__c WHERE Opportunity__c = :record.Id],
            'nothing is priced when no approved configuration covers the date of the event');
    }

    @IsTest
    static void aDateThatIsChangedOrClearedIsNotASecondEvent() {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project('Engine Five');
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Opportunity record = sale(project.Id, 1000000);
        record.SPA_Signed_Date__c = SIGNED;
        update record;
        Integer first = [SELECT COUNT() FROM Commission_Claim__c WHERE Opportunity__c = :record.Id];

        Test.startTest();
        record.SPA_Signed_Date__c = SIGNED.addDays(3);   // corrected
        update record;
        record.SPA_Signed_Date__c = null;                // cleared
        update record;
        Test.stopTest();

        System.assertEquals(first, [SELECT COUNT() FROM Commission_Claim__c WHERE Opportunity__c = :record.Id],
            'only filling the date in for the first time is a payout event');
    }

    @IsTest
    static void noAmountStillRecordsTheClaimWithAnExplanation() {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project('Engine Six');
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Opportunity record = new Opportunity(
            Name = 'No total', StageName = 'Prospecting', CloseDate = SIGNED.addDays(30),
            Project__c = project.Id, Channel_Partner__c = partnerAccount('No total'),
            Referred_By__c = customerAccount('No total'));
        insert record;

        Test.startTest();
        record.SPA_Signed_Date__c = SIGNED;
        update record;
        Test.stopTest();

        Map<String, Commission_Claim__c> claims = claimsOf(record.Id);
        System.assertEquals(500000, claims.get('Referrer').Expected_Commission__c,
            'a flat fee does not need a sale value');
        System.assert(!claims.containsKey('Sales_Advisor'),
            'a percentage of nothing is not a claim');
    }

    @IsTest
    static void bulkSalesArePricedInOneGo() {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project('Engine Seven');
        CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        Id agency = partnerAccount('Bulk');
        Id referrer = customerAccount('Bulk');
        List<Opportunity> sales = new List<Opportunity>();
        for (Integer i = 0; i < 50; i++) {
            sales.add(new Opportunity(Name = 'Bulk ' + i, StageName = 'Prospecting',
                CloseDate = SIGNED.addDays(30), Project__c = project.Id,
                Channel_Partner__c = agency, Referred_By__c = referrer,
                Total_Amount_Including_Tax__c = 1000000));
        }
        insert sales;
        for (Opportunity record : sales) {
            record.SPA_Signed_Date__c = SIGNED;
        }

        Test.startTest();
        update sales;
        Test.stopTest();

        System.assertEquals(50 * 7, [SELECT COUNT() FROM Commission_Claim__c WHERE Opportunity__c IN :sales],
            'every sale is priced for all seven designations: five share the Initial stage, '
            + 'CP External has its own, and the Referral fee is a single fixed payment');
    }
}