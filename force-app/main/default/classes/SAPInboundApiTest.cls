/**
 * The inbound SAP API (/services/apexrest/api/SAP): the router and the pricing handler behind it,
 * and the error log they write. Receipts are pulled by SAPReceiptSync (see SAPReceiptSyncTest).
 */
@IsTest
private class SAPInboundApiTest {

    // ---------------------------------------------------------------------------------------------
    // Helpers
    // ---------------------------------------------------------------------------------------------

    /** Calls the endpoint as SAP would and returns the status code and parsed JSON body. */
    private class Call {
        Integer statusCode;
        Map<String, Object> body;

        List<Object> results() {
            return (List<Object>) body.get('results');
        }

        Map<String, Object> result(Integer index) {
            return (Map<String, Object>) results()[index];
        }
    }

    private static Call send(String method, String type, String jsonBody) {
        RestRequest request = new RestRequest();
        request.requestURI = '/services/apexrest/api/SAP';
        request.httpMethod = method;
        if (type != null) {
            request.addParameter('type', type);
        }
        request.requestBody = jsonBody == null ? null : Blob.valueOf(jsonBody);
        RestContext.request = request;
        RestContext.response = new RestResponse();

        if (method == 'POST') {
            SAPRestService.doPost();
        } else if (method == 'PUT') {
            SAPRestService.doPut();
        } else {
            SAPRestService.doGet();
        }

        Call call = new Call();
        call.statusCode = RestContext.response.statusCode;
        call.body = RestContext.response.responseBody == null
            ? new Map<String, Object>()
            : (Map<String, Object>) JSON.deserializeUntyped(RestContext.response.responseBody.toString());
        return call;
    }

    private static String pricings(List<Map<String, Object>> items) {
        return JSON.serialize(new Map<String, Object>{ 'requestId' => 'REQ-2', 'pricings' => items });
    }

    private static Map<String, Object> pricing(String code, String materialGroup, Decimal amount) {
        return new Map<String, Object>{
            'materialCode' => code, 'materialGroup' => materialGroup, 'conditionType' => 'ZJPS',
            'salesOrganization' => '5055', 'distributionChannel' => '80',
            'validFrom' => '2026-01-01', 'validTo' => '2026-12-31', 'amount' => amount, 'currency' => 'LKR'
        };
    }

    /**
     * A car park as the org keeps them: a pool of spaces in one block, with a type and counts.
     * Block, type and both counts are required, and SAP's material master carries none of them.
     */
    private static Parking__c carPark(String code) {
        Project__c project = new Project__c(Name = 'SAP Test Project', Email__c = 'sap.project@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
        insert project;
        Block__c block = new Block__c(Name = 'SAP Test Block', Project__c = project.Id);
        insert block;
        Parking__c record = new Parking__c(Material_Code__c = code, Block__c = block.Id, Parking_Type__c = 'Car',
            Total_Parking__c = 10, Available_Parking__c = 10);
        insert record;
        return record;
    }

    private static Unit__c unit(String code) {
        Unit__c record = new Unit__c(Material_Code__c = code);
        insert record;
        return record;
    }

    // ---------------------------------------------------------------------------------------------
    // Router
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void getIsRefusedWithMethodNotAllowed() {
        Call call = send('GET', 'inventory', null);

        Assert.areEqual(405, call.statusCode, 'GET used to answer an empty 200.');
        Assert.areEqual(false, call.body.get('success'));
    }

    @IsTest
    static void aRequestWithoutTypeOrBodyIsABadRequest() {
        Assert.areEqual(400, send('POST', null, '{}').statusCode, 'type is required.');
        Assert.areEqual(400, send('POST', 'pricing', null).statusCode, 'A body is required.');

        // Material masters are pulled by SAPInventorySync, not sent in.
        Call inventory = send('POST', 'inventory', '{"requestId":"X"}');
        Assert.areEqual(400, inventory.statusCode);
        Assert.isTrue(((String) inventory.body.get('message')).contains('Unsupported type'));

        // Payment lines are pulled by SAPReceiptSync, not sent in.
        Call receipts = send('PUT', 'receipts', '{"requestId":"X"}');
        Assert.areEqual(400, receipts.statusCode);
        Assert.isTrue(((String) receipts.body.get('message')).contains('Unsupported type'));

        Call unknown = send('PUT', 'orders', '{"requestId":"X"}');
        Assert.areEqual(400, unknown.statusCode);
        Assert.isTrue(((String) unknown.body.get('message')).contains('Unsupported type'));
    }

    // ---------------------------------------------------------------------------------------------
    // Pricing
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void pricingIsCreatedThenUpdated() {
        unit('U-SAP-3');
        carPark('P-SAP-3');

        Call created = send('POST', 'pricing', pricings(new List<Map<String, Object>>{
            pricing('U-SAP-3', 'Unit', 5000), pricing('p-sap-3', 'Car Park', 800)
        }));
        Assert.areEqual(200, created.statusCode, JSON.serialize(created.body));
        Pricing_Master__c unitPrice = [SELECT Amount__c, Material_Group__c, Valid_From__c
            FROM Pricing_Master__c WHERE Unit__r.Material_Code__c = 'U-SAP-3'];
        Assert.areEqual(5000, unitPrice.Amount__c);
        Assert.areEqual('Unit', unitPrice.Material_Group__c);
        Assert.areEqual(Date.newInstance(2026, 1, 1), unitPrice.Valid_From__c);
        Assert.areEqual('Parking', [SELECT Material_Group__c FROM Pricing_Master__c
            WHERE Parking__r.Material_Code__c = 'P-SAP-3'].Material_Group__c);

        // POST or PUT: an existing condition and validFrom is updated, a new one created.
        Call resent = send('POST', 'pricing', pricings(new List<Map<String, Object>>{ pricing('U-SAP-3', 'Unit', 5100) }));
        Assert.areEqual(200, resent.statusCode, JSON.serialize(resent.body));
        Assert.areEqual('Pricing updated successfully.', resent.result(0).get('message'));
        Assert.areEqual(5100, [SELECT Amount__c FROM Pricing_Master__c WHERE Id = :unitPrice.Id].Amount__c);

        Map<String, Object> nextYear = pricing('U-SAP-3', 'Unit', 5300);
        nextYear.put('validFrom', '01.01.2027');
        nextYear.put('validTo', '31.12.2027');
        Call updated = send('PUT', 'pricing', pricings(new List<Map<String, Object>>{ pricing('U-SAP-3', 'Unit', 5200), nextYear }));
        Assert.areEqual(200, updated.statusCode, JSON.serialize(updated.body));
        Assert.areEqual('Pricing updated successfully.', updated.result(0).get('message'));
        Assert.areEqual('Pricing created successfully.', updated.result(1).get('message'));
        Assert.areEqual(5200, [SELECT Amount__c FROM Pricing_Master__c WHERE Id = :unitPrice.Id].Amount__c);
        Assert.areEqual(3, [SELECT COUNT() FROM Pricing_Master__c]);
    }

    @IsTest
    static void badPricingFailsOneByOne() {
        unit('U-SAP-4');
        Map<String, Object> backwards = pricing('U-SAP-4', 'Unit', 100);
        backwards.put('validTo', '2025-01-01');
        Map<String, Object> noAmount = pricing('U-SAP-4', 'Unit', null);
        Map<String, Object> badDate = pricing('U-SAP-4', 'Unit', 100);
        badDate.put('validFrom', '01/01/2026');
        Map<String, Object> noUnit = pricing('U-NOT-THERE', 'Unit', 100);

        Call call = send('POST', 'pricing', pricings(new List<Map<String, Object>>{ backwards, noAmount, badDate, noUnit }));

        Assert.areEqual(207, call.statusCode);
        Assert.areEqual('validTo must not be earlier than validFrom.', call.result(0).get('message'));
        Assert.areEqual('amount is required.', call.result(1).get('message'));
        Assert.isTrue(((String) call.result(2).get('message')).contains('yyyy-MM-dd'));
        Assert.areEqual('No matching Unit record found.', call.result(3).get('message'));
        Assert.areEqual(0, [SELECT COUNT() FROM Pricing_Master__c]);
    }

    @IsTest
    static void pricingTakesTheAgreedDateFormat() {
        unit('U-SAP-5');
        Map<String, Object> dayFirst = pricing('U-SAP-5', 'Unit', 700);
        dayFirst.put('validFrom', '01.01.2026');
        dayFirst.put('validTo', '31.12.2026');

        Call created = send('POST', 'pricing', pricings(new List<Map<String, Object>>{ dayFirst }));
        Assert.areEqual(200, created.statusCode, JSON.serialize(created.body));
        Pricing_Master__c price = [SELECT Valid_From__c, Valid_To__c FROM Pricing_Master__c];
        Assert.areEqual(Date.newInstance(2026, 1, 1), price.Valid_From__c);
        Assert.areEqual(Date.newInstance(2026, 12, 31), price.Valid_To__c);

        // The same price in the other format is the same record.
        Call updated = send('PUT', 'pricing', pricings(new List<Map<String, Object>>{ pricing('U-SAP-5', 'Unit', 750) }));
        Assert.areEqual(200, updated.statusCode, JSON.serialize(updated.body));
        Assert.areEqual(750, [SELECT Amount__c FROM Pricing_Master__c WHERE Id = :price.Id].Amount__c);
    }

    @IsTest
    static void pricingWithoutDatesRunsFromTheEarliestToTheLatestDate() {
        unit('U-SAP-6');
        Map<String, Object> noDates = pricing('U-SAP-6', 'Unit', 900);
        noDates.remove('validFrom');
        noDates.put('validTo', null);

        Call created = send('POST', 'pricing', pricings(new List<Map<String, Object>>{ noDates }));
        Assert.areEqual(200, created.statusCode, JSON.serialize(created.body));
        Pricing_Master__c price = [SELECT Valid_From__c, Valid_To__c, CurrencyIsoCode FROM Pricing_Master__c];
        Assert.areEqual(Date.newInstance(1700, 1, 1), price.Valid_From__c);
        Assert.areEqual(Date.newInstance(4000, 12, 31), price.Valid_To__c);
        Assert.areEqual('LKR', price.CurrencyIsoCode);

        // Sent again without dates, it is the same price; SAP's 31.12.9999 is kept as 31.12.4000.
        Map<String, Object> again = pricing('U-SAP-6', 'Unit', 950);
        again.remove('validFrom');
        again.put('validTo', '31.12.9999');
        again.put('currency', 'usd');
        Call updated = send('PUT', 'pricing', pricings(new List<Map<String, Object>>{ again }));
        Assert.areEqual('Pricing updated successfully.', updated.result(0).get('message'), JSON.serialize(updated.body));
        price = [SELECT Amount__c, Valid_To__c, CurrencyIsoCode FROM Pricing_Master__c WHERE Id = :price.Id];
        Assert.areEqual(950, price.Amount__c);
        Assert.areEqual(Date.newInstance(4000, 12, 31), price.Valid_To__c);
        Assert.areEqual('USD', price.CurrencyIsoCode);
    }

    @IsTest
    static void pricingNeedsAnActiveCurrency() {
        unit('U-SAP-7');
        Map<String, Object> noCurrency = pricing('U-SAP-7', 'Unit', 100);
        noCurrency.remove('currency');
        Map<String, Object> unknownCurrency = pricing('U-SAP-7', 'Unit', 100);
        unknownCurrency.put('currency', 'XYZ');

        Call call = send('POST', 'pricing', pricings(new List<Map<String, Object>>{ noCurrency, unknownCurrency }));

        Assert.areEqual(207, call.statusCode);
        Assert.areEqual('currency is required.', call.result(0).get('message'));
        Assert.areEqual('currency XYZ is not an active currency in Salesforce.', call.result(1).get('message'));
        Assert.areEqual(0, [SELECT COUNT() FROM Pricing_Master__c]);
    }

    // ---------------------------------------------------------------------------------------------
    // Project milestones
    // ---------------------------------------------------------------------------------------------

    private static String milestones(List<Object> items) {
        return JSON.serialize(new Map<String, Object>{ 'requestId' => 'SAP-20261210-00001', 'projectMilestones' => items });
    }

    private static Map<String, Object> milestone(String milestoneNo, String name, Object percentage, Integer sequence, String completionDate) {
        return new Map<String, Object>{
            'companyId' => '5015', 'projectId' => '5015', 'projectMilestoneId' => milestoneNo,
            'projectMilestoneName' => name, 'installmentPercentage' => percentage,
            'displaySequence' => sequence, 'completionDate' => completionDate
        };
    }

    /** Viman (sales organization 5015) and its company, as SAP refers to them. */
    private static Project__c viman() {
        Company__c company = new Company__c(Name = 'John Keells Properties Ja', Company_Code__c = '5015');
        insert company;
        Project__c project = new Project__c(Name = 'Viman Ja-Ela', Project_Code__c = '5015', Company__c = company.Id,
            Email__c = 'viman@example.com', Location__Latitude__s = 7.07, Location__Longitude__s = 79.89);
        insert project;
        return project;
    }

    @IsTest
    static void milestonesAreCreatedThenUpdatedWhicheverVerbSapUses() {
        Project__c project = viman();
        Call created = send('POST', 'milestone', milestones(new List<Object>{
            milestone('9', 'Booking Deposit', 10, 1, '15.10.2026'), milestone('10', 'Structure Completion', 20, 2, null)
        }));

        Assert.areEqual(200, created.statusCode, JSON.serialize(created.body));
        Assert.areEqual(true, created.result(0).get('created'));
        Payment_Schedule_Master__c deposit = [SELECT Name, Project__c, Company__c, Sales_Organization__c,
            Distribution_Channel__c, Installment_Percentage__c, Installment_Sequence__c, Completion_Date__c
            FROM Payment_Schedule_Master__c WHERE SAP_Milestone_No__c = '9'];
        Assert.areEqual('Booking Deposit', deposit.Name);
        Assert.areEqual(project.Id, deposit.Project__c);
        Assert.areEqual(project.Company__c, deposit.Company__c);
        Assert.areEqual('5015', deposit.Sales_Organization__c);
        Assert.isNull(deposit.Distribution_Channel__c, 'SAP sends no channel: the milestone applies to every channel');
        Assert.areEqual(10, deposit.Installment_Percentage__c);
        Assert.areEqual(1, deposit.Installment_Sequence__c.intValue());
        Assert.areEqual(Date.newInstance(2026, 10, 15), deposit.Completion_Date__c);
        Assert.isNull([SELECT Completion_Date__c FROM Payment_Schedule_Master__c WHERE SAP_Milestone_No__c = '10'].Completion_Date__c,
            'completionDate is null until the milestone is complete.');

        // An update sends every field again; a repeated POST is an update too.
        Map<String, Object> moved = milestone('9', 'Booking Deposit Paid', '12.5', 1, '20.11.2026');
        moved.put('PROJECTID', moved.remove('projectId'));
        Call updated = send('PUT', 'milestone', milestones(new List<Object>{ moved }));
        Assert.areEqual(200, updated.statusCode, JSON.serialize(updated.body));
        Assert.areEqual(false, updated.result(0).get('created'));
        Assert.areEqual('Milestone updated.', updated.result(0).get('message'));

        Call repeated = send('POST', 'milestone', milestones(new List<Object>{ moved }));
        Assert.areEqual(200, repeated.statusCode, 'SAP sending the same milestone twice does no harm.');

        deposit = [SELECT Name, Completion_Date__c, Installment_Percentage__c, Distribution_Channel__c
            FROM Payment_Schedule_Master__c WHERE Id = :deposit.Id];
        Assert.areEqual('Booking Deposit Paid', deposit.Name);
        Assert.areEqual(Date.newInstance(2026, 11, 20), deposit.Completion_Date__c);
        Assert.areEqual(12.5, deposit.Installment_Percentage__c);
        Assert.isNull(deposit.Distribution_Channel__c);
        Assert.areEqual(2, [SELECT COUNT() FROM Payment_Schedule_Master__c]);
    }

    @IsTest
    static void aNewCompletionDateFromSapMovesTheBookingsDueDates() {
        viman();
        send('POST', 'milestone', milestones(new List<Object>{ milestone('9', 'Booking Deposit', 10, 1, '15.10.2026') }));
        Payment_Schedule_Master__c master = [SELECT Id FROM Payment_Schedule_Master__c WHERE SAP_Milestone_No__c = '9'];
        update new Payment_Schedule_Master__c(Id = master.Id, Due_Date_Window_Period__c = 7);

        Account buyer = new Account(Name = 'Milestone Buyer');
        insert buyer;
        Opportunity booking = new Opportunity(Name = 'Milestone Booking', AccountId = buyer.Id,
            StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3));
        insert booking;
        Payment_Scheme__c scheme = new Payment_Scheme__c(Name = 'Standard');
        insert scheme;
        Payment_Scheme_Installment__c step = new Payment_Scheme_Installment__c(Payment_Scheme__c = scheme.Id,
            Payment_Schedule_Master__c = master.Id, Installment__c = 10);
        insert step;
        Payment_Schedule__c installment = new Payment_Schedule__c(Name = 'Booking Deposit', Opportunity__c = booking.Id,
            Payment_Scheme_Installment__c = step.Id, Installment_Sequence__c = 1);
        insert installment;

        Call moved = send('PUT', 'milestone', milestones(new List<Object>{
            milestone('9', 'Booking Deposit', 10, 1, '01.12.2026')
        }));

        Assert.areEqual(200, moved.statusCode, JSON.serialize(moved.body));
        installment = [SELECT Milestone_Completion_Date__c, Due_Date__c FROM Payment_Schedule__c WHERE Id = :installment.Id];
        Assert.areEqual(Date.newInstance(2026, 12, 1), installment.Milestone_Completion_Date__c);
        Assert.areEqual(Date.newInstance(2026, 12, 8), installment.Due_Date__c, 'Completion date plus the 7-day window.');
    }

    @IsTest
    static void badMilestonesFailOneByOne() {
        viman();
        Map<String, Object> noNumber = milestone(null, 'A', 10, 1, '15.10.2026');
        Map<String, Object> noProject = milestone('21', 'B', 10, 1, '15.10.2026');
        noProject.remove('projectId');
        Map<String, Object> unknownProject = milestone('22', 'C', 10, 1, '15.10.2026');
        unknownProject.put('projectId', '9999');
        Map<String, Object> unknownCompany = milestone('23', 'D', 10, 1, '15.10.2026');
        unknownCompany.put('companyId', '9999');
        Map<String, Object> noSuchDay = milestone('24', 'E', 10, 1, '31.02.2026');
        Map<String, Object> tooMuch = milestone('25', 'F', 150, 1, '15.10.2026');
        Map<String, Object> notANumber = milestone('26', 'G', 10, 1, '15.10.2026');
        notANumber.put('displaySequence', 'first');
        Map<String, Object> noCompany = milestone('27', 'H', 10, 1, '15.10.2026');
        noCompany.remove('companyId');
        Map<String, Object> blankName = milestone('28', ' ', 10, 1, '15.10.2026');
        Map<String, Object> noDate = milestone('30', 'I', 10, 1, null);
        noDate.remove('completionDate');
        Map<String, Object> noPercentage = milestone('31', 'J', null, 1, '15.10.2026');
        Map<String, Object> noSequence = milestone('32', 'K', 10, null, '15.10.2026');

        Call call = send('POST', 'milestone', milestones(new List<Object>{
            noNumber, noProject, unknownProject, unknownCompany, noSuchDay, tooMuch, notANumber, noCompany, blankName,
            'not a milestone', milestone('29', 'Kept', 10, 1, '15.10.2026'), milestone('29', 'Again', 10, 1, '15.10.2026'),
            noDate, noPercentage, noSequence
        }));

        Assert.areEqual(207, call.statusCode);
        Assert.areEqual(1, call.body.get('successCount'));
        Assert.areEqual('projectMilestoneId is required.', call.result(0).get('message'));
        Assert.areEqual('projectId is required.', call.result(1).get('message'));
        Assert.isTrue(((String) call.result(2).get('message')).startsWith('No Project found'));
        Assert.isTrue(((String) call.result(3).get('message')).startsWith('No Company found'));
        Assert.isTrue(((String) call.result(4).get('message')).contains('dd.MM.yyyy'));
        Assert.areEqual('installmentPercentage must be between 0 and 100.', call.result(5).get('message'));
        Assert.areEqual('displaySequence must be a number.', call.result(6).get('message'));
        Assert.areEqual('companyId is required.', call.result(7).get('message'));
        Assert.areEqual('projectMilestoneName is required.', call.result(8).get('message'));
        Assert.areEqual('Milestone must be a JSON object.', call.result(9).get('message'));
        Assert.areEqual(true, call.result(10).get('success'));
        Assert.areEqual('projectMilestoneId appears more than once in this request.', call.result(11).get('message'));
        Assert.areEqual('completionDate is required (null until the milestone is complete).', call.result(12).get('message'));
        Assert.areEqual('installmentPercentage is required.', call.result(13).get('message'));
        Assert.areEqual('displaySequence is required.', call.result(14).get('message'));
        Assert.areEqual('Kept', [SELECT Name FROM Payment_Schedule_Master__c].Name);
        Assert.areEqual(1, [SELECT COUNT() FROM Integration_Log__c WHERE Class_Name__c = 'SAP_ProjectMilestone']);
    }

    @IsTest
    static void aMalformedMilestoneRequestIsABadRequest() {
        Assert.areEqual(400, send('POST', 'milestone', '{"requestId":').statusCode);
        Assert.areEqual(400, send('POST', 'milestone', '[]').statusCode);
        Assert.areEqual(400, send('POST', 'milestone', '{"projectMilestones":[{}]}').statusCode, 'requestId is required.');

        Call empty = send('PUT', 'milestone', '{"requestId":"R1","projectMilestones":[]}');
        Assert.areEqual(400, empty.statusCode);
        Assert.areEqual('R1', empty.body.get('requestId'));
        Assert.areEqual('projectMilestones is required and must not be empty.', empty.body.get('message'));
        Assert.areEqual(400, SAP_ProjectMilestone.process(null).statusCode);
    }

    // ---------------------------------------------------------------------------------------------
    // Error log
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void anOversizedPayloadIsStillLogged() {
        String huge = 'x'.repeat(140000);
        IntegrationLogUtility.captureError('SAPInboundApiTest', 'test',
            new IllegalArgumentException('m'.repeat(140000)), huge, 'SAP - SFDC');

        Integration_Log__c log = [SELECT API_JSON_body__c, Error_Message__c FROM Integration_Log__c
            WHERE Class_Name__c = 'SAPInboundApiTest'];
        Assert.isTrue(log.API_JSON_body__c.length() <= 131072, 'The payload is cut to fit, not lost.');
        Assert.areEqual(131071, log.Error_Message__c.length());
        Assert.isNull(IntegrationLogUtility.fit(null, Integration_Log__c.Class_Name__c));
    }

    @IsTest
    static void calloutLogsRecordTheOutcomeAndTheSapErrorCategory() {
        Integration_Log__c started = IntegrationLogUtility.startLog('SAP', 'SAPInboundApiTest', 'call', 'SFDC - SAP');
        IntegrationLogUtility.logSuccess(started, 200, '{"in":1}', '{"out":1}');
        Assert.areEqual('Success', [SELECT Status__c FROM Integration_Log__c WHERE Id = :started.Id].Status__c);

        Integration_Log__c failed = IntegrationLogUtility.startLog('SAP', 'SAPInboundApiTest', 'call', 'SFDC - SAP');
        IntegrationLogUtility.logFailure(failed, 500, new IllegalArgumentException('down'), '{}', 'x'.repeat(131100));
        Assert.areEqual('Failed', [SELECT Status__c FROM Integration_Log__c WHERE Id = :failed.Id].Status__c);

        Integration_Log__c built = IntegrationLogUtility.buildLog('SAP', 'SAPInboundApiTest', 'call', 'SFDC - SAP', null);
        IntegrationLogUtility.populateSuccess(built, 201, '{}', '{"ok":true}');
        Assert.areEqual('Success', built.Status__c);

        // SAP's OData error shape: the message is read out of error.message.value.
        IntegrationLogUtility.populateFailure(built, 404, 'raw error',
            '{"error":{"message":{"value":"Material not found"}}}');
        Assert.areEqual('Failed', built.Status__c);
        Assert.areEqual('Material not found', built.Error_Message__c);
        Assert.areEqual('Master Data Error', built.Error_Category__c);
    }
}