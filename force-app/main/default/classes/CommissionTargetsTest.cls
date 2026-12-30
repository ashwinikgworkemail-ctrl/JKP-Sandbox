@IsTest
private class CommissionTargetsTest {

    private static final Date STARTS = Date.newInstance(2026, 1, 1);
    private static final Date ENDS = Date.newInstance(2026, 12, 31);

    /** The configuration with a target on the Sales Advisor: current 1.5%, exceed 2%, target 10 units. */
    private static Project__c setUpProject(String name, String basis, Decimal target) {
        CommissionTestData.useCatalog();
        Project__c project = CommissionTestData.project(name);
        Commission_Config__c config = CommissionTestData.insertApproved(project.Id, STARTS, ENDS);
        CommissionTriggerHandler.bypass = true;
        List<Commission_Rate__c> rates = [SELECT Id, Designation__c, Target__c, Target_Basis__c,
                                                 Target_Period__c, Exceed_Rate__c
                                          FROM Commission_Rate__c WHERE Config__c = :config.Id];
        for (Commission_Rate__c rate : rates) {
            rate.Target__c = rate.Designation__c == 'Sales_Advisor' ? target : null;
            rate.Target_Basis__c = basis;
            rate.Target_Period__c = 'Configuration Period';
        }
        update rates;
        CommissionTriggerHandler.bypass = false;
        return project;
    }

    private static Opportunity sell(Id projectId, Id advisorId, Decimal amount, Date signedOn) {
        Opportunity sale = new Opportunity(
            Name = 'Target sale ' + amount, StageName = 'Prospecting', CloseDate = signedOn.addDays(30),
            Project__c = projectId, Sales_Member__c = advisorId, Total_Amount_Including_Tax__c = amount);
        insert sale;
        sale.SPA_Signed_Date__c = signedOn;
        update sale;
        return sale;
    }

    private static Commission_Claim__c advisorClaim(Id saleId) {
        return [SELECT Calculated_Commission__c, Expected_Commission__c, Rate_Band__c, Target_Applied__c,
                       Achieved_Before__c, Base_At_Current_Rate__c, Base_At_Exceed_Rate__c,
                       Exceed_Rate_Applied__c, Credit_Date__c, Target_Period_Key__c, Payout_Key__c, Claim_Key__c
                FROM Commission_Claim__c
                WHERE Opportunity__c = :saleId AND Designation__c = 'Sales_Advisor'
                  AND Commission_Stage__c = 'Initial' LIMIT 1];
    }

    private static Id advisor() {
        return [SELECT Id FROM User WHERE IsActive = true LIMIT 1].Id;
    }

    @IsTest
    static void belowTheTargetEarnsTheCurrentRate() {
        Project__c project = setUpProject('T Units', 'Units', 10);
        Id me = advisor();

        Test.startTest();
        Opportunity sale = sell(project.Id, me, 1000000, Date.newInstance(2026, 3, 1));
        Test.stopTest();

        Commission_Claim__c claim = advisorClaim(sale.Id);
        System.assertEquals('Current', claim.Rate_Band__c, 'the first sale is well below a target of 10');
        System.assertEquals(15000, claim.Calculated_Commission__c,
            '1.5% of a million while below the target');
        System.assertEquals(1000000, claim.Base_At_Current_Rate__c, 'the whole sale is below the line');
        System.assertEquals(0, claim.Base_At_Exceed_Rate__c, 'and none of it beyond');
        System.assertEquals(10, claim.Target_Applied__c, 'the target is written on the claim');
        System.assertEquals(0, claim.Achieved_Before__c, 'nothing came before it');
    }

