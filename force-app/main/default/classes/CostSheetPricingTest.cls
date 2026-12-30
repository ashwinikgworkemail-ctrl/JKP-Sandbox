@IsTest
private class CostSheetPricingTest {

    private static final Date TODAY = Date.today();

    @TestSetup
    static void setup() {
        Project__c proj = new Project__c(
            Name = 'Pricing Project', Email__c = 'projects@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612
        );
        insert proj;
        Block__c block = new Block__c(Name = 'Pricing Tower', Project__c = proj.Id);
        insert block;
        Floor__c floor = new Floor__c(Floor_No__c = 1, Block__c = block.Id, Project__c = proj.Id);
        insert floor;
        Unit__c unit = new Unit__c(Unit_Name_Code__c = 'PRC-101', Status__c = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'), Floor__c = floor.Id,
            Material_Code__c = 'MAT-PRC-101', Sales_Organization__c = '5055', Material_Tax_Classification__c = '1');
        Unit__c taken = new Unit__c(Unit_Name_Code__c = 'PRC-102', Status__c = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'On Hold'), Floor__c = floor.Id,
            Material_Code__c = 'MAT-PRC-102', Sales_Organization__c = '5055');
        insert new List<Unit__c>{ unit, taken };
        Parking__c park = new Parking__c(Project__c = proj.Id, Block__c = block.Id, Parking_Type__c = 'Car',
            Total_Parking__c = 1, Available_Parking__c = 1, Status__c = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'), Material_Code__c = 'MAT-CP-1',
            Sales_Organization__c = '5055', Material_Tax_Classification__c = '1');
        insert park;

        insert new List<Pricing_Master__c>{
            // An older list price, superseded by the newer one.
            price(unit.Id, null, 'ZJPS', 40000000, TODAY.addYears(-2), TODAY.addYears(-1)),
            price(unit.Id, null, 'ZJPS', 46000000, TODAY.addYears(-1), Date.newInstance(4000, 12, 31)),
            price(unit.Id, null, 'ZJPZ', 1000000, TODAY.addYears(-1), null),
            price(unit.Id, null, 'ZJPL', 9000000, TODAY.addYears(-1), null),
            price(null, park.Id, 'ZJPS', 2500000, TODAY.addYears(-1), null)
        };
        insert new Tax_Master__c(Name = 'AE 8/1 18%', Tax_Code__c = 'AE', Description__c = 'JKP_Taxable Taxable', Active__c = true,
            Tax__c = 18, Customer_Tax_Classification__c = '8', Material_Tax_Classification__c = '1', From_Date__c = TODAY.addYears(-1));

        List<Payment_Schedule_Master__c> milestones = new List<Payment_Schedule_Master__c>{
            new Payment_Schedule_Master__c(Name = 'Booking', Project__c = proj.Id, Installment_Sequence__c = 1, SAP_Milestone_No__c = 'M1'),
            new Payment_Schedule_Master__c(Name = 'Structure', Project__c = proj.Id, Installment_Sequence__c = 2, SAP_Milestone_No__c = 'M2')
        };
        insert milestones;
        Payment_Scheme__c standard = new Payment_Scheme__c(Name = 'Standard 10/90', Project__c = proj.Id, Block__c = block.Id, IsStandard__c = true);
        insert standard;
        insert new List<Payment_Scheme_Installment__c>{
            new Payment_Scheme_Installment__c(Payment_Scheme__c = standard.Id, Payment_Schedule_Master__c = milestones[0].Id,
                Installment__c = 10, Display_Order__c = 1, Type__c = 'Agreement'),
            new Payment_Scheme_Installment__c(Payment_Scheme__c = standard.Id, Payment_Schedule_Master__c = milestones[1].Id,
                Installment__c = 90, Display_Order__c = 2, Type__c = 'Agreement')
        };

