/**
 * The scheduled pull of SAP tax conditions (SAPTaxSync) and how they are saved on Tax_Master__c
 * (SAP_Tax): the request in the body, create-update-deactivate by condition key, a full load
 * deactivating what SAP no longer lists, retries, and Integration_Log__c written for failures only.
 */
@IsTest
private class SAPTaxSyncTest {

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
            if (request.getEndpoint().startsWith('callout:SAP/')) {
                requests.add(request);
            }
            HttpResponse response = new HttpResponse();
            response.setStatusCode(statusCode);
            response.setBody(body);
            return response;
        }
    }

    private static SapMock answer(Integer statusCode, Object body) {
        SapMock mock = new SapMock(statusCode, body instanceof String ? (String) body : JSON.serialize(body));
        Test.setMock(HttpCalloutMock.class, mock);
        return mock;
    }

    private static void configure(Boolean active) {
        SAPCallout.settingsInTest.put('Tax', new SAP_Interface_Setting__mdt(
            DeveloperName = 'Tax', Active__c = active, Named_Credential__c = 'SAP', Path__c = '/taxConditions',
            Initial_From_Date__c = Date.newInstance(2000, 1, 1), Retry_Delays_Minutes__c = '1,5,10'));
    }

    /** A condition as SAP sends it. */
    private static Map<String, Object> condition(String taxCode, String materialClass, Object rate, String validFrom) {
        return new Map<String, Object>{
            'customerTaxClassification' => '8', 'materialTaxClassification' => materialClass,
            'description' => 'JKP_Taxable Taxable', 'taxRate' => rate, 'validFrom' => validFrom,
            'validTo' => '31.12.9999', 'taxCode' => taxCode
        };
    }

    private static Map<String, Object> taxConditions(String loadType, List<Object> conditions) {
        return new Map<String, Object>{
            'header' => new Map<String, Object>{ 'interfaceName' => 'TaxConditionMaster', 'messageId' => 'MSG-1', 'loadType' => loadType },
            'taxConditions' => conditions
        };
    }

    private static List<SAP_Tax.TaxCondition> read(List<Map<String, Object>> items) {
        List<SAP_Tax.TaxCondition> conditions = new List<SAP_Tax.TaxCondition>();
        for (Map<String, Object> item : items) {
            conditions.add(SAP_Tax.read(item));
        }
        return conditions;
    }

    private static Tax_Master__c saved(String materialClass) {
        return [SELECT Id, Name, Tax_Code__c, Description__c, Tax__c, Active__c, From_Date__c, To_Date__c,
                Customer_Tax_Classification__c, Material_Tax_Classification__c, SAP_Condition_Key__c
                FROM Tax_Master__c WHERE Material_Tax_Classification__c = :materialClass];
    }

    private static List<Integration_Log__c> logs() {
        return [SELECT Method_Name__c, Status_Code__c, Error_Category__c, Error_Message__c, API_CalloutRequestBody__c
                FROM Integration_Log__c WHERE Integration_Name__c = 'SAP Tax Sync'];
    }

    private static Date syncedUntil() {
        SAP_Sync_State__c state = SAP_Sync_State__c.getInstance(SAPTaxSync.INTERFACE_NAME);
        return state == null ? null : state.Synced_Until__c;
    }

    // ---------------------------------------------------------------------------------------------
    // The call and its answer
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void theDatesGoInTheBodyAndEachClassificationPairBecomesATaxMaster() {
        configure(true);
        SapMock mock = answer(200, taxConditions('DELTA', new List<Object>{
            condition('AE', '1', 18.00, '01.01.2024'), condition('PS', 'H', '15', '2024-01-01'), condition('V0', '0', 0, '01.01.2024')
        }));

        Test.startTest();
        SAPTaxSync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(1, mock.requests.size());
        Assert.areEqual('POST', mock.requests[0].getMethod());
        Assert.areEqual('callout:SAP/taxConditions', mock.requests[0].getEndpoint());
        Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(mock.requests[0].getBody());
        Assert.areEqual('01.12.2026', sent.get('fromDate'));
        Assert.areEqual('07.12.2026', sent.get('toDate'));

        Tax_Master__c standard = saved('1');
        Assert.areEqual(18, standard.Tax__c);
        Assert.areEqual('AE', standard.Tax_Code__c);
        Assert.areEqual('JKP_Taxable Taxable', standard.Description__c);
        Assert.areEqual('AE 8/1 18%', standard.Name);
        Assert.isTrue(standard.Active__c);
        Assert.areEqual(Date.newInstance(2024, 1, 1), standard.From_Date__c);
        Assert.isNull(standard.To_Date__c, '31.12.9999 is SAP\'s "no end".');
        Assert.areEqual('8', standard.Customer_Tax_Classification__c);
        Assert.areEqual('8|1|2024-01-01', standard.SAP_Condition_Key__c);
        Assert.areEqual(15, saved('H').Tax__c);
        Assert.areEqual(0, saved('0').Tax__c);
        Assert.areEqual(TO_DATE, syncedUntil());
        Assert.areEqual(0, logs().size());
    }

    @IsTest
    static void aKnownConditionIsUpdatedAndADeletedOneDeactivated() {
        List<SAP_Tax.ResultItem> first = SAP_Tax.save(read(new List<Map<String, Object>>{
            condition('AE', '1', 18, '01.01.2024'), condition('PS', 'H', 15, '01.01.2024')
        }));
        Assert.areEqual('Tax created.', first[0].message);

        Map<String, Object> deleted = condition('PS', 'H', null, '01.01.2024');
        deleted.put('deletionFlag', 'X');
        Map<String, Object> neverSaved = condition('V0', '0', null, '01.01.2024');
        neverSaved.put('action', 'DELETE');
        List<SAP_Tax.ResultItem> second = SAP_Tax.save(read(new List<Map<String, Object>>{
            condition('AE', '1', 18.5, '01.01.2024'), deleted, neverSaved
        }));

        Assert.areEqual('Tax updated.', second[0].message);
        Assert.areEqual(first[0].recordId, second[0].recordId);
        Assert.areEqual(18.5, saved('1').Tax__c);
        Assert.areEqual('Tax deactivated.', second[1].message);
        Tax_Master__c gone = saved('H');
        Assert.isFalse(gone.Active__c);
        Assert.areEqual(15, gone.Tax__c, 'Deactivating keeps the rate it had.');
        Assert.isTrue(second[2].success);
        Assert.areEqual(0, [SELECT COUNT() FROM Tax_Master__c WHERE Material_Tax_Classification__c = '0']);
        Assert.areEqual(2, [SELECT COUNT() FROM Tax_Master__c]);
    }

    @IsTest
    static void aNewValidFromIsANewRateAndTheLastEntryForAConditionWins() {
        List<SAP_Tax.ResultItem> results = SAP_Tax.save(read(new List<Map<String, Object>>{
            condition('AE', '1', 18, '01.01.2024'), condition('AE', '1', 20, '01.01.2027'), condition('AE', '1', 21, '01.01.2027')
        }));

        Assert.areEqual('Tax created.', results[0].message);
        Assert.isTrue(results[1].success);
        Assert.areEqual('Superseded by a later entry for the same condition in this answer.', results[1].message);
        Assert.areEqual('Tax created.', results[2].message);
        Assert.areEqual(21, [SELECT Tax__c FROM Tax_Master__c WHERE From_Date__c = 2027-01-01].Tax__c);
        Assert.areEqual(2, [SELECT COUNT() FROM Tax_Master__c]);
    }

    @IsTest
    static void aFullLoadDeactivatesWhatSapNoLongerListsButNotTaxesEnteredInSalesforce() {
        configure(true);
        SAP_Tax.save(read(new List<Map<String, Object>>{ condition('PS', 'H', 15, '01.01.2024') }));
        Tax_Master__c manual = new Tax_Master__c(Name = 'Manual', Tax__c = 5, Active__c = true);
        insert manual;
        answer(200, taxConditions('FULL', new List<Object>{ condition('AE', '1', 18, '01.01.2024') }));

        Test.startTest();
        SAPTaxSync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.isTrue(saved('1').Active__c);
        Assert.isFalse(saved('H').Active__c, 'No longer in SAP.');
        Assert.isTrue([SELECT Active__c FROM Tax_Master__c WHERE Id = :manual.Id].Active__c);
    }

    @IsTest
    static void aDeltaLoadLeavesUnlistedConditionsAlone() {
        configure(true);
        SAP_Tax.save(read(new List<Map<String, Object>>{ condition('PS', 'H', 15, '01.01.2024') }));
        answer(200, taxConditions('DELTA', new List<Object>{ condition('AE', '1', 18, '01.01.2024') }));

        Test.startTest();
        SAPTaxSync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.isTrue(saved('H').Active__c);
        Assert.isFalse(SAPTaxSync.isFullLoad('[]'));
        Assert.isTrue(SAPTaxSync.isFullLoad('{"loadType":"full","taxConditions":[]}'));
    }

    @IsTest
    static void badConditionsAreLoggedOneByOneAndTheRestAreSaved() {
        configure(true);
        Map<String, Object> noMaterialClass = condition('AE', null, 18, '01.01.2024');
        Map<String, Object> badRate = condition('AE', '2', 'eighteen', '01.01.2024');
        Map<String, Object> tooHigh = condition('AE', '3', 180, '01.01.2024');
        Map<String, Object> badDate = condition('AE', '4', 18, '32.01.2024');
        Map<String, Object> endsBeforeStart = condition('AE', '5', 18, '01.01.2024');
        endsBeforeStart.put('validTo', '31.12.2023');
        Map<String, Object> noRate = condition('AE', '7', null, '01.01.2024');
        Map<String, Object> noFrom = condition('AE', '8', 18, null);
        Map<String, Object> noCustomerClass = condition('AE', '9', 18, '01.01.2024');
        noCustomerClass.remove('customerTaxClassification');
        answer(200, taxConditions('DELTA', new List<Object>{
            noMaterialClass, badRate, tooHigh, badDate, endsBeforeStart, noRate, noFrom, noCustomerClass,
            'not a condition', condition('AE', '1', '18%', '01.01.2024')
        }));

        Test.startTest();
        SAPTaxSync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(18, saved('1').Tax__c, '"18%" is read as 18.');
        Assert.areEqual(1, [SELECT COUNT() FROM Tax_Master__c]);
        List<Integration_Log__c> logs = logs();
        Assert.areEqual(9, logs.size(), JSON.serialize(logs));
        String messages = '';
        for (Integration_Log__c log : logs) {
            Assert.areEqual('Master Data Error', log.Error_Category__c);
            messages += log.Error_Message__c + '\n';
        }
        for (String expected : new List<String>{
            'materialTaxClassification is required.', 'taxRate must be a number.', 'taxRate must be between 0 and 100.',
            'validFrom and validTo must be dates', 'validTo must not be earlier than validFrom.',
            'taxRate is required.', 'validFrom is required.', 'customerTaxClassification is required.',
            '(not a tax condition): Tax condition must be a JSON object.'
        }) {
            Assert.isTrue(messages.contains(expected), expected + ' missing from:\n' + messages);
        }
        Assert.areEqual(TO_DATE, syncedUntil(), 'Bad conditions are logged; the range is still done.');
    }

    @IsTest
    static void anAnswerWithoutTaxConditionsIsLogged() {
        configure(true);
        answer(200, '{"message":"no data"}');

        Test.startTest();
        SAPTaxSync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.isTrue(logs[0].Error_Message__c.startsWith('SAP answered, but not with a list of tax conditions'), logs[0].Error_Message__c);
        Assert.isNull(syncedUntil());
    }

    // ---------------------------------------------------------------------------------------------
    // Retries and the schedule
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void aTechnicalErrorIsRetriedWithoutALog() {
        configure(true);
        answer(503, '{"error":"Service Unavailable"}');

        Test.startTest();
        SAPTaxSync.run(FROM_DATE, TO_DATE);
        Test.stopTest();

        Assert.areEqual(1, SAPTaxSync.queuedInTest.size(), 'A 503 is tried again.');
        Assert.areEqual(1, SAPTaxSync.queuedInTest[0].attempt);
        Assert.areEqual(1, SAPTaxSync.delaysInTest[0]);
        Assert.areEqual(0, logs().size());
    }

    @IsTest
    static void afterTheLastRetryTheFailureIsLoggedOnce() {
        configure(true);
        answer(503, '{"error":"Service Unavailable"}');

        Test.startTest();
        new SAPTaxSync(FROM_DATE, TO_DATE, 3).execute((QueueableContext) null);
        Test.stopTest();

        List<Integration_Log__c> logs = logs();
        Assert.areEqual(1, logs.size());
        Assert.areEqual('503', logs[0].Status_Code__c);
        Assert.isTrue(logs[0].Error_Message__c.contains('after 4 attempts'), logs[0].Error_Message__c);
        Assert.isTrue(logs[0].API_CalloutRequestBody__c.startsWith('POST callout:SAP/taxConditions'));
        Assert.isNull(syncedUntil());
    }

    @IsTest
    static void theScheduledRunAsksFromTheLastSyncedDate() {
        configure(true);
        insert new SAP_Sync_State__c(Name = SAPTaxSync.INTERFACE_NAME, Synced_Until__c = FROM_DATE);
        SapMock mock = answer(200, taxConditions('DELTA', new List<Object>()));

        Test.startTest();
        new SAPTaxSyncSchedule().execute(null);
        Test.stopTest();

        Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(mock.requests[0].getBody());
        Assert.areEqual('01.12.2026', sent.get('fromDate'));
        Assert.areEqual(SAPCallout.format(Date.today()), sent.get('toDate'));
        Assert.areEqual(Date.today(), syncedUntil());
    }

    @IsTest
    static void nothingRunsWhileTheSettingIsInactive() {
        configure(false);
        SapMock mock = answer(200, taxConditions('DELTA', new List<Object>()));

        Test.startTest();
        SAPTaxSync.startScheduledRun();
        Test.stopTest();

        Assert.areEqual(0, mock.requests.size());
        try {
            SAPTaxSync.run(TO_DATE, FROM_DATE);
            Assert.fail('A reversed range is refused.');
        } catch (IllegalArgumentException ex) {
            Assert.isTrue(ex.getMessage().startsWith('Give a date range'));
        }
    }
}