    @IsTest
    static void aTargetCountedInValueCanSplitOneSale() {
        // target LKR 1,500,000 of value; the first sale takes the payee to 1,000,000
        Project__c project = setUpProject('T Value', 'Value', 1500000);
        Id me = advisor();
        Opportunity first = sell(project.Id, me, 1000000, Date.newInstance(2026, 2, 1));
        System.assertEquals('Current', advisorClaim(first.Id).Rate_Band__c, 'the first sale is below');

        Test.startTest();
        // the second sale straddles: 500,000 still below the target, 500,000 beyond it
        Opportunity second = sell(project.Id, me, 1000000, Date.newInstance(2026, 4, 1));
        Test.stopTest();

        Commission_Claim__c claim = advisorClaim(second.Id);
        System.assertEquals('Split', claim.Rate_Band__c, 'this sale falls on both sides of the target');
        System.assertEquals(1000000, claim.Achieved_Before__c, 'it knows what came before');
        System.assertEquals(500000, claim.Base_At_Current_Rate__c, 'the part still below the target');
        System.assertEquals(500000, claim.Base_At_Exceed_Rate__c, 'and the part beyond it');
        // 500,000 at 1.5% = 7,500 plus 500,000 at 2% = 10,000
        System.assertEquals(17500, claim.Calculated_Commission__c,
            'the two parts are added before rounding, not rounded separately');
    }

    @IsTest
    static void pastTheTargetEverythingEarnsTheExceedRate() {
        Project__c project = setUpProject('T Past', 'Value', 500000);
        Id me = advisor();
        sell(project.Id, me, 1000000, Date.newInstance(2026, 2, 1));   // takes them past 500,000

        Test.startTest();
        Opportunity second = sell(project.Id, me, 1000000, Date.newInstance(2026, 5, 1));
        Test.stopTest();

        Commission_Claim__c claim = advisorClaim(second.Id);
        System.assertEquals('Exceed', claim.Rate_Band__c, 'the target was already passed');
        System.assertEquals(0, claim.Base_At_Current_Rate__c, 'none of it is below the line');
        System.assertEquals(20000, claim.Calculated_Commission__c, '2% of a million');
        System.assertEquals(2, claim.Exceed_Rate_Applied__c, 'the exceed rate used is written down');
    }

    @IsTest
    static void noTargetMeansTheCurrentRateOnEverything() {
        // the fixture leaves Senior Manager without a target
        Project__c project = setUpProject('T None', 'Units', null);
        Id me = advisor();

        Test.startTest();
        Opportunity sale = sell(project.Id, me, 1000000, Date.newInstance(2026, 3, 1));
        Test.stopTest();

        Commission_Claim__c claim = advisorClaim(sale.Id);
        System.assertEquals('No Target', claim.Rate_Band__c,
            'a target of nothing is not a target of zero, which the first sale would pass');
        System.assertEquals(15000, claim.Calculated_Commission__c, 'the current rate on the whole sale');
    }

    @IsTest
    static void everyClaimOfOneSaleSharesTheSameCreditDay() {
        Project__c project = setUpProject('T Credit', 'Units', 10);
        Id me = advisor();
        Date signed = Date.newInstance(2026, 7, 9);

        Test.startTest();
        Opportunity sale = sell(project.Id, me, 1000000, signed);
        Test.stopTest();

        for (Commission_Claim__c claim : [SELECT Credit_Date__c, Target_Period_Key__c, Designation__c
                                          FROM Commission_Claim__c WHERE Opportunity__c = :sale.Id]) {
            System.assertEquals(signed, claim.Credit_Date__c,
                claim.Designation__c + ' counts on the day the SPA was signed, not on its own event day');
        }
    }

    @IsTest
    static void aClaimStartsItsOwnPayoutChain() {
        Project__c project = setUpProject('T Chain', 'Units', 10);
        Test.startTest();
        Opportunity sale = sell(project.Id, advisor(), 1000000, Date.newInstance(2026, 3, 1));
        Test.stopTest();

        Commission_Claim__c claim = advisorClaim(sale.Id);
        System.assertEquals(claim.Claim_Key__c, claim.Payout_Key__c,
            'an original claim heads its own chain, so a later top up can point back at it');
    }

    /** A channel partner with a completed contract for the project that names its own commission rates. */
    private static Account partnerWithContract(String name, Id projectId, Decimal current, Decimal exceed, Date signedOn) {
        Id rt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName()
            .get('Channel_Partner').getRecordTypeId();
        Account agency = new Account(Name = name, RecordTypeId = rt);
        insert agency;
        if (current != null) {
            insert new Contract(AccountId = agency.Id, Project__c = projectId, Status = 'Draft',
                StartDate = Date.newInstance(2026, 1, 1), ContractTerm = 12,
                Contract_Stage__c = 'Completed', Signed_On__c = signedOn,
                Contract_Start__c = Date.newInstance(2026, 1, 1),
                Contract_End__c = Date.newInstance(2026, 12, 31),
                Commission_Current_Rate__c = current, Commission_Exceed_Rate__c = exceed);
        }
        return agency;
    }