        insert new Opportunity(Name = 'Pricing Booking', StageName = 'Proposal/Quotation', CloseDate = TODAY.addDays(30),
            Project__c = proj.Id, CurrencyIsoCode = 'LKR', Email__c = 'buyer@example.com');
    }

    private static Pricing_Master__c price(Id unitId, Id parkingId, String type, Decimal amount, Date validFrom, Date validTo) {
        return new Pricing_Master__c(Name = type + ' ' + validFrom, Unit__c = unitId, Parking__c = parkingId, Condition_Type__c = type,
            Amount__c = amount, CurrencyIsoCode = 'LKR', Sales_Organization__c = '5055', Distribution_Channel__c = '80',
            Valid_From__c = validFrom, Valid_To__c = validTo);
    }

    private static Opportunity opp() {
        return [SELECT Id, Name, Project__c FROM Opportunity WHERE Name = 'Pricing Booking'];
    }
    private static Unit__c unit(String code) {
        return [SELECT Id FROM Unit__c WHERE Unit_Name_Code__c = :code];
    }
    private static Parking__c parking() {
        return [SELECT Id FROM Parking__c WHERE Material_Code__c = 'MAT-CP-1'];
    }
    private static Id blockId() {
        return [SELECT Id FROM Block__c WHERE Name = 'Pricing Tower'].Id;
    }
    private static Payment_Scheme__c standardScheme() {
        return [SELECT Id FROM Payment_Scheme__c WHERE Name = 'Standard 10/90'];
    }

    @IsTest
    static void pricesEveryValidConditionWithTax() {
        CostSheetPricing.Result r = CostSheetPricing.price(opp().Id, unit('PRC-101').Id, new List<Id>{ parking().Id }, TODAY, 0, null);

        Map<String, Pricing_Element__c> byKey = new Map<String, Pricing_Element__c>();
        for (Pricing_Element__c pe : r.lines) {
            byKey.put(pe.Condition_Type__c + (pe.Parking__c != null ? '-park' : ''), pe);
        }
        Assert.areEqual(3, r.lines.size(), 'list price, land value, car park');
        Assert.areEqual(46000000, byKey.get('ZJPS').Amount__c, 'the newest list price wins');
        Assert.areEqual(18, byKey.get('ZJPS').Tax_Percentage__c);
        Assert.areEqual(8280000, byKey.get('ZJPS').Tax_Amount__c);
        Assert.isFalse(byKey.containsKey('ZJPZ'), 'a discount in Pricing Master is ignored');
        Assert.isTrue(byKey.get('ZJPL').Statistical__c, 'land value is statistical');
        Assert.areEqual(0, byKey.get('ZJPL').Tax_Amount__c);
        Assert.areEqual('MAT-PRC-101', byKey.get('ZJPS').Material_Code__c);
        Assert.areEqual(450000, byKey.get('ZJPS-park').Tax_Amount__c, 'the car park is taxed by its own classification');

        Assert.areEqual(46000000 + 2500000, r.netExcludingTax, 'land value is not part of the price');
        Assert.areEqual(8280000 + 450000, r.tax);
        Assert.areEqual(r.netExcludingTax + r.tax, r.total);
        Assert.areEqual(18, r.unitTaxPercentage);
        Assert.areEqual('80', r.distributionChannel);
    }

    @IsTest
    static void eachDiscountTypeHasItsOwnSapCondition() {
        CostSheetPricing.Result special = CostSheetPricing.price(opp().Id, unit('PRC-101').Id, null, TODAY, 500000, CostSheetDiscount.TYPE_SPECIAL);
        Assert.areEqual('ZJPD', special.lines[special.lines.size() - 1].Condition_Type__c);

        CostSheetPricing.Result onSpot = CostSheetPricing.price(opp().Id, unit('PRC-101').Id, null, TODAY, 500000, CostSheetDiscount.TYPE_ON_SPOT);
        Pricing_Element__c discount = onSpot.lines[onSpot.lines.size() - 1];
        Assert.areEqual('ZJPZ', discount.Condition_Type__c);
        Assert.areEqual(-500000, discount.Amount__c);
        Assert.areEqual(-90000, discount.Tax_Amount__c);
        Assert.areEqual(special.total, onSpot.total, 'the condition type does not change the price');

        try {
            CostSheetPricing.price(opp().Id, unit('PRC-101').Id, null, TODAY, 99000000, null);
            Assert.fail('a discount above the unit price is refused');
        } catch (CostSheetPricing.PricingException e) {
            Assert.isTrue(e.getMessage().contains('more than'), e.getMessage());
        }
    }

    @IsTest
    static void aCounterAmountLeavesSapsOwnAdditionalDiscountAlone() {
        CostSheetPricing.Result r = CostSheetPricing.price(opp().Id, unit('PRC-101').Id, null, TODAY, 500000, CostSheetDiscount.TYPE_ON_SPOT);
        Cost_Sheet__c cs = new Cost_Sheet__c(Opportunity__c = opp().Id, Unit__c = unit('PRC-101').Id, Payment_Scheme__c = standardScheme().Id,
            Discount_Amount__c = 500000, Discount_Type__c = CostSheetDiscount.TYPE_ON_SPOT, Counter_Discount_Amount__c = 450000,
            Approval_Level__c = 1, Approval_Route__c = JSON.serialize(new List<CostSheetDiscount.Slab>{
                new CostSheetDiscount.Slab(1, 1000000, 'Senior Manager Sales') }));
        insert cs;
        for (Pricing_Element__c pe : r.lines) {
            pe.Cost_Sheet__c = cs.Id;
        }
        // Sheets made before Pricing Master discounts were ignored can hold one
        r.lines.add(new Pricing_Element__c(Cost_Sheet__c = cs.Id, Line_Name__c = 'Additional Discount', Condition_Type__c = 'ZJPZ',
            Material_Unit__c = unit('PRC-101').Id, Pricing_Master__c = [SELECT Id FROM Pricing_Master__c WHERE Condition_Type__c = 'ZJPZ'].Id,
            Quantity__c = 1, Rate__c = -1000000, Amount__c = -1000000, Tax_Percentage__c = 18, Tax_Amount__c = -180000, Sequence__c = 0));
        insert r.lines;

        CostSheetDiscount.applyCounter(cs.Id);

        List<Pricing_Element__c> discounts = [SELECT Amount__c, Tax_Amount__c, Pricing_Master__c FROM Pricing_Element__c
                                              WHERE Cost_Sheet__c = :cs.Id AND Condition_Type__c = 'ZJPZ' ORDER BY Sequence__c];
        Assert.areEqual(2, discounts.size(), 'SAP\'s own and the advisor\'s');
        Assert.areEqual(-1000000, discounts[0].Amount__c, 'the SAP line is untouched');
        Assert.areEqual(-450000, discounts[1].Amount__c);
        Assert.areEqual(-81000, discounts[1].Tax_Amount__c);
        Assert.areEqual(1, [SELECT Discount_Percent__c FROM Cost_Sheet__c WHERE Id = :cs.Id].Discount_Percent__c, '450,000 of 45,000,000');
    }

    @IsTest
    static void aSavedSheetHoldsTheOnSpotDiscountAsAdditionalDiscount() {
        activeDiscountFlow();

        Id sheetId = CostSheetGenerationController.saveCostSheet(opp().Id, unit('PRC-101').Id, standardScheme().Id,
            new List<Id>(), CostSheetDiscount.TYPE_ON_SPOT, 450000, 1, null, null);

        Assert.areEqual(CostSheetDiscount.TYPE_ON_SPOT, [SELECT Discount_Type__c FROM Cost_Sheet__c WHERE Id = :sheetId].Discount_Type__c);
        Pricing_Element__c line = ownDiscount(sheetId);
        Assert.areEqual('ZJPZ', line.Condition_Type__c);
        Assert.areEqual(-450000, line.Amount__c);
    }

    @IsTest
    static void aSavedSheetHoldsTheSpecialDiscountAsDiscount() {
        approvedSpecialDiscount();

        Id sheetId = CostSheetGenerationController.saveCostSheet(opp().Id, unit('PRC-101').Id, standardScheme().Id,
            new List<Id>(), CostSheetDiscount.TYPE_SPECIAL, 0, 0, null, null);

        Cost_Sheet__c sheet = [SELECT Discount_Type__c, Discount_Percent__c FROM Cost_Sheet__c WHERE Id = :sheetId];
        Assert.areEqual(CostSheetDiscount.TYPE_SPECIAL, sheet.Discount_Type__c);
        Assert.areEqual(10, sheet.Discount_Percent__c, 'the percentage is of the price before the special discount');
        Pricing_Element__c line = ownDiscount(sheetId);
        Assert.areEqual('ZJPD', line.Condition_Type__c);
        Assert.areEqual(-4600000, line.Amount__c, '10% of the list price');
    }

    @IsTest
    static void theAdvisorPicksTheDiscountTypeWhenTheUnitHasBoth() {
        activeDiscountFlow();
        approvedSpecialDiscount();

        Id sheetId = CostSheetGenerationController.saveCostSheet(opp().Id, unit('PRC-101').Id, standardScheme().Id,
            new List<Id>(), CostSheetDiscount.TYPE_ON_SPOT, 450000, 1, null, null);
        Cost_Sheet__c onSpot = [SELECT Discount_Type__c, Discount_Amount__c, Special_Discount__c FROM Cost_Sheet__c WHERE Id = :sheetId];
        Assert.areEqual(CostSheetDiscount.TYPE_ON_SPOT, onSpot.Discount_Type__c);
        Assert.areEqual(450000, onSpot.Discount_Amount__c, 'the amount the advisor entered, not the Special Discount');
        Assert.isNull(onSpot.Special_Discount__c);
        Assert.areEqual('ZJPZ', ownDiscount(sheetId).Condition_Type__c, 'only one discount line');

        Id withoutId = CostSheetGenerationController.saveCostSheet(opp().Id, unit('PRC-101').Id, standardScheme().Id,
            new List<Id>(), null, 0, 0, 'No discount after all', null);
        Cost_Sheet__c without = [SELECT Discount_Type__c, Discount_Amount__c, Discount_Approval_Status__c FROM Cost_Sheet__c WHERE Id = :withoutId];
        Assert.isNull(without.Discount_Type__c, 'the Special Discount is not added when the advisor answers No');
        Assert.areEqual(0, without.Discount_Amount__c);
        Assert.areEqual(CostSheetDiscount.STATUS_NOT_REQUIRED, without.Discount_Approval_Status__c);
    }

    @IsTest
    static void aDiscountThatCannotBeGivenIsRefused() {
        assertDiscountRefused(CostSheetDiscount.TYPE_SPECIAL, 0, 'no approved Special Discount today');
        assertDiscountRefused(CostSheetDiscount.TYPE_ON_SPOT, 450000, 'no approved, active discount flow');
        assertDiscountRefused(null, 450000, 'Choose the type of discount');
        activeDiscountFlow();
        assertDiscountRefused(CostSheetDiscount.TYPE_ON_SPOT, 0, 'Enter the amount');
    }

    private static void assertDiscountRefused(String discountType, Decimal amount, String expected) {
        try {
            CostSheetGenerationController.saveCostSheet(opp().Id, unit('PRC-101').Id, standardScheme().Id,
                new List<Id>(), discountType, amount, 0, null, null);
            Assert.fail('The discount should be refused: ' + expected);
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains(expected), e.getMessage());
        }
    }

    /** The project can give On Spot discounts of up to 1,000,000. */
    private static void activeDiscountFlow() {
        Discount_Master__c master = new Discount_Master__c(Project__c = opp().Project__c);
        insert master;
        insert new Discount_LineItem__c(Discount_Master__c = master.Id, Minimum__c = 1, Maximum__c = 1000000, Roles__c = 'Senior Manager Sales');
        update new Discount_Master__c(Id = master.Id, Status__c = 'Approved', Active__c = true);
    }

    /** Unit PRC-101 has an approved Special Discount of 10%. */
    private static void approvedSpecialDiscount() {
        Special_Discount__c sd = new Special_Discount__c(Project__c = opp().Project__c, Discount_Type__c = 'Percentage',
            Discount_Percentage__c = 10, Start_Date__c = TODAY, End_Date__c = TODAY.addDays(30));
        insert sd;
        insert new Special_Discount_Unit__c(Special_Discount__c = sd.Id, Unit__c = unit('PRC-101').Id);
        update new Special_Discount__c(Id = sd.Id, Status__c = 'Pending Approval');
        update new Special_Discount__c(Id = sd.Id, Status__c = 'Approved');
    }

    private static Pricing_Element__c ownDiscount(Id sheetId) {
        return [SELECT Condition_Type__c, Amount__c FROM Pricing_Element__c
                WHERE Cost_Sheet__c = :sheetId AND Pricing_Master__c = null AND Amount__c < 0];
    }

    @IsTest
    static void noListPriceStopsPricing() {
        try {
            CostSheetPricing.price(opp().Id, unit('PRC-102').Id, null, TODAY, 0, null);
            Assert.fail('a unit without an SAP list price cannot be priced');
        } catch (CostSheetPricing.PricingException e) {
            Assert.isTrue(e.getMessage().contains('ZJPS'), e.getMessage());
        }
        // The same unit, priced for a channel partner booking (channel 81), finds nothing either.
        Account partner = new Account(Name = 'Partner');
        insert partner;
        Opportunity o = opp();
        try {
            update new Opportunity(Id = o.Id, Channel_Partner__c = partner.Id);
        } catch (Exception e) {
            return; // the org may restrict the lookup to partner accounts; the channel rule is covered above
        }
        try {
            CostSheetPricing.price(o.Id, unit('PRC-101').Id, null, TODAY, 0, null);
            Assert.fail('prices are for channel 80 only');
        } catch (CostSheetPricing.PricingException e) {
            Assert.isTrue(e.getMessage().contains('81'), e.getMessage());
        }
    }

    @IsTest
    static void loadOffersAvailableUnitsAndProjectPlans() {
        CostSheetGenerationController.fetchDataWrapper data = CostSheetGenerationController.getOnLoadData(opp().Id);
        Assert.isNull(data.errorMessage, 'the booking loads without an error');
        Assert.areEqual(1, data.unitList.size(), 'the unit on hold is not offered');
        Assert.areEqual(1, data.schemeList.size());
        Assert.areEqual(1, data.parkingList.size());
        Assert.areEqual(2, data.milestoneList.size());
        Assert.isFalse(data.discountAvailable, 'no active discount flow');

        CostSheetPricing.Result r = CostSheetGenerationController.getPricing(opp().Id, unit('PRC-101').Id, new List<Id>());
        Assert.areEqual(2, r.lines.size());
    }

    @IsTest
    static void specialPlanWithDatesIsSpecialAndMustAddUpTo100() {
        Opportunity o = opp();
        List<Payment_Schedule_Master__c> ms = [SELECT Id FROM Payment_Schedule_Master__c ORDER BY Installment_Sequence__c];
        String bad = JSON.serialize(new List<Map<String, Object>>{
            new Map<String, Object>{ 'milestoneId' => ms[0].Id, 'percent' => 10 }
        });
        try {
            CostSheetGenerationController.saveSpecialPlan(o.Id, unit('PRC-101').Id, null, bad, null);
            Assert.fail('10% is not a whole plan');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('100%'), e.getMessage());
        }

        String rows = JSON.serialize(new List<Map<String, Object>>{
            new Map<String, Object>{ 'milestoneId' => ms[0].Id, 'percent' => 25, 'dueDate' => String.valueOf(TODAY.addDays(10)) },
            new Map<String, Object>{ 'milestoneId' => ms[1].Id, 'percent' => 75 }
        });
        Id schemeId = CostSheetGenerationController.saveSpecialPlan(o.Id, unit('PRC-101').Id, 'Mixed Plan', rows, standardScheme().Id);
        Payment_Scheme__c plan = [SELECT IsStandard__c, Opportunity__c, Block__c FROM Payment_Scheme__c WHERE Id = :schemeId];
        Assert.isFalse(plan.IsStandard__c, 'a mix of dated and milestone rows is special');
        Assert.areEqual(o.Id, plan.Opportunity__c);
        Assert.isNotNull(plan.Block__c);
        Assert.areEqual(2, [SELECT COUNT() FROM Payment_Scheme_Installment__c WHERE Payment_Scheme__c = :schemeId]);
        Assert.areEqual(2, CostSheetGenerationController.getSchemeInstallments(schemeId).size());
    }

    private static void assertPlanRefused(Map<String, Object> row, String expected) {
        try {
            CostSheetGenerationController.saveSpecialPlan(opp().Id, unit('PRC-101').Id, null, JSON.serialize(new List<Object>{ row }), null);
            Assert.fail('The row should be refused: ' + expected);
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains(expected), e.getMessage());
        }
    }

    private static void assertCustomizationRefused(Map<String, Object> row, String expected) {
        try {
            CostSheetGenerationController.saveCostSheet(opp().Id, unit('PRC-101').Id, standardScheme().Id, null, null, 0, 0, null,
                JSON.serialize(new List<Object>{ row }));
            Assert.fail('The customization should be refused: ' + expected);
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains(expected), e.getMessage());
        }
    }

    @IsTest
    static void aSpecialPlanTakesNamedInstallmentsWithAnAgreedDate() {
        Map<String, Object> row = new Map<String, Object>{ 'percent' => 100 };
        assertPlanRefused(row, 'installment name');
        row.put('name', 'On handover');
        assertPlanRefused(row, 'agreed date');
        row.put('dueDate', String.valueOf(TODAY.addDays(30)));

        Opportunity o = opp();
        Payment_Schedule_Master__c milestone = [SELECT Id FROM Payment_Schedule_Master__c WHERE SAP_Milestone_No__c = 'M1'];
        Id schemeId = CostSheetGenerationController.saveSpecialPlan(o.Id, unit('PRC-101').Id, 'Named Plan', JSON.serialize(new List<Object>{
            new Map<String, Object>{ 'milestoneId' => milestone.Id, 'percent' => 40, 'lateInterest' => true },
            new Map<String, Object>{ 'name' => 'On handover', 'percent' => 60, 'dueDate' => String.valueOf(TODAY.addDays(30)),
                'lateInterest' => true }
        }), null);
        Assert.isFalse([SELECT IsStandard__c FROM Payment_Scheme__c WHERE Id = :schemeId].IsStandard__c);

        Id sheetId = CostSheetGenerationController.saveCostSheet(o.Id, unit('PRC-101').Id, schemeId, null, null, 0, 0, null, null);
        CostSheetGenerationController.submitCostSheetForApproval(null, sheetId);
        Cost_Sheet_Payment_Schedule__c preview = [SELECT Name__c, Pay_Date__c, Due_Date__c FROM Cost_Sheet_Payment_Schedule__c
            WHERE Cost_Sheet__c = :sheetId AND Installment__c = 60];
        Assert.areEqual('On handover', preview.Name__c);
        Assert.areEqual(TODAY.addDays(30), preview.Due_Date__c, 'no milestone, so no window');
        update new Project__c(Id = o.Project__c, Allowed_Days_To_Calculate_Late_Interest__c = 3);
        Payment_Schedule__c review = FinaliseCostSheetController.generatePaymentSchedulePreview(sheetId)[1];
        Assert.areEqual('On handover', review.Name);
        Assert.areEqual(TODAY.addDays(33), review.Due_Date__c, 'the review shows the date finalise gives');
        FinaliseCostSheetController.createPaymentSchedule(o.Id, sheetId);
        Payment_Schedule__c named = [SELECT Name, Agreed_Date__c, Pay_Date__c, Due_Date__c, Apply_Late_Interest__c FROM Payment_Schedule__c
            WHERE Opportunity__c = :o.Id AND Installment__c = 60];
        Assert.areEqual('On handover', named.Name);
        Assert.areEqual(TODAY.addDays(30), named.Agreed_Date__c);
        Assert.isNull(named.Pay_Date__c, 'demanded only when its calling letter is sent');
        Assert.areEqual(TODAY.addDays(33), named.Due_Date__c, 'agreed date + the project\'s 3 allowed days');
        Assert.isTrue(named.Apply_Late_Interest__c, 'as the user chose');
        Assert.isFalse([SELECT Apply_Late_Interest__c FROM Payment_Schedule__c WHERE Opportunity__c = :o.Id AND Installment__c = 40].Apply_Late_Interest__c,
            'the milestone\'s own setting counts');
    }

    @IsTest
    static void aCustomizationOnTheCostSheetBecomesItsOwnTranche() {
        Map<String, Object> row = new Map<String, Object>();
        assertCustomizationRefused(row, 'its name');
        row.put('name', 'Kitchen island');
        assertCustomizationRefused(row, 'amount above 0');
        row.put('amount', 100000);
        row.put('taxPercent', 101);
        assertCustomizationRefused(row, 'between 0% and 100%');
        row.put('taxPercent', 18);
        assertCustomizationRefused(row, 'agreed date');
        row.put('agreedDate', String.valueOf(TODAY.addDays(20)));
        row.put('lateInterest', true);
        row.put('description', 'Marble top');

        Opportunity o = opp();
        Id sheetId = CostSheetGenerationController.saveCostSheet(o.Id, unit('PRC-101').Id, standardScheme().Id, null, null, 0, 0, null,
            JSON.serialize(new List<Object>{ row }));
        CostSheetGenerationController.submitCostSheetForApproval(null, sheetId);
        Cost_Sheet__c sheet = [SELECT Total_Customization__c, Total_Pricing_Value__c FROM Cost_Sheet__c WHERE Id = :sheetId];
        Assert.areEqual(118000, sheet.Total_Customization__c);
        Assert.areEqual(1, CostSheetGenerationController.getOnLoadData(o.Id).customizations.size(), 'a re-quote starts from it');

        Test.startTest();
        Id second = CostSheetGenerationController.saveCostSheet(o.Id, unit('PRC-101').Id, standardScheme().Id, null, null, 0, 0, 'Dropped the island', '[]');
        Assert.isTrue([SELECT Revision_Changes__c FROM Cost_Sheet__c WHERE Id = :second].Revision_Changes__c.contains('Customization: ' + Decimal.valueOf(118000).setScale(2).format()));

        Assert.areEqual(1, FinaliseCostSheetController.getCustomizations(sheetId).size());
        FinaliseCostSheetController.createPaymentSchedule(o.Id, sheetId);
        Test.stopTest();
        Payment_Schedule__c tranche = [SELECT Name, Installment__c, Installment_Sequence__c, Total_Amount_Inclusive_Of_Tax__c, Apply_Late_Interest__c, Agreed_Date__c, Pay_Date__c, Due_Date__c,
            Description__c, Status__c FROM Payment_Schedule__c WHERE Opportunity__c = :o.Id AND Schedule_Type__c = 'Customization'];
        Assert.areEqual('Kitchen island', tranche.Name);
        Assert.isNull(tranche.Installment__c, 'outside the plan\'s 100%');
        Assert.areEqual(118000, tranche.Total_Amount_Inclusive_Of_Tax__c);
        Assert.isTrue(tranche.Apply_Late_Interest__c, 'as the user chose');
        Assert.areEqual(TODAY.addDays(20), tranche.Agreed_Date__c);
        Assert.isNull(tranche.Pay_Date__c, 'demanded only when its calling letter is sent');
        Assert.areEqual(TODAY.addDays(20), tranche.Due_Date__c, 'the agreed date; this project allows no extra days');
        Assert.areEqual('Marble top', tranche.Description__c);
        Assert.areEqual(2, [SELECT COUNT() FROM Payment_Schedule__c WHERE Opportunity__c = :o.Id AND Schedule_Type__c != 'Customization']);
        Opportunity booked = [SELECT Amount, Total_Customization_Cost__c FROM Opportunity WHERE Id = :o.Id];
        Assert.areEqual(sheet.Total_Pricing_Value__c, booked.Amount, 'the price of the booking does not change');
        Assert.areEqual(118000, booked.Total_Customization_Cost__c);
    }

    @IsTest
    static void finaliseIsAllOrNothing() {
        Opportunity o = opp();
        Id sheetId = CostSheetGenerationController.saveCostSheet(o.Id, unit('PRC-101').Id, standardScheme().Id,
            new List<Id>(), null, 0, 0, null, null);
        CostSheetGenerationController.submitCostSheetForApproval(null, sheetId);
        Assert.areEqual('Booking', [SELECT Name__c FROM Cost_Sheet_Payment_Schedule__c WHERE Cost_Sheet__c = :sheetId
            ORDER BY Installment_Sequence__c LIMIT 1].Name__c, 'the preview rows carry their installment name');

        // No virtual account for the project yet: nothing may be left behind.
        try {
            FinaliseCostSheetController.finalise(o.Id, sheetId, 'WITHOUT');
            Assert.fail('finalising without a virtual account is refused');
        } catch (AuraHandledException expected) {
            Assert.isTrue(true);
        }
        Assert.areEqual(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'),
            [SELECT Status__c FROM Unit__c WHERE Id = :unit('PRC-101').Id].Status__c, 'the unit is not left On Hold');
        Assert.areEqual(0, [SELECT COUNT() FROM Payment_Schedule__c WHERE Opportunity__c = :o.Id]);
        Assert.isFalse([SELECT finalize_CostSheet__c FROM Cost_Sheet__c WHERE Id = :sheetId].finalize_CostSheet__c);

        insert new Bank_Detail__c(Project__c = o.Project__c, Active__c = true, Account_Number__c = '900100', CurrencyIsoCode = 'LKR');
        Test.startTest();
        FinaliseCostSheetController.finalise(o.Id, sheetId, 'WITHOUT');
        Test.stopTest();
        Assert.areEqual(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'On Hold'),
            [SELECT Status__c FROM Unit__c WHERE Id = :unit('PRC-101').Id].Status__c);
        Assert.areEqual(2, [SELECT COUNT() FROM Payment_Schedule__c WHERE Opportunity__c = :o.Id]);
        Assert.areEqual('Offer Letter and Deposit Collection', [SELECT StageName FROM Opportunity WHERE Id = :o.Id].StageName);
    }

    @IsTest
    static void saveCostSheetStoresSapLinesAndPreviewSchedule() {
        Opportunity o = opp();
        // SAP has completed the first milestone; the second is still open.
        Payment_Schedule_Master__c booking = [SELECT Id FROM Payment_Schedule_Master__c WHERE SAP_Milestone_No__c = 'M1'];
        booking.Completion_Date__c = Date.today();
        booking.Due_Date_Window_Period__c = 14;
        update booking;
        Id sheetId = CostSheetGenerationController.saveCostSheet(o.Id, unit('PRC-101').Id, standardScheme().Id,
            new List<Id>{ parking().Id }, null, 0, 0, null, null);
        Cost_Sheet__c sheet = [SELECT Payment_Scheme__c, Total_Pricing_Value_Excluding_Tax__c, Total_Tax_Value__c, Total_Pricing_Value__c
                               FROM Cost_Sheet__c WHERE Id = :sheetId];
        Assert.areEqual(standardScheme().Id, sheet.Payment_Scheme__c);
        Assert.areEqual(48500000, sheet.Total_Pricing_Value_Excluding_Tax__c, 'land value adds nothing');
        Assert.areEqual(8730000, sheet.Total_Tax_Value__c);
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :o.Id AND Subject = 'Finalise Cost Sheet & Generate Payment Schedule']);

        Assert.isFalse(CostSheetGenerationController.submitCostSheetForApproval(null, sheetId), 'no discount, so no approval is started');
        Cost_Sheet__c afterSubmit = [SELECT Senior_Manager_Sales_Approval_Status__c, Chief_Commercial_Approval_Status__c,
                                            Sector_Head_GMC_Approval_Status__c FROM Cost_Sheet__c WHERE Id = :sheetId];
        Assert.isNull(afterSubmit.Senior_Manager_Sales_Approval_Status__c, 'no approval, so no Pending status');
        Assert.isNull(afterSubmit.Chief_Commercial_Approval_Status__c, 'no approval, so no Pending status');
        Assert.isNull(afterSubmit.Sector_Head_GMC_Approval_Status__c, 'no approval, so no Pending status');
        List<Cost_Sheet_Payment_Schedule__c> preview = [SELECT Agreement_Value__c, Installment__c, Pay_Date__c, Due_Date__c, Status__c
                                                         FROM Cost_Sheet_Payment_Schedule__c
                                                         WHERE Cost_Sheet__c = :sheetId ORDER BY Installment_Sequence__c];
        Assert.areEqual(2, preview.size());
        Assert.areEqual(4850000, preview[0].Agreement_Value__c);
        Assert.isNull(preview[0].Pay_Date__c, 'demanded only when its calling letter is sent');
        Assert.areEqual(Date.today().addDays(14), preview[0].Due_Date__c, 'standard plan: completion date + window');
        Assert.isNull(preview[1].Due_Date__c, 'milestone not completed yet');
        Assert.areEqual('Not Due', preview[0].Status__c);
        List<Payment_Schedule__c> review = FinaliseCostSheetController.generatePaymentSchedulePreview(sheetId);
        Assert.areEqual(Date.today().addDays(14), review[0].Due_Date__c, 'the finalise review shows the same due date');

        // Finalise: the schedule comes from the cost sheet's own plan, which is standard (no dates).
        Assert.isTrue(FinaliseCostSheetController.checkStandardPaymentScheme(sheetId));
        FinaliseCostSheetController.costSheetAndTemplateWrapper fin = FinaliseCostSheetController.createPaymentSchedule(o.Id, sheetId);
        Assert.areEqual(2, fin.paymentScheduleList.size());
        Opportunity booked = [SELECT Amount, Total_Amount_Excluding_Tax__c, Total_Amount_Including_Tax__c FROM Opportunity WHERE Id = :o.Id];
        Assert.areEqual(sheet.Total_Pricing_Value_Excluding_Tax__c, booked.Total_Amount_Excluding_Tax__c, 'the booking takes the finalised totals');
        Assert.areEqual(sheet.Total_Pricing_Value__c, booked.Total_Amount_Including_Tax__c);
        Assert.areEqual(sheet.Total_Pricing_Value__c, booked.Amount, 'Amount is the price including tax');
        Assert.areEqual(standardScheme().Id, [SELECT Payment_Scheme__c FROM Opportunity WHERE Id = :o.Id].Payment_Scheme__c);
        Assert.areEqual(2, FinaliseCostSheetController.generatePaymentSchedulePreview(sheetId).size());
        Assert.areEqual(1, FinaliseCostSheetController.getRecordDetails(o.Id).costSheetRecords.size());
    }

    @IsTest
    static void saveCostSheetRefusesAPlanOfAnotherProjectAndUnavailableUnits() {
        Opportunity o = opp();
        Project__c other = new Project__c(Name = 'Other', Email__c = 'o@example.com', Location__Latitude__s = 1, Location__Longitude__s = 1);
        insert other;
        Payment_Scheme__c foreign = new Payment_Scheme__c(Name = 'Foreign', Project__c = other.Id);
        insert foreign;
        try {
            CostSheetGenerationController.saveCostSheet(o.Id, unit('PRC-101').Id, foreign.Id, null, null, 0, 0, null, null);
            Assert.fail('a plan of another project is refused');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('does not belong'), e.getMessage());
        }
        try {
            CostSheetGenerationController.saveCostSheet(o.Id, unit('PRC-102').Id, standardScheme().Id, null, null, 0, 0, null, null);
            Assert.fail('a unit on hold is refused');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('no longer available'), e.getMessage());
        }
    }

    @IsTest
    static void schemeScreenKeepsTheStandardFlagInStepWithDates() {
        Payment_Scheme__c ps = standardScheme();
        Payment_Scheme_Installment__c first = [SELECT Id FROM Payment_Scheme_Installment__c WHERE Payment_Scheme__c = :ps.Id LIMIT 1];
        update new Payment_Scheme_Installment__c(Id = first.Id, Milestone_Completion_Date__c = TODAY);
        paymentSchemeNewButtonController.syncStandardFlag(new Set<Id>{ ps.Id });
        Assert.isFalse([SELECT IsStandard__c FROM Payment_Scheme__c WHERE Id = :ps.Id].IsStandard__c);
        Assert.isFalse(FinaliseCostSheetController.isStandardScheme(ps.Id));
    }

    @IsTest
    static void missingTaxStopsPricing() {
        Unit__c u = unit('PRC-101');
        update new Unit__c(Id = u.Id, Material_Tax_Classification__c = null);
        try {
            CostSheetPricing.price(opp().Id, u.Id, new List<Id>{ parking().Id }, TODAY, 0, null);
            Assert.fail('a unit without a tax classification cannot be priced');
        } catch (CostSheetPricing.PricingException e) {
            Assert.isTrue(e.getMessage().contains('Tax is not set up'), e.getMessage());
            Assert.isTrue(e.getMessage().contains('PRC-101'), e.getMessage());
        }

        update new Unit__c(Id = u.Id, Material_Tax_Classification__c = '9');
        try {
            CostSheetPricing.price(opp().Id, u.Id, null, TODAY, 0, null);
            Assert.fail('a classification with no SAP tax condition cannot be priced');
        } catch (CostSheetPricing.PricingException e) {
            Assert.isTrue(e.getMessage().contains('classification 9'), e.getMessage());
        }
    }

    @IsTest
    static void defaultCarParksComeWithTheUnit() {
        Unit__c u = unit('PRC-101');
        Parking__c extra = parking();
        Project__c proj = [SELECT Id FROM Project__c WHERE Name = 'Pricing Project'];
        // One default car park without a price of its own (included), one with an SAP price (charged).
        Parking__c included = new Parking__c(Project__c = proj.Id, Block__c = blockId(), Total_Parking__c = 1, Available_Parking__c = 1, Parking_Type__c = 'Car', Material_Code__c = 'MAT-CP-INC',
            Unit__c = u.Id, Allocation__c = CarParkAllocation.DEFAULT_ALLOCATION, Status__c = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'));
        Parking__c chargedDefault = new Parking__c(Project__c = proj.Id, Block__c = blockId(), Total_Parking__c = 1, Available_Parking__c = 1, Parking_Type__c = 'Car', Material_Code__c = 'MAT-CP-DEF',
            Unit__c = u.Id, Allocation__c = CarParkAllocation.DEFAULT_ALLOCATION, Status__c = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'),
            Sales_Organization__c = '5055', Material_Tax_Classification__c = '1');
        insert new List<Parking__c>{ included, chargedDefault };
        insert price(null, chargedDefault.Id, 'ZJPS', 1000000, TODAY.addYears(-1), null);

        CostSheetPricing.Result r = CostSheetPricing.price(opp().Id, u.Id, new List<Id>(), TODAY, 0, null);
        Map<Id, Pricing_Element__c> byPark = new Map<Id, Pricing_Element__c>();
        for (Pricing_Element__c pe : r.lines) {
            if (pe.Parking__c != null) {
                byPark.put(pe.Parking__c, pe);
            }
        }
        Assert.areEqual(2, byPark.size(), 'both default car parks are on the sheet without being picked');
        Assert.areEqual(0, byPark.get(included.Id).Amount__c);
        Assert.isTrue(byPark.get(included.Id).Line_Name__c.startsWith('Included with the unit'), byPark.get(included.Id).Line_Name__c);
        Assert.areEqual(1000000, byPark.get(chargedDefault.Id).Amount__c);
        Assert.areEqual(180000, byPark.get(chargedDefault.Id).Tax_Amount__c);

        CostSheetGenerationController.fetchDataWrapper data = CostSheetGenerationController.getOnLoadData(opp().Id);
        Assert.areEqual(2, data.defaultParkingList.size());
        Assert.areEqual(1, data.parkingList.size(), 'only the free car park can be sold on top');
        Assert.areEqual(extra.Id, data.parkingList[0].Id);
    }

    @IsTest
    static void additionalCarParksAreTiedAtFinaliseAndFollowTheUnit() {
        Opportunity o = opp();
        Unit__c u = unit('PRC-101');
        Parking__c extra = parking();
        Project__c proj = [SELECT Id FROM Project__c WHERE Name = 'Pricing Project'];
        Parking__c dflt = new Parking__c(Project__c = proj.Id, Block__c = blockId(), Total_Parking__c = 1, Available_Parking__c = 1, Parking_Type__c = 'Car', Material_Code__c = 'MAT-CP-INC',
            Unit__c = u.Id, Allocation__c = CarParkAllocation.DEFAULT_ALLOCATION, Status__c = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'));
        insert dflt;

        Id sheetId = CostSheetGenerationController.saveCostSheet(o.Id, u.Id, standardScheme().Id, new List<Id>{ extra.Id }, null, 0, 0, null, null);
        FinaliseCostSheetController.markUnitOnHold(sheetId);

        Parking__c tied = [SELECT Unit__c, Allocation__c, Status__c FROM Parking__c WHERE Id = :extra.Id];
        Assert.areEqual(u.Id, tied.Unit__c);
        Assert.areEqual(CarParkAllocation.ADDITIONAL, tied.Allocation__c);
        Assert.areEqual(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'On Hold'), tied.Status__c);
        Assert.areEqual(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'On Hold'), [SELECT Status__c FROM Parking__c WHERE Id = :dflt.Id].Status__c, 'the default car park is held with the unit');

        // Someone else cannot sell the held car park.
        Assert.isFalse(CarParkAllocation.canAdd([SELECT Unit__c, Allocation__c, Status__c FROM Parking__c WHERE Id = :extra.Id], null));

        // The unit is booked, then released: the additional car park is set free, the default one stays.
        update new Unit__c(Id = u.Id, Status__c = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Booked'));
        Assert.areEqual(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Booked'), [SELECT Status__c FROM Parking__c WHERE Id = :extra.Id].Status__c);
        update new Unit__c(Id = u.Id, Status__c = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'));
        Parking__c freed = [SELECT Unit__c, Allocation__c, Status__c FROM Parking__c WHERE Id = :extra.Id];
        Assert.isNull(freed.Unit__c);
        Assert.isNull(freed.Allocation__c);
        Assert.areEqual(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'), freed.Status__c);
        Parking__c stays = [SELECT Unit__c, Status__c FROM Parking__c WHERE Id = :dflt.Id];
        Assert.areEqual(u.Id, stays.Unit__c);
        Assert.areEqual(Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available'), stays.Status__c);
    }

    @IsTest
    static void aCarParkOfAnotherUnitCannotBeSold() {
        Opportunity o = opp();
        Parking__c extra = parking();
        update new Parking__c(Id = extra.Id, Unit__c = unit('PRC-102').Id, Allocation__c = CarParkAllocation.ADDITIONAL);
        try {
            CostSheetGenerationController.saveCostSheet(o.Id, unit('PRC-101').Id, standardScheme().Id, new List<Id>{ extra.Id }, null, 0, 0, null, null);
            Assert.fail('a car park tied to another unit is refused');
        } catch (AuraHandledException e) {
            Assert.isTrue(e.getMessage().contains('no longer available to sell'), e.getMessage());
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Booking tax rates (BookingTaxRateService): each booking item's rates and when each applies, kept
    // from the Tax Master; tax changes go to SAP in the Sales Order UPDATE, and the unpaid installments
    // demanded from a change take its rate.
    // Booked tax: unit 46M - 1M discount and car park 2.5M, all at 18% = 8,550,000;
    // Booking (10%) 855,000 and Structure (90%) 7,695,000. At 20% the tax is 9,500,000.
    // ---------------------------------------------------------------------------------------------

    private static Id milestone(String sapNo) {
        return [SELECT Id FROM Payment_Schedule_Master__c WHERE SAP_Milestone_No__c = :sapNo].Id;
    }

    /** Finalises the unit with its car park on the standard plan: Booking demanded today, Structure on the given date. */
    private static Id finalisedBooking(Date structureDemandDate) {
        update new List<Payment_Schedule_Master__c>{
            new Payment_Schedule_Master__c(Id = milestone('M1'), Completion_Date__c = TODAY),
            new Payment_Schedule_Master__c(Id = milestone('M2'), Completion_Date__c = structureDemandDate)
        };
        Opportunity o = opp();
        Id sheetId = CostSheetGenerationController.saveCostSheet(o.Id, unit('PRC-101').Id, standardScheme().Id,
            new List<Id>{ parking().Id }, null, 0, 0, null, null);
        CostSheetGenerationController.submitCostSheetForApproval(null, sheetId);
        FinaliseCostSheetController.createPaymentSchedule(o.Id, sheetId);
        return o.Id;
    }

    private static Tax_Master__c newRate(Decimal rate, Date validFrom) {
        Tax_Master__c row = new Tax_Master__c(Name = 'AE 8/1 ' + rate + '%', Tax_Code__c = 'AE', Active__c = true, Tax__c = rate,
            Customer_Tax_Classification__c = '8', Material_Tax_Classification__c = '1', From_Date__c = validFrom,
            To_Date__c = Date.newInstance(4000, 12, 31), SAP_Condition_Key__c = '8|1|' + validFrom);
        insert row;
        return row;
    }

    private static Map<String, Payment_Schedule__c> installments(Id oppId) {
        Map<String, Payment_Schedule__c> byName = new Map<String, Payment_Schedule__c>();
        for (Payment_Schedule__c ps : [SELECT Id, Name, Tax_Amount__c, Pay_Date__c FROM Payment_Schedule__c WHERE Opportunity__c = :oppId]) {
            byName.put(ps.Name, ps);
        }
        return byName;
    }

    /** The booking's rates, keyed "material code|Valid From". */
    private static Map<String, Booking_Tax_Rate__c> rates(Id oppId) {
        Map<String, Booking_Tax_Rate__c> byKey = new Map<String, Booking_Tax_Rate__c>();
        for (Booking_Tax_Rate__c r : [SELECT Id, Unit__c, Parking__c, Material_Code__c, Rate_Type__c, Tax_Rate__c, Tax_Code__c,
                                             Valid_From__c, Valid_To__c, Sent_To_SAP__c, Tax_Master__c
                                      FROM Booking_Tax_Rate__c WHERE Opportunity__c = :oppId]) {
            byKey.put(r.Material_Code__c + '|' + r.Valid_From__c, r);
        }
        return byKey;
    }

    @IsTest
    static void aBookingKeepsTheRatesOfItsItemsAndANewSapRateRetaxesLaterUnpaidInstallments() {
        Id oppId = finalisedBooking(TODAY.addDays(60));
        Date bookedFrom = TODAY.addYears(-1);
        Map<String, Booking_Tax_Rate__c> r = rates(oppId);
        Assert.areEqual(2, r.size(), 'one booked rate per item: the unit and the car park (not per cost sheet line)');
        Booking_Tax_Rate__c unitBooked = r.get('MAT-PRC-101|' + bookedFrom);
        Assert.areEqual(BookingTaxRateService.BOOKED, unitBooked.Rate_Type__c);
        Assert.areEqual(18, unitBooked.Tax_Rate__c);
        Assert.areEqual('AE', unitBooked.Tax_Code__c);
        Assert.areEqual(unit('PRC-101').Id, unitBooked.Unit__c);
        Assert.isNull(unitBooked.Valid_To__c, 'open-ended');
        Assert.areEqual(parking().Id, r.get('MAT-CP-1|' + bookedFrom).Parking__c);

        Opportunity before = [SELECT Amount, Total_Amount_Including_Tax__c FROM Opportunity WHERE Id = :oppId];
        Assert.areEqual(873000, installments(oppId).get('Booking').Tax_Amount__c);
        Assert.areEqual(7857000, installments(oppId).get('Structure').Tax_Amount__c);

        Test.startTest();
        Tax_Master__c row = newRate(20, TODAY.addDays(30));
        Test.stopTest();

        r = rates(oppId);
        Assert.areEqual(4, r.size(), 'each item: the booked rate, then the change');
        for (String code : new List<String>{ 'MAT-PRC-101', 'MAT-CP-1' }) {
            Assert.areEqual(TODAY.addDays(29), r.get(code + '|' + bookedFrom).Valid_To__c, 'the booked rate ends the day before');
            Booking_Tax_Rate__c change = r.get(code + '|' + TODAY.addDays(30));
            Assert.areEqual(BookingTaxRateService.TAX_CHANGE, change.Rate_Type__c);
            Assert.areEqual(20, change.Tax_Rate__c);
            Assert.areEqual(row.Id, change.Tax_Master__c);
            Assert.isNull(change.Valid_To__c);
            Assert.isFalse(change.Sent_To_SAP__c, 'waiting for the Sales Order UPDATE');
        }

        Map<String, Payment_Schedule__c> ps = installments(oppId);
        Assert.areEqual(873000, ps.get('Booking').Tax_Amount__c, 'demanded before the change date: the booked rate');
        Assert.areEqual(8730000, ps.get('Structure').Tax_Amount__c, 'demanded after it: 9,700,000 x 90%');
        Opportunity after = [SELECT Amount, Total_Amount_Including_Tax__c FROM Opportunity WHERE Id = :oppId];
        Assert.areEqual(before.Total_Amount_Including_Tax__c + 873000, after.Total_Amount_Including_Tax__c);
        Assert.areEqual(before.Amount + 873000, after.Amount);

        // SAP corrects the rate of the same condition: the same periods change and are sent again.
        Booking_Tax_Rate__c sent = r.get('MAT-CP-1|' + TODAY.addDays(30));
        update new Booking_Tax_Rate__c(Id = sent.Id, Sent_To_SAP__c = true, Sent_To_SAP_On__c = System.now());
        update new Tax_Master__c(Id = row.Id, Tax__c = 21);
        r = rates(oppId);
        Assert.areEqual(4, r.size());
        Assert.areEqual(sent.Id, r.get('MAT-CP-1|' + TODAY.addDays(30)).Id);
        Assert.areEqual(21, r.get('MAT-CP-1|' + TODAY.addDays(30)).Tax_Rate__c);
        Assert.isFalse(r.get('MAT-CP-1|' + TODAY.addDays(30)).Sent_To_SAP__c, 'to be sent to SAP again');
        Assert.areEqual(9166500, installments(oppId).get('Structure').Tax_Amount__c, '10,185,000 x 90%');

        // SAP withdraws the condition: the changes go, and the installment and booking go back to the booked rate.
        update new Tax_Master__c(Id = row.Id, Active__c = false);
        r = rates(oppId);
        Assert.areEqual(2, r.size());
        Assert.isNull(r.get('MAT-PRC-101|' + bookedFrom).Valid_To__c, 'open-ended again');
        Assert.areEqual(7857000, installments(oppId).get('Structure').Tax_Amount__c);
        Opportunity reverted = [SELECT Amount, Total_Amount_Including_Tax__c FROM Opportunity WHERE Id = :oppId];
        Assert.areEqual(before.Total_Amount_Including_Tax__c, reverted.Total_Amount_Including_Tax__c);
        Assert.areEqual(before.Amount, reverted.Amount);
    }

    @IsTest
    static void ratesAnnouncedBeforeFinaliseAreKeptAndAnUnchangedRateCarriesThePeriodOn() {
        Tax_Master__c same = newRate(18, TODAY.addDays(10));
        update new Tax_Master__c(Id = same.Id, To_Date__c = TODAY.addDays(100));
        newRate(20, TODAY.addDays(30));
        Assert.areEqual(0, [SELECT COUNT() FROM Booking_Tax_Rate__c], 'no booking is finalised yet');

        Test.startTest();
        Id oppId = finalisedBooking(TODAY.addDays(60));
        Test.stopTest();

        Map<String, Booking_Tax_Rate__c> r = rates(oppId);
        Assert.areEqual(4, r.size(), 'day 10 keeps 18%, so only the 20% from day 30 is a change');
        Assert.areEqual(TODAY.addDays(29), r.get('MAT-PRC-101|' + TODAY.addYears(-1)).Valid_To__c);
        Assert.areEqual(20, r.get('MAT-PRC-101|' + TODAY.addDays(30)).Tax_Rate__c);
        Assert.areEqual(8730000, installments(oppId).get('Structure').Tax_Amount__c);

        // Bookings finalised before rates were kept get theirs by a refresh (nothing changes for this one).
        BookingTaxRateService.refreshBookings(new Set<Id>{ oppId });
        Assert.areEqual(4, [SELECT COUNT() FROM Booking_Tax_Rate__c WHERE Opportunity__c = :oppId]);
    }

    @IsTest
    static void paidAndUndatedInstallmentsKeepTheirTaxUntilTheirDemandDateIsKnown() {
        Id oppId = finalisedBooking(null);
        Map<String, Payment_Schedule__c> ps = installments(oppId);
        update new Payment_Schedule__c(Id = ps.get('Booking').Id, Total_Received_Amount__c = 100);

        Test.startTest();
        newRate(20, TODAY.addDays(-1));
        Assert.areEqual(873000, installments(oppId).get('Booking').Tax_Amount__c, 'partly paid: keeps its tax');
        Assert.areEqual(7857000, installments(oppId).get('Structure').Tax_Amount__c, 'no demand date yet');

        // SAP completes the Structure milestone: it is demanded after the change, so it takes the new rate.
        update new Payment_Schedule_Master__c(Id = milestone('M2'), Completion_Date__c = TODAY.addDays(60));
        Test.stopTest();
        Assert.areEqual(8730000, installments(oppId).get('Structure').Tax_Amount__c);
    }
}