/**
 * The daily pull of SAP line items (SAPReceiptSync): one call per company code with the customer
 * left blank and the parameters in the body, a large answer saved part by part, each company's
 * synced-until date, retries, and Integration_Log__c written for failures only.
 */
@IsTest
private class SAPReceiptSyncTest {

    private static final String CUSTOMER = '3001252';
    private static final String SALES_ORDER = 'SO-3001';
    private static final String MATERIAL = 'D401TZ3';
    private static final Date FROM_DATE = Date.newInstance(2026, 12, 1);
    private static final Date TO_DATE = Date.newInstance(2026, 12, 7);

    /** Answers every call with the same status and body, and remembers the calls to SAP. */
    private class SapMock implements HttpCalloutMock {
        Integer statusCode;
        String body;
        List<HttpRequest> requests = new List<HttpRequest>();

        SapMock(Integer statusCode, String body) {
            this.statusCode = statusCode;
            this.body = body;
        }

        public HttpResponse respond(HttpRequest request) {
            // Only calls to SAP: inserting a project also starts the org's own SharePoint callout.
            if (request.getEndpoint().startsWith('callout:SAP/')) {
                requests.add(request);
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
        Company__c trizen = new Company__c(Name = 'Trizen', Company_Code__c = '5055');
        insert new List<Company__c>{ trizen, new Company__c(Name = 'Waterfront', Company_Code__c = '5030') };
        Project__c project = new Project__c(Name = 'Daily Project', Email__c = 'daily.project@example.com', Company__c = trizen.Id,
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
        insert project;
        Unit__c flat = new Unit__c(Material_Code__c = MATERIAL);
        insert flat;
        Account buyer = new Account(Name = 'Daily Buyer', SAP_Customer_Code__c = CUSTOMER);
        insert buyer;
        insert new Opportunity(Name = 'Daily Booking', AccountId = buyer.Id, Unit__c = flat.Id, Project__c = project.Id,
            SAP_Sales_Order_No__c = SALES_ORDER, StageName = 'Offer Letter and Deposit Collection',
            CloseDate = Date.today().addMonths(3));
    }

    private static void configure(Integer recordsPerTransaction) {
        SAPCallout.settingsInTest.put('Payments', new SAP_Interface_Setting__mdt(
            DeveloperName = 'Payments', Active__c = true, Named_Credential__c = 'SAP', Path__c = '/customerLineItems',
            Page_Size__c = recordsPerTransaction, Batch_Size__c = 10, Initial_From_Date__c = Date.newInstance(2000, 1, 1),
            Retry_Delays_Minutes__c = '1,5,10'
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

    private static Map<String, Object> line(String documentNo, String documentType, String salesOrder) {
        return new Map<String, Object>{
            'customerCode' => CUSTOMER, 'assignment' => salesOrder, 'documentNo' => documentNo,
            'documentType' => documentType, 'documentDate' => '02.12.2026', 'amountInDocumentCurrency' => '1,000.00',
            'documentCurrency' => 'LKR', 'localCurrencyAmount' => '1,000.00', 'localCurrency' => 'LKR',
            'reference' => MATERIAL, 'ref1' => 'DEPOSIT'
        };
    }

    private static void syncedUntil(String companyCode, Date value) {
        insert new SAP_Sync_State__c(Name = 'Payments ' + companyCode, Synced_Until__c = value);
    }

    private static Date syncedUntil(String companyCode) {
        SAP_Sync_State__c state = SAP_Sync_State__c.getInstance('Payments ' + companyCode);
        return state == null ? null : state.Synced_Until__c;
    }

    private static List<Integration_Log__c> logs() {
        return [SELECT Status_Code__c, Error_Category__c, Error_Message__c, Method_Name__c, API_CalloutRequestBody__c
                FROM Integration_Log__c WHERE Class_Name__c = 'SAPReceiptSync'];
    }

    private static Map<String, Object> body(HttpRequest request) {
        return (Map<String, Object>) JSON.deserializeUntyped(request.getBody());
    }

    /** The request bodies, by the company code asked for. */
    private static Map<String, Map<String, Object>> bodiesByCompany(SapMock mock) {
        Map<String, Map<String, Object>> bodies = new Map<String, Map<String, Object>>();
        for (HttpRequest request : mock.requests) {
            bodies.put((String) body(request).get('companyCode'), body(request));
        }
        return bodies;
    }

    // ---------------------------------------------------------------------------------------------
    // The scheduled run
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void eachCompanyIsAskedForEveryCustomerFromItsOwnDate() {
        configure(1000);
        syncedUntil('5030', Date.newInstance(2026, 11, 20));
        syncedUntil('5055', FROM_DATE);
        SapMock mock = answer(200, lineItems(new List<Map<String, Object>>{
            line('1400000201', 'DZ', SALES_ORDER), line('1800000201', 'DR', SALES_ORDER)
        }));

        Test.startTest();
        new SAPReceiptSyncSchedule().execute((SchedulableContext) null);
        Test.stopTest();

        Assert.areEqual(2, mock.requests.size(), 'One call per company.');
        for (HttpRequest request : mock.requests) {
            Assert.areEqual('callout:SAP/customerLineItems', request.getEndpoint(), 'Nothing in the URL.');
            Assert.areEqual('POST', request.getMethod());
        }
        String today = SAPCallout.format(Date.today());
        Map<String, Map<String, Object>> bodies = bodiesByCompany(mock);
        Assert.areEqual(new Map<String, Object>{
            'companyCode' => '5030', 'customer' => '', 'dateFrom' => '20.11.2026', 'dateTo' => today, 'notedItems' => 'X'
        }, bodies.get('5030'), 'The customer is left blank: every customer of the company.');
        Assert.areEqual(new Map<String, Object>{
            'companyCode' => '5055', 'customer' => '', 'dateFrom' => '01.12.2026', 'dateTo' => today, 'notedItems' => 'X'
        }, bodies.get('5055'));
        Assert.areEqual(2, [SELECT COUNT() FROM SAP_Receipt__c], 'The payment and the invoice are both kept.');
        Assert.areEqual(Date.today(), syncedUntil('5030'));
        Assert.areEqual(Date.today(), syncedUntil('5055'));
        Assert.areEqual(0, logs().size());
    }

    @IsTest
    static void aCompanyWithoutADateWaitsForTheInitialTransfer() {
        configure(1000);
        syncedUntil('5055', FROM_DATE);
        SapMock mock = answer(200, '[]');

        Test.startTest();
        new SAPReceiptSyncSchedule().execute((SchedulableContext) null);
        Test.stopTest();

        Assert.areEqual(1, mock.requests.size(), 'Only 5055 is asked for.');
        Assert.areEqual('5055', body(mock.requests[0]).get('companyCode'));
        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.isTrue(logs[0].Error_Message__c.startsWith('Company 5030 was skipped'), logs[0].Error_Message__c);
        Assert.isNull(syncedUntil('5030'));
    }

    @IsTest
    static void nothingRunsWhileTheSettingIsInactive() {
        configure(1000);
        SAPCallout.settingsInTest.get('Payments').Active__c = false;
        syncedUntil('5055', FROM_DATE);
        SapMock mock = answer(200, '[]');

        Test.startTest();
        System.schedule('SAP Payment Sync Test', '0 0 2 * * ?', new SAPReceiptSyncSchedule());
        new SAPReceiptSyncSchedule().execute((SchedulableContext) null);
        Test.stopTest();

        Assert.areEqual(0, mock.requests.size());
        Assert.isFalse(SAPReceiptSync.isRunning());
    }

    // ---------------------------------------------------------------------------------------------
    // A large answer
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void aLargeAnswerIsSavedPartByPartWithoutCallingAgain() {
        configure(2);
        SapMock mock = answer(200, lineItems(new List<Map<String, Object>>{
            line('1400000202', 'DZ', SALES_ORDER), line('1400000203', 'DZ', SALES_ORDER), line('1800000204', 'DR', SALES_ORDER)
        }));

        Test.startTest();
        SAPReceiptSync.run('5055', FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(2, [SELECT COUNT() FROM SAP_Receipt__c], 'The first part is saved.');
        Assert.areEqual(1, SAPReceiptSync.queuedInTest.size(), 'The rest is left to the next queueable.');
        SAPReceiptSync next = SAPReceiptSync.queuedInTest[0];
        Assert.areEqual(1, next.remaining.size());
        Assert.areEqual('5055', next.companyCode);
        Assert.isNull(syncedUntil('5055'), 'Not synced until every part is saved.');

        next.execute((QueueableContext) null);

        Assert.areEqual(1, mock.requests.size(), 'The rest is saved without asking SAP again.');
        Assert.areEqual(3, [SELECT COUNT() FROM SAP_Receipt__c]);
        Assert.areEqual('5055', [SELECT Company_Code__c FROM SAP_Receipt__c WHERE SAP_Document_No__c = '1800000204'].Company_Code__c,
            'A line has the company code it was asked for.');
        Assert.areEqual(TO_DATE, syncedUntil('5055'));
    }

    @IsTest
    static void aLineThatCannotBeSavedIsLoggedAndTheRunGoesOn() {
        configure(1000);
        answer(200, lineItems(new List<Map<String, Object>>{ line('1400000206', 'DZ', 'SO-NOT-MIGRATED') }));

        Test.startTest();
        SAPReceiptSync.run('5055', FROM_DATE, TO_DATE);
        Test.stopTest();

        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.areEqual('Master Data Error', logs[0].Error_Category__c);
        Assert.areEqual('saveLines', logs[0].Method_Name__c);
        Assert.areEqual(TO_DATE, syncedUntil('5055'), 'One bad line does not hold every customer back.');
    }

    @IsTest
    static void anAnswerThatIsNotAListIsLogged() {
        configure(1000);
        answer(200, '{"message":"no data"}');

        Test.startTest();
        SAPReceiptSync.run('5055', FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(1, logs().size());
        Assert.isTrue(logs()[0].Error_Message__c.contains('not with a list of line items'), logs()[0].Error_Message__c);
        Assert.isNull(syncedUntil('5055'));
    }

    // ---------------------------------------------------------------------------------------------
    // Retries
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void aTechnicalErrorIsRetriedWithoutALog() {
        configure(1000);
        answer(503, 'Service Unavailable');

        Test.startTest();
        SAPReceiptSync.run('5055', FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(1, SAPReceiptSync.queuedInTest.size());
        Assert.areEqual(1, SAPReceiptSync.queuedInTest[0].attempt);
        Assert.isNull(SAPReceiptSync.queuedInTest[0].remaining, 'The retry calls SAP again.');
        Assert.areEqual(1, SAPReceiptSync.delaysInTest[0]);
        Assert.areEqual(0, logs().size());
    }

    @IsTest
    static void afterTheLastRetryTheFailureIsLoggedOnce() {
        configure(1000);
        answer(503, 'Service Unavailable');

        Test.startTest();
        System.enqueueJob(new SAPReceiptSync('5055', FROM_DATE, TO_DATE, 3, null));
        Test.stopTest();

        Assert.areEqual(0, SAPReceiptSync.queuedInTest.size());
        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.areEqual('503', logs[0].Status_Code__c);
        Assert.isTrue(logs[0].Error_Message__c.contains('after 4 attempts'), logs[0].Error_Message__c);
        Assert.isTrue(logs[0].API_CalloutRequestBody__c.startsWith('POST callout:SAP/customerLineItems'), logs[0].API_CalloutRequestBody__c);
        Assert.isTrue(logs[0].API_CalloutRequestBody__c.contains('notedItems'), 'The body sent is logged (rich text: quotes escaped).');
        Assert.isNull(syncedUntil('5055'), 'The next run asks for the same range again.');
    }

    @IsTest
    static void aRangeNeedsACompanyAndMustRunForwards() {
        for (List<Object> bad : new List<List<Object>>{
            new List<Object>{ '', FROM_DATE, TO_DATE }, new List<Object>{ '5055', TO_DATE, FROM_DATE }
        }) {
            try {
                SAPReceiptSync.run((String) bad[0], (Date) bad[1], (Date) bad[2]);
                Assert.fail('Accepted: ' + bad);
            } catch (IllegalArgumentException expected) {
                Assert.isTrue(expected.getMessage().contains('company code'));
            }
        }
    }
}