    private static Commission_Claim__c cpClaim(Id saleId) {
        return [SELECT Calculated_Commission__c, Commission_Rate__c, Rate_Band__c
                FROM Commission_Claim__c
                WHERE Opportunity__c = :saleId AND Designation__c = 'CP_External' LIMIT 1];
    }

    /** Sets the channel partner rate on the approved configuration and gives it a target. */
    private static void cpTerms(Id projectId, Decimal current, Decimal exceed, Decimal target) {
        CommissionTriggerHandler.bypass = true;
        Commission_Rate__c cp = [SELECT Id FROM Commission_Rate__c
                                 WHERE Config__r.Project__c = :projectId AND Designation__c = 'CP_External'];
        update new Commission_Rate__c(Id = cp.Id, Current_Rate__c = current,
            Exceed_Rate__c = exceed, Target__c = target, Target_Basis__c = 'Units',
            Target_Period__c = 'Configuration Period');
        CommissionTriggerHandler.bypass = false;
    }

    private static Opportunity cpSale(Id projectId, Id agencyId, Decimal total) {
        Opportunity sale = new Opportunity(Name = 'CP sale', StageName = 'Prospecting',
            CloseDate = Date.newInstance(2026, 8, 1), Project__c = projectId,
            Channel_Partner__c = agencyId, Total_Amount_Including_Tax__c = total);
        insert sale;
        sale.SPA_Signed_Date__c = Date.newInstance(2026, 3, 1);
        update sale;
        return sale;
    }

    @IsTest
    static void aPartnerWithRatesInTheirContractIsPaidOnThose() {
        Project__c project = setUpProject('CP Contract', 'Units', 10);
        cpTerms(project.Id, 2, 3, 5);
        Account agency = partnerWithContract('Agency A', project.Id, 4, 6, Date.newInstance(2026, 2, 1));

        Test.startTest();
        Opportunity sale = cpSale(project.Id, agency.Id, 1000000);
        Test.stopTest();

        Commission_Claim__c claim = cpClaim(sale.Id);
        System.assertEquals(4, claim.Commission_Rate__c,
            'the rate comes from the partner contract, not the 2% on the configuration');
        System.assertEquals(40000, claim.Calculated_Commission__c, '4% of a million');
    }

    @IsTest
    static void aPartnerWithNoRatesInTheirContractFallsBackToTheProject() {
        Project__c project = setUpProject('CP Fallback', 'Units', 10);
        cpTerms(project.Id, 2, 3, 5);
        Account agency = partnerWithContract('Agency B', project.Id, null, null, null);

        Test.startTest();
        Opportunity sale = cpSale(project.Id, agency.Id, 1000000);
        Test.stopTest();

        Commission_Claim__c claim = cpClaim(sale.Id);
        System.assertEquals(2, claim.Commission_Rate__c,
            'with nothing on the contract the project rate is used');
        System.assertEquals(20000, claim.Calculated_Commission__c, '2% of a million');
    }

    @IsTest
    static void aContractWithOnlyOneOfTheTwoRatesFallsBack() {
        Project__c project = setUpProject('CP Half', 'Units', 10);
        cpTerms(project.Id, 2, 3, 5);
        Id rt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName()
            .get('Channel_Partner').getRecordTypeId();
        Account agency = new Account(Name = 'Agency E', RecordTypeId = rt);
        insert agency;
        // the current rate is filled in but the exceed rate was forgotten
        insert new Contract(AccountId = agency.Id, Project__c = project.Id, Status = 'Draft',
            StartDate = Date.newInstance(2026,1,1), ContractTerm = 12,
            Contract_Stage__c = 'Completed', Signed_On__c = Date.newInstance(2026, 2, 1),
            Contract_Start__c = Date.newInstance(2026, 1, 1),
            Contract_End__c = Date.newInstance(2026, 12, 31),
            Commission_Current_Rate__c = 8, Commission_Exceed_Rate__c = null);

        Test.startTest();
        Opportunity sale = cpSale(project.Id, agency.Id, 1000000);
        Test.stopTest();

        System.assertEquals(2, cpClaim(sale.Id).Commission_Rate__c,
            'half a pair cannot price a sale past the target, so the project rate is used');
        System.assertEquals(20000, cpClaim(sale.Id).Calculated_Commission__c,
            'and the money follows the project rate, not the 8% on the contract');
    }

