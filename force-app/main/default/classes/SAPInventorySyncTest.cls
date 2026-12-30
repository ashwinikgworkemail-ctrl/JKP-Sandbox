/**
 * The scheduled pull of SAP material masters (SAPInventorySync) and how they are saved
 * (SAP_Inventory): the request in the body, create-or-update in bulk, distribution channels as one
 * value or a list, a large answer saved part by part, retries, and Integration_Log__c written for
 * failures only.
 */
@IsTest
private class SAPInventorySyncTest {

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

    /** SAP does not answer at all. */
    private class TimeoutMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            throw new CalloutException('Read timed out');
        }
    }

    private static SapMock answer(Integer statusCode, Object body) {
        SapMock mock = new SapMock(statusCode, body instanceof String ? (String) body : JSON.serialize(body));
        Test.setMock(HttpCalloutMock.class, mock);
        return mock;
    }

    private static void configure(Integer recordsPerTransaction) {
        SAPCallout.settingsInTest.put('Inventory', new SAP_Interface_Setting__mdt(
            DeveloperName = 'Inventory', Active__c = true, Named_Credential__c = 'SAP',
            Path__c = '/materialMasters', Page_Size__c = recordsPerTransaction, Initial_From_Date__c = Date.newInstance(2000, 1, 1),
            Retry_Delays_Minutes__c = '1,5,10'
        ));
    }

    /** A material as SAP sends it. */
    private static Map<String, Object> material(String code, String materialGroup) {
        return new Map<String, Object>{
            'materialCode' => code, 'materialGroup' => materialGroup, 'materialDescription' => 'From SAP',
            'plant' => '5055', 'salesOrganization' => '5055', 'distributionChannel' => '80',
            'itemCategoryGroup' => '01', 'companyCode' => '5055'
        };
    }

    private static Map<String, Object> materialMasters(List<Object> materials) {
        return new Map<String, Object>{ 'materialMasters' => materials };
    }

    private static Parking__c carPark(String code) {
        Project__c project = new Project__c(Name = 'Sync Test Project', Email__c = 'sync.project@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
        insert project;
        Block__c block = new Block__c(Name = 'Sync Test Block', Project__c = project.Id);
        insert block;
        Parking__c record = new Parking__c(Material_Code__c = code, Block__c = block.Id, Parking_Type__c = 'Car',
            Total_Parking__c = 10, Available_Parking__c = 10, Distribution_Channel__c = '81');
        insert record;
        return record;
    }

    private static Unit__c unit(String code, String channels) {
        Unit__c record = new Unit__c(Material_Code__c = code, Unit_Name_Code__c = 'Doc ' + code, Distribution_Channel__c = channels);
        insert record;
        return record;
    }

    private static Unit__c savedUnit(String code) {
        return [SELECT Id, Material_Code__c, Unit_Name_Code__c, Plant__c, Company_Code__c, Distribution_Channel__c,
                Description__c FROM Unit__c WHERE Material_Code__c = :code];
    }

    private static List<Integration_Log__c> logs() {
        return [SELECT Integration_Name__c, Method_Name__c, Status__c, Status_Code__c, Error_Category__c,
                Error_Message__c, API_JSON_body__c, API_CalloutRequestBody__c, RecordId__c
                FROM Integration_Log__c WHERE Integration_Name__c = 'SAP Inventory Sync'];
    }

    /** Whether one of the logs' messages starts with the prefix. */
    private static Boolean logged(List<Integration_Log__c> logs, String prefix) {
        for (Integration_Log__c log : logs) {
            if (log.Error_Message__c.startsWith(prefix)) {
                return true;
            }
        }
        return false;
    }

    private static Date syncedUntil() {
        SAP_Sync_State__c state = SAP_Sync_State__c.getInstance(SAPInventorySync.INTERFACE_NAME);
        return state == null ? null : state.Synced_Until__c;
    }

    private static Map<String, Object> body(HttpRequest request) {
        return (Map<String, Object>) JSON.deserializeUntyped(request.getBody());
    }

    // ---------------------------------------------------------------------------------------------
    // The call and saving its answer
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void theDatesGoInTheBodyAndMaterialsAreCreatedOrUpdatedWhateverTheCase() {
        configure(500);
        unit('B212TZ1', '80');
        carPark('CP-B2-045');

        // SAP's answer as agreed: one channel or a list of them.
        String answer = '{"materialMasters":['
            + '{"materialCode":"b212tz1","materialGroup":"Unit","materialDescription":"Tower Z - 21st floor - Unit 2",'
            + '"plant":"5055","salesOrganization":"5055","distributionChannels":["80","81"],"itemCategoryGroup":"01","companyCode":"5055"},'
            + '{"materialCode":"C112TZ1","materialGroup":"Unit","plant":"5055","distributionChannel":"80","companyCode":"5055"},'
            + '{"materialCode":"cp-b2-045","materialGroup":"Car Park","materialDescription":"Car Park for Trizen Project",'
            + '"plant":"5055","salesOrganization":"5055","distributionChannel":"80","itemCategoryGroup":"01","companyCode":"5055"}]}';
        SapMock mock = answer(200, answer);

        Test.startTest();
        SAPInventorySync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(1, mock.requests.size(), 'One call: SAP sends the whole range at once.');
        HttpRequest request = mock.requests[0];
        Assert.areEqual('callout:SAP/materialMasters', request.getEndpoint(), 'Nothing in the URL.');
        Assert.areEqual('POST', request.getMethod());
        Assert.areEqual('application/json', request.getHeader('Content-Type'));
        Assert.areEqual(new Map<String, Object>{ 'fromDate' => '01.12.2026', 'toDate' => '07.12.2026' }, body(request));

        Unit__c existing = savedUnit('B212TZ1');
        Assert.areEqual('80;81', existing.Distribution_Channel__c, 'The list is the unit\'s channels.');
        Assert.areEqual('Tower Z - 21st floor - Unit 2', existing.Description__c);
        Assert.areEqual('Doc B212TZ1', existing.Unit_Name_Code__c, 'The document unit number is not touched by SAP.');

        Unit__c created = savedUnit('C112TZ1');
        Assert.areEqual('80', created.Distribution_Channel__c);
        Assert.areEqual('5055', created.Company_Code__c);
        Assert.areEqual('5055', created.Plant__c);
        Assert.isNull(created.Unit_Name_Code__c);

        Parking__c parking = [SELECT Description__c, Distribution_Channel__c FROM Parking__c WHERE Material_Code__c = 'CP-B2-045'];
        Assert.areEqual('Car Park for Trizen Project', parking.Description__c);
        Assert.areEqual('80', parking.Distribution_Channel__c, 'A single channel replaces the ones the car park had.');

        Assert.areEqual(0, logs().size(), 'Nothing is logged when everything saves.');
        Assert.areEqual(TO_DATE, syncedUntil(), 'The whole range was read.');
    }

    @IsTest
    static void aChannelIsOneValueOrAListAndAlwaysTheFullSet() {
        unit('U-LIST-1', '80;81');
        unit('U-LIST-2', '80;81');
        unit('U-LIST-3', '81');
        unit('U-LIST-4', '80');
        unit('U-LIST-5', null);

        List<SAP_Inventory.MaterialMaster> materials = new List<SAP_Inventory.MaterialMaster>();
        for (String answer : new List<String>{
            '{"materialCode":"U-LIST-1","materialGroup":"Unit","distributionChannel":["81"]}',
            '{"materialCode":"U-LIST-2","materialGroup":"Unit","distributionChannels":[]}',
            '{"materialCode":"U-LIST-3","materialGroup":"Unit"}',
            '{"materialCode":"U-LIST-4","materialGroup":"Unit","distributionChannel":""}',
            '{"materialCode":"U-LIST-5","materialGroup":"Unit","distributionChannel":"81"}',
            '{"MaterialCode":"U-LIST-5","materialGroup":"Unit","DistributionChannel":"80"}'
        }) {
            materials.add(SAP_Inventory.read((Map<String, Object>) JSON.deserializeUntyped(answer)));
        }

        SAP_Inventory.saveMaterialMasters(materials);

        Assert.areEqual('81', savedUnit('U-LIST-1').Distribution_Channel__c, 'The list replaces the channels.');
        Assert.isNull(savedUnit('U-LIST-2').Distribution_Channel__c, 'An empty list removes them all.');
        Assert.areEqual('81', savedUnit('U-LIST-3').Distribution_Channel__c, 'No channel sent: left as it is.');
        Assert.areEqual('80', savedUnit('U-LIST-4').Distribution_Channel__c, 'A blank channel: left as it is.');
        Assert.areEqual('80;81', savedUnit('U-LIST-5').Distribution_Channel__c,
            'The same material twice in one answer: the channels of both. Names ignore case.');
    }

    @IsTest
    static void aWholeAnswerIsSavedWithAFewQueriesAndStatements() {
        configure(500);
        List<Object> materials = new List<Object>();
        for (Integer i = 0; i < 400; i++) {
            materials.add(material('BULK-' + i, 'Unit'));
        }
        unit('BULK-0', '81');
        answer(200, materialMasters(materials));

        Test.startTest();
        new SAPInventorySync(FROM_DATE, TO_DATE, 0, null).execute((QueueableContext) null);
        Integer queries = Limits.getQueries();
        Integer statements = Limits.getDmlStatements();
        Test.stopTest();

        Assert.areEqual(400, [SELECT COUNT() FROM Unit__c WHERE Material_Code__c LIKE 'BULK-%']);
        Assert.areEqual('80', savedUnit('BULK-0').Distribution_Channel__c);
        Assert.isTrue(queries <= 5, 'Queries for 400 materials: ' + queries);
        Assert.isTrue(statements <= 5, 'DML statements for 400 materials: ' + statements);
    }

    @IsTest
    static void aLargeAnswerIsSavedPartByPartWithoutCallingAgain() {
        configure(2);
        SapMock mock = answer(200, materialMasters(new List<Object>{
            material('PT-1', 'Unit'), material('PT-2', 'Unit'), material('PT-3', 'Unit')
        }));

        Test.startTest();
        SAPInventorySync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(2, [SELECT COUNT() FROM Unit__c WHERE Material_Code__c LIKE 'PT-%'], 'The first part is saved.');
        Assert.areEqual(1, SAPInventorySync.queuedInTest.size(), 'The rest is left to the next queueable.');
        SAPInventorySync next = SAPInventorySync.queuedInTest[0];
        Assert.areEqual(1, next.remaining.size());
        Assert.areEqual(FROM_DATE, next.fromDate);
        Assert.areEqual(TO_DATE, next.toDate);
        Assert.isNull(syncedUntil(), 'Not synced until every part is saved.');

        next.execute((QueueableContext) null);

        Assert.areEqual(1, mock.requests.size(), 'The rest is saved without asking SAP again.');
        Assert.areEqual(3, [SELECT COUNT() FROM Unit__c WHERE Material_Code__c LIKE 'PT-%']);
        Assert.areEqual(TO_DATE, syncedUntil());
    }

    @IsTest
    static void badMaterialsAreLoggedOneByOneAndTheRestAreSaved() {
        configure(500);
        Map<String, Object> noCode = material(null, 'Unit');
        Map<String, Object> land = material('L-1', 'Land');
        Map<String, Object> first = material('U-TWICE', 'Unit');
        Map<String, Object> second = material('U-TWICE', 'Unit');
        second.put('materialDescription', 'Second version');
        answer(200, materialMasters(new List<Object>{
            noCode, land, material('P-NEW-1', 'Car Park'), material('U-GOOD-1', 'Unit'), first, second, 'not a material'
        }));

        Test.startTest();
        SAPInventorySync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(1, [SELECT COUNT() FROM Unit__c WHERE Material_Code__c = 'U-GOOD-1']);
        Assert.areEqual('Second version', savedUnit('U-TWICE').Description__c, 'The last record of a material wins.');

        List<Integration_Log__c> logs = logs();
        Assert.areEqual(4, logs.size(), 'One log per failed material: ' + JSON.serialize(logs));
        Assert.isTrue(logged(logs, '(no materialCode): materialCode is required'));
        Assert.isTrue(logged(logs, '(no materialCode): Material record is empty'), 'An entry that is not a JSON object.');
        Assert.isTrue(logged(logs, 'L-1: Unsupported materialGroup'));
        Assert.isTrue(logged(logs, 'P-NEW-1: '), 'A car park needs its block, type and counts.');
        for (Integration_Log__c log : logs) {
            Assert.areEqual('Failed', log.Status__c);
            Assert.areEqual('Master Data Error', log.Error_Category__c);
            Assert.areEqual('saveMaterialMasters', log.Method_Name__c);
            if (!log.Error_Message__c.contains('record is empty')) {
                Assert.isNotNull(log.API_JSON_body__c, 'The material as SAP sent it is kept for reprocessing.');
            }
        }
        Assert.areEqual(TO_DATE, syncedUntil(), 'Bad materials are logged; they do not hold the range back.');
    }

    // ---------------------------------------------------------------------------------------------
    // Retries and SAP errors
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void aTechnicalErrorIsRetriedWithoutALog() {
        configure(500);
        answer(503, '{"error":"Service Unavailable"}');

        Test.startTest();
        SAPInventorySync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(1, SAPInventorySync.queuedInTest.size(), 'A 503 is tried again.');
        Assert.areEqual(1, SAPInventorySync.queuedInTest[0].attempt);
        Assert.isNull(SAPInventorySync.queuedInTest[0].remaining, 'The retry calls SAP again.');
        Assert.areEqual(1, SAPInventorySync.delaysInTest[0], 'The first retry waits the first delay.');
        Assert.areEqual(0, logs().size(), 'Nothing is logged while a retry is still to come.');
    }

    @IsTest
    static void afterThreeRetriesTheFailureIsLoggedOnce() {
        configure(500);
        answer(503, '{"error":"Service Unavailable"}');

        Test.startTest();
        new SAPInventorySync(FROM_DATE, TO_DATE, 3, null).execute((QueueableContext) null);
        Test.stopTest();

        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.areEqual('503', logs[0].Status_Code__c);
        Assert.areEqual('Technical Error', logs[0].Error_Category__c);
        Assert.isTrue(logs[0].API_CalloutRequestBody__c.startsWith('POST callout:SAP/materialMasters'), logs[0].API_CalloutRequestBody__c);
        Assert.isTrue(logs[0].API_CalloutRequestBody__c.contains('01.12.2026'), 'The body sent is logged (rich text: quotes escaped).');
        Assert.isNull(syncedUntil(), 'The next run asks for the same range again.');
    }

    @IsTest
    static void eachRetryWaitsItsOwnDelay() {
        configure(500);
        SAPCallout.settingsInTest.get('Inventory').Retry_Delays_Minutes__c = '2, 7';
        answer(429, 'Too Many Requests');

        Test.startTest();
        System.enqueueJob(new SAPInventorySync(FROM_DATE, TO_DATE, 1, null)); // the first retry, now running
        Test.stopTest();

        Assert.areEqual(1, SAPInventorySync.queuedInTest.size(), 'Second of two retries.');
        Assert.areEqual(2, SAPInventorySync.queuedInTest[0].attempt);
        Assert.areEqual(7, SAPInventorySync.delaysInTest[0], 'The second retry waits the second delay.');
        Assert.areEqual(0, logs().size());
    }

    @IsTest
    static void withNoRetryDelaysAFailureIsLoggedAtOnce() {
        configure(500);
        SAPCallout.settingsInTest.get('Inventory').Retry_Delays_Minutes__c = null;
        answer(503, 'Service Unavailable');

        Test.startTest();
        SAPInventorySync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(0, SAPInventorySync.queuedInTest.size(), 'Blank means no retries.');
        Assert.areEqual(1, logs().size());
        Assert.areEqual('503', logs()[0].Status_Code__c);
    }

    @IsTest
    static void noAnswerAtAllIsLoggedAsATechnicalError() {
        configure(500);
        SAPCallout.settingsInTest.get('Inventory').Retry_Delays_Minutes__c = '';
        Test.setMock(HttpCalloutMock.class, new TimeoutMock());

        Test.startTest();
        SAPInventorySync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.isNull(logs[0].Status_Code__c, 'There was no status code.');
        Assert.areEqual('Technical Error', logs[0].Error_Category__c);
        Assert.areEqual('Failed', logs[0].Status__c);
        Assert.areEqual('execute', logs[0].Method_Name__c);
    }

    @IsTest
    static void retryDelaysAreReadFromTheSetting() {
        Assert.areEqual(new List<Integer>{ 1, 5, 10 }, SAPCallout.retryDelays('1,5,10'));
        Assert.areEqual(new List<Integer>{ 3 }, SAPCallout.retryDelays(' 3 '));
        Assert.areEqual(new List<Integer>{ 1, 10 }, SAPCallout.retryDelays('0, 15, x'), 'Kept within 1-10; not a number: skipped.');
        Assert.areEqual(0, SAPCallout.retryDelays('').size());
        Assert.areEqual(0, SAPCallout.retryDelays(null).size());
    }

    @IsTest
    static void anAuthenticationErrorIsNotRetried() {
        configure(500);
        answer(401, 'Unauthorized');

        Test.startTest();
        SAPInventorySync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(0, SAPInventorySync.queuedInTest.size());
        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.areEqual('Authentication Error', logs[0].Error_Category__c);
    }

    @IsTest
    static void anAnswerThatIsNotAListOfMaterialsIsLogged() {
        configure(500);
        answer(200, '{"message":"no data"}');

        Test.startTest();
        SAPInventorySync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.isTrue(logs[0].Error_Message__c.startsWith('SAP answered, but not with a list'), logs[0].Error_Message__c);
        Assert.isNull(syncedUntil());
    }

    @IsTest
    static void theListIsReadUnderItsNameOrAsAPlainArray() {
        String item = '{"materialCode":"M-1","materialGroup":"Unit"}';
        Assert.areEqual(1, SAPCallout.items('{"materialMasters":[' + item + ']}', 'materialMasters').size());
        Assert.areEqual(1, SAPCallout.items('[' + item + ']', 'materialMasters').size());
        Assert.areEqual(0, SAPCallout.items('{"materialMasters":[]}', 'materialMasters').size());
        Assert.areEqual(new List<Object>{ 2, 3 }, SAPCallout.slice(new List<Object>{ 1, 2, 3 }, 1, 5));
    }

    // ---------------------------------------------------------------------------------------------
    // Scheduling
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void theScheduledRunStartsFromTheLastSyncedDate() {
        configure(500);
        insert new SAP_Sync_State__c(Name = SAPInventorySync.INTERFACE_NAME, Synced_Until__c = FROM_DATE);
        SapMock mock = answer(200, materialMasters(new List<Object>()));

        Test.startTest();
        new SAPInventorySyncSchedule().execute((SchedulableContext) null);
        Test.stopTest();

        Assert.areEqual(1, mock.requests.size());
        Assert.areEqual(new Map<String, Object>{ 'fromDate' => '01.12.2026', 'toDate' => SAPCallout.format(Date.today()) },
            body(mock.requests[0]));
        Assert.areEqual(Date.today(), syncedUntil());
    }

    @IsTest
    static void nothingRunsWhileTheSettingIsInactive() {
        configure(500);
        SAPCallout.settingsInTest.get('Inventory').Active__c = false;
        SapMock mock = answer(200, materialMasters(new List<Object>()));

        Test.startTest();
        System.schedule('SAP Inventory Sync Test', '0 0 1 * * ?', new SAPInventorySyncSchedule());
        new SAPInventorySyncSchedule().execute((SchedulableContext) null);
        Test.stopTest();

        Assert.areEqual(0, mock.requests.size());
    }

    @IsTest
    static void aRangeMustRunForwards() {
        try {
            SAPInventorySync.run(TO_DATE, FROM_DATE);
            Assert.fail('A backwards range was accepted.');
        } catch (IllegalArgumentException expected) {
            Assert.isTrue(expected.getMessage().contains('from date'));
        }
    }
}