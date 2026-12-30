/**
 * The pull of SAP line items one customer at a time (SAPReceiptCustomerSync), used for the initial
 * transfer: one call per customer and company code, each customer's own synced-until date, retries
 * for the customers SAP did not answer, Integration_Log__c for failures only, and the daily pull
 * taking over when the transfer is done.
 */
@IsTest
private class SAPReceiptCustomerSyncTest {

    private static final String CUSTOMER = '3001252';
    private static final String SALES_ORDER = 'SO-2001';
    private static final String MATERIAL = 'C301TZ2';

    /** Answers every call with the same status and body, and remembers the calls to SAP. */
    private class SapMock implements HttpCalloutMock {
        Integer statusCode;
        String body;
        List<String> endpoints = new List<String>();
        List<String> bodies = new List<String>();

        SapMock(Integer statusCode, String body) {
            this.statusCode = statusCode;
            this.body = body;
        }

        public HttpResponse respond(HttpRequest request) {
            // Only calls to SAP: inserting a project also starts the org's own SharePoint callout.
            if (request.getEndpoint().startsWith('callout:SAP/')) {
                endpoints.add(request.getEndpoint());
                bodies.add(request.getBody());
            }
            HttpResponse response = new HttpResponse();
            response.setStatusCode(statusCode);
            response.setBody(body);
            return response;
        }
    }

    @TestSetup
    static void setup() {
        Test.setMock(HttpCalloutMock.class, new SapMock(200, '{}'));
        Company__c company = new Company__c(Name = 'Trizen', Company_Code__c = '5055');
        insert company;
        Project__c project = new Project__c(Name = 'Pull Project', Email__c = 'pull.project@example.com', Company__c = company.Id,
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
        insert project;
        Unit__c flat = new Unit__c(Material_Code__c = MATERIAL);
        insert flat;
        Account buyer = new Account(Name = 'Pull Buyer', SAP_Customer_Code__c = CUSTOMER);
        Account noBooking = new Account(Name = 'Pull Prospect', SAP_Customer_Code__c = '3009999');
        insert new List<Account>{ buyer, noBooking };
        insert new Opportunity(Name = 'Pull Booking', AccountId = buyer.Id, Unit__c = flat.Id, Project__c = project.Id,
            SAP_Sales_Order_No__c = SALES_ORDER, StageName = 'Offer Letter and Deposit Collection',
            CloseDate = Date.today().addMonths(3));
    }

    private static void configure() {
        SAPCallout.settingsInTest.put('Payments', new SAP_Interface_Setting__mdt(
            DeveloperName = 'Payments', Active__c = true, Named_Credential__c = 'SAP', Path__c = '/customerLineItems',
            Page_Size__c = 1000, Batch_Size__c = 10, Initial_From_Date__c = Date.newInstance(2000, 1, 1), Retry_Delays_Minutes__c = '1,5,10'
        ));
    }

    private static SapMock answer(Integer statusCode, Object body) {
        SapMock mock = new SapMock(statusCode, body instanceof String ? (String) body : JSON.serialize(body));
        Test.setMock(HttpCalloutMock.class, mock);
        return mock;
    }

    private static Map<String, Object> lineItems(List<Map<String, Object>> lines) {
        return new Map<String, Object>{ 'lineItems' => lines };
    }

    private static Map<String, Object> deposit(String documentNo, String salesOrder) {
        return new Map<String, Object>{
            'customerCode' => CUSTOMER, 'assignment' => salesOrder, 'documentNo' => documentNo,
            'documentType' => 'DZ', 'documentDate' => '01.12.2026', 'amountInDocumentCurrency' => '1,000.00',
            'documentCurrency' => 'LKR', 'localCurrencyAmount' => '1,000.00', 'localCurrency' => 'LKR',
            'reference' => MATERIAL, 'ref1' => 'DEPOSIT'
        };
    }

    private static Account buyer() {
        return [SELECT Id, SAP_Payments_Synced_Until__c FROM Account WHERE SAP_Customer_Code__c = :CUSTOMER];
    }

    private static List<Integration_Log__c> logs() {
        return [SELECT Status__c, Status_Code__c, Error_Category__c, Error_Message__c, Method_Name__c, RecordId__c,
                    Integration_Direction__c, API_CalloutRequestBody__c
                FROM Integration_Log__c WHERE Class_Name__c = 'SAPReceiptCustomerSync'];
    }

    private static String today() {
        return SAPCallout.format(Date.today(), 'dd.MM.yyyy');
    }

    // ---------------------------------------------------------------------------------------------
    // A run
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void eachCustomerIsAskedForPerCompanyAndItsPaymentsAreSaved() {
        configure();
        SapMock mock = answer(200, lineItems(new List<Map<String, Object>>{ deposit('1400000101', SALES_ORDER) }));

        Test.startTest();
        SAPReceiptCustomerSync.runInitialTransfer();
        Test.stopTest();

        Assert.areEqual(1, mock.endpoints.size(), 'Only the customer with a booking is asked for, once for its one company.');
        Assert.areEqual('callout:SAP/customerLineItems', mock.endpoints[0]);
        Assert.areEqual(new Map<String, Object>{
            'companyCode' => '5055', 'customer' => '3001252', 'dateFrom' => '01.01.2000', 'dateTo' => today(), 'notedItems' => 'X'
        }, JSON.deserializeUntyped(mock.bodies[0]), 'The customer code is sent for the initial transfer.');
        Assert.areEqual(1, [SELECT COUNT() FROM SAP_Receipt__c WHERE SAP_Document_No__c = '1400000101']);
        Assert.areEqual(Date.today(), buyer().SAP_Payments_Synced_Until__c);
        Assert.areEqual(0, logs().size(), 'Nothing is logged when all goes well.');
        Assert.areEqual(Date.today(), SAP_Sync_State__c.getInstance('Payments 5055').Synced_Until__c,
            'The daily pull takes over from the day the transfer started.');
    }

    @IsTest
    static void theNextRunStartsFromTheCustomersOwnSyncedDate() {
        configure();
        update new Account(Id = buyer().Id, SAP_Payments_Synced_Until__c = Date.newInstance(2026, 12, 1));
        SapMock mock = answer(200, '[]');

        Test.startTest();
        SAPReceiptCustomerSync.run(new Set<Id>{ buyer().Id });
        Test.stopTest();

        Assert.areEqual(1, mock.endpoints.size());
        Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(mock.bodies[0]);
        Assert.areEqual('01.12.2026', sent.get('dateFrom'));
        Assert.areEqual(today(), sent.get('dateTo'));
        Assert.areEqual(Date.today(), buyer().SAP_Payments_Synced_Until__c);
        Assert.isNull(SAP_Sync_State__c.getInstance('Payments 5055'), 'Pulling some customers does not touch the daily dates.');
    }

    @IsTest
    static void aLineThatCannotBeSavedIsLoggedAndItsCustomerAskedAgain() {
        configure();
        answer(200, lineItems(new List<Map<String, Object>>{ deposit('1400000102', 'SO-NOT-MIGRATED') }));

        Test.startTest();
        SAPReceiptCustomerSync.run(new Set<Id>{ buyer().Id });
        Test.stopTest();

        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.areEqual('Master Data Error', logs[0].Error_Category__c);
        Assert.areEqual('saveLines', logs[0].Method_Name__c);
        Assert.areEqual('SAP - SFDC', logs[0].Integration_Direction__c);
        Assert.isTrue(logs[0].Error_Message__c.startsWith('Document 1400000102: Sales order SO-NOT-MIGRATED'), logs[0].Error_Message__c);
        Assert.isNull(buyer().SAP_Payments_Synced_Until__c, 'The same dates are asked for again until the line is saved.');
    }

    @IsTest
    static void anAnswerThatIsNotAListIsLogged() {
        configure();
        answer(200, '{"message":"no data"}');

        Test.startTest();
        SAPReceiptCustomerSync.runInitialTransfer();
        Test.stopTest();

        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.areEqual('Technical Error', logs[0].Error_Category__c);
        Assert.areEqual(buyer().Id, logs[0].RecordId__c);
        Assert.isTrue(logs[0].Error_Message__c.contains('not with a list of line items'), logs[0].Error_Message__c);
        Assert.isNull(buyer().SAP_Payments_Synced_Until__c);
    }

    // ---------------------------------------------------------------------------------------------
    // Retries
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void aTechnicalErrorRetriesThatCustomerOnlyWithoutALog() {
        configure();
        answer(503, 'Service Unavailable');

        Test.startTest();
        SAPReceiptCustomerSync.runInitialTransfer();
        Test.stopTest();

        Assert.areEqual(1, SAPReceiptCustomerSync.retriesInTest.size());
        Assert.areEqual(new Set<Id>{ buyer().Id }, SAPReceiptCustomerSync.retriesInTest[0].accountIds);
        Assert.areEqual(1, SAPReceiptCustomerSync.retriesInTest[0].attempt);
        Assert.isTrue(SAPReceiptCustomerSync.retriesInTest[0].initialTransfer, 'A retry is still part of the initial transfer.');
        Assert.areEqual(Date.today(), SAPReceiptCustomerSync.retriesInTest[0].runDate);
        Assert.areEqual(1, SAPReceiptCustomerSync.delaysInTest[0], 'The first retry waits the first delay.');
        Assert.areEqual(0, logs().size(), 'Nothing is logged while a retry is still to come.');
    }

    @IsTest
    static void afterTheLastRetryTheCustomerIsLoggedOnce() {
        configure();
        answer(503, 'Service Unavailable');

        Test.startTest();
        Database.executeBatch(new SAPReceiptCustomerSync(new Set<Id>{ buyer().Id }, 3, true, Date.today()), 10);
        Test.stopTest();

        Assert.areEqual(0, SAPReceiptCustomerSync.retriesInTest.size());
        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.areEqual('503', logs[0].Status_Code__c);
        Assert.areEqual('Technical Error', logs[0].Error_Category__c);
        Assert.areEqual('Failed', logs[0].Status__c);
        Assert.areEqual(buyer().Id, logs[0].RecordId__c);
        Assert.isTrue(logs[0].Error_Message__c.contains('after 4 attempts'), logs[0].Error_Message__c);
        Assert.isTrue(logs[0].API_CalloutRequestBody__c.startsWith('POST callout:SAP/customerLineItems'), logs[0].API_CalloutRequestBody__c);
        Assert.isTrue(logs[0].API_CalloutRequestBody__c.contains('3001252'), 'The body sent is logged (rich text: quotes escaped).');
    }

    @IsTest
    static void withNoRetryDelaysAFailureIsLoggedAtOnce() {
        configure();
        SAPCallout.settingsInTest.get('Payments').Retry_Delays_Minutes__c = '';
        answer(429, 'Too Many Requests');

        Test.startTest();
        SAPReceiptCustomerSync.runInitialTransfer();
        Test.stopTest();

        Assert.areEqual(0, SAPReceiptCustomerSync.retriesInTest.size());
        Assert.areEqual(1, logs().size());
        Assert.areEqual('Rate Limit Error', logs()[0].Error_Category__c);
    }

    @IsTest
    static void anAuthenticationErrorStopsTheRunWithOneLog() {
        configure();
        answer(401, 'Unauthorized');

        Test.startTest();
        SAPReceiptCustomerSync.runInitialTransfer();
        Test.stopTest();

        Assert.areEqual(0, SAPReceiptCustomerSync.retriesInTest.size(), 'It would fail the same way again.');
        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.areEqual('Authentication Error', logs[0].Error_Category__c);
        Assert.isTrue(logs[0].Error_Message__c.contains('Named Credential'), logs[0].Error_Message__c);
        Assert.isNull(SAP_Sync_State__c.getInstance('Payments 5055'), 'A stopped transfer is not done.');
    }

    @IsTest
    static void aBadRequestIsLoggedForTheCustomerWithoutRetry() {
        configure();
        answer(400, '{"error":{"message":{"value":"Customer 3001252 not in company 5055"}}}');

        Test.startTest();
        SAPReceiptCustomerSync.runInitialTransfer();
        Test.stopTest();

        Assert.areEqual(0, SAPReceiptCustomerSync.retriesInTest.size());
        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.areEqual('Customer 3001252 not in company 5055', logs[0].Error_Message__c, 'SAP\'s own message is kept.');
    }

    // ---------------------------------------------------------------------------------------------
    // Arguments
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void someCustomersMustBeNamed() {
        try {
            SAPReceiptCustomerSync.run(new Set<Id>());
            Assert.fail('An empty set was accepted.');
        } catch (IllegalArgumentException expected) {
            Assert.isTrue(expected.getMessage().contains('Accounts'));
        }
    }
}