    @IsTest
    static void anEmptyContractFallsBack() {
        Project__c project = setUpProject('CP Empty', 'Units', 10);
        cpTerms(project.Id, 2, 3, 5);
        Id rt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName()
            .get('Channel_Partner').getRecordTypeId();
        Account agency = new Account(Name = 'Agency F', RecordTypeId = rt);
        insert agency;
        // a completed contract that simply says nothing about commission
        insert new Contract(AccountId = agency.Id, Project__c = project.Id, Status = 'Draft',
            StartDate = Date.newInstance(2026,1,1), ContractTerm = 12,
            Contract_Stage__c = 'Completed', Signed_On__c = Date.newInstance(2026, 2, 1),
            Contract_Start__c = Date.newInstance(2026, 1, 1),
            Contract_End__c = Date.newInstance(2026, 12, 31));

        Test.startTest();
        Opportunity sale = cpSale(project.Id, agency.Id, 1000000);
        Test.stopTest();

        System.assertEquals(2, cpClaim(sale.Id).Commission_Rate__c,
            'an empty contract changes nothing: the project rate stands');
    }

    @IsTest
    static void theMostRecentCompletedContractWins() {
        Project__c project = setUpProject('CP Recent', 'Units', 10);
        cpTerms(project.Id, 2, 3, 5);
        Id rt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName()
            .get('Channel_Partner').getRecordTypeId();
        Account agency = new Account(Name = 'Agency C', RecordTypeId = rt);
        insert agency;
        insert new List<Contract>{
            new Contract(AccountId = agency.Id, Project__c = project.Id, Status = 'Draft', StartDate = Date.newInstance(2026,1,1),
                ContractTerm = 12, Contract_Stage__c = 'Completed',
                Signed_On__c = Date.newInstance(2025, 1, 1),
                Contract_Start__c = Date.newInstance(2025, 1, 1),
                Contract_End__c = Date.newInstance(2025, 12, 31),
                Commission_Current_Rate__c = 1, Commission_Exceed_Rate__c = 2),
            new Contract(AccountId = agency.Id, Project__c = project.Id, Status = 'Draft', StartDate = Date.newInstance(2026,1,1),
                ContractTerm = 12, Contract_Stage__c = 'Completed',
                Signed_On__c = Date.newInstance(2026, 2, 1),
                Contract_Start__c = Date.newInstance(2026, 1, 1),
                Contract_End__c = Date.newInstance(2026, 12, 31),
                Commission_Current_Rate__c = 5, Commission_Exceed_Rate__c = 7)
        };

        Test.startTest();
        Opportunity sale = cpSale(project.Id, agency.Id, 1000000);
        Test.stopTest();

        System.assertEquals(5, cpClaim(sale.Id).Commission_Rate__c,
            'the newer contract decides, not the older one');
    }

    @IsTest
    static void anUnfinishedContractIsIgnored() {
        Project__c project = setUpProject('CP Draft', 'Units', 10);
        cpTerms(project.Id, 2, 3, 5);
        Id rt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName()
            .get('Channel_Partner').getRecordTypeId();
        Account agency = new Account(Name = 'Agency D', RecordTypeId = rt);
        insert agency;
        insert new Contract(AccountId = agency.Id, Project__c = project.Id, Status = 'Draft',
            StartDate = Date.newInstance(2026,1,1), ContractTerm = 12,
            Contract_Stage__c = 'Signed',          // not Completed
            Signed_On__c = Date.newInstance(2026, 2, 1),
            Contract_Start__c = Date.newInstance(2026, 1, 1),
            Contract_End__c = Date.newInstance(2026, 12, 31),
            Commission_Current_Rate__c = 9, Commission_Exceed_Rate__c = 9);

        Test.startTest();
        Opportunity sale = cpSale(project.Id, agency.Id, 1000000);
        Test.stopTest();

        System.assertEquals(2, cpClaim(sale.Id).Commission_Rate__c,
            'only a completed contract may set the rate');
    }

    @IsTest
    static void aContractForAnotherProjectIsIgnored() {
        Project__c project = setUpProject('CP Other', 'Units', 10);
        cpTerms(project.Id, 2, 3, 5);
        Project__c elsewhere = setUpProject('CP Elsewhere', 'Units', 10);
        // the partner's contract is for another project
        Account agency = partnerWithContract('Agency G', elsewhere.Id, 7, 8, Date.newInstance(2026, 2, 1));

        Test.startTest();
        Opportunity sale = cpSale(project.Id, agency.Id, 1000000);
        Test.stopTest();

        System.assertEquals(2, cpClaim(sale.Id).Commission_Rate__c,
            'a contract prices only sales of its own project');
    }

    @IsTest
    static void anExecutivesSaleIsPricedOnTheChannelPartnersContract() {
        Project__c project = setUpProject('CP Team', 'Units', 10);
        cpTerms(project.Id, 2, 3, 5);
        Account head = partnerWithContract('Agency H', project.Id, 4, 6, Date.newInstance(2026, 2, 1));
        Id rt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName()
            .get('Channel_Partner').getRecordTypeId();
        Account executive = new Account(Name = 'Agency H Executive', RecordTypeId = rt, Channel_Head__c = head.Id);
        insert executive;

        Test.startTest();
        Opportunity sale = cpSale(project.Id, executive.Id, 1000000);
        Test.stopTest();

        System.assertEquals(4, cpClaim(sale.Id).Commission_Rate__c,
            'contracts are the channel partner\'s, so their executive\'s sale is priced on it');
    }

    @IsTest
    static void theContractInForceWhenTheSpaWasSignedWins() {
        Project__c project = setUpProject('CP In Force', 'Units', 10);
        cpTerms(project.Id, 2, 3, 5);
        Id rt = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName()
            .get('Channel_Partner').getRecordTypeId();
        Account agency = new Account(Name = 'Agency I', RecordTypeId = rt);
        insert agency;
        // two contracts for the same project: the newer one starts after the SPA (signed 1 March 2026)
        insert new List<Contract>{
            new Contract(AccountId = agency.Id, Project__c = project.Id, Status = 'Draft', StartDate = Date.newInstance(2026,1,1),
                ContractTerm = 12, Contract_Stage__c = 'Completed',
                Signed_On__c = Date.newInstance(2026, 1, 5),
                Contract_Start__c = Date.newInstance(2026, 1, 1),
                Contract_End__c = Date.newInstance(2026, 12, 31),
                Commission_Current_Rate__c = 4, Commission_Exceed_Rate__c = 6),
            new Contract(AccountId = agency.Id, Project__c = project.Id, Status = 'Draft', StartDate = Date.newInstance(2026,6,1),
                ContractTerm = 12, Contract_Stage__c = 'Completed',
                Signed_On__c = Date.newInstance(2026, 5, 20),
                Contract_Start__c = Date.newInstance(2026, 6, 1),
                Contract_End__c = Date.newInstance(2027, 5, 31),
                Commission_Current_Rate__c = 9, Commission_Exceed_Rate__c = 9)
        };

        Test.startTest();
        Opportunity sale = cpSale(project.Id, agency.Id, 1000000);
        Test.stopTest();

        System.assertEquals(4, cpClaim(sale.Id).Commission_Rate__c,
            'the contract in force on the SPA date decides, not the newer one that started later');
    }

    @IsTest
    static void periodKeysSeparateMonthsQuartersAndYears() {
        Date day = Date.newInstance(2026, 11, 20);
        System.assertEquals('2026-11', CommissionTargets.periodKeyOf('Month', day, null));
        System.assertEquals('2026Q4', CommissionTargets.periodKeyOf('Quarter', day, null));
        System.assertEquals('2026', CommissionTargets.periodKeyOf('Year', day, null));
        System.assertEquals('2026Q1', CommissionTargets.periodKeyOf('Quarter', Date.newInstance(2026, 1, 1), null));
    }
}