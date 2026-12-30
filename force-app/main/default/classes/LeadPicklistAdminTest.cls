@isTest
private class LeadPicklistAdminTest {

    private static final String FIELD = 'Budget_Aligned__c';

    // The org's own Tooling API as this class uses it: a query for the field's id, a read of its metadata, and the
    // write back. It remembers what was sent so the tests can check the value set that went out.
    private class ToolingMock implements HttpCalloutMock {
        // The value set the field is pretending to have
        List<Object> values = new List<Object>{
            new Map<String, Object>{ 'valueName' => 'Below Project Budget', 'label' => 'Below Project Budget',
                                     'default' => false, 'isActive' => null, 'color' => null },
            new Map<String, Object>{ 'valueName' => 'Luxury Buyer', 'label' => 'Luxury Buyer',
                                     'default' => false, 'isActive' => false, 'color' => null }
        };
        Integer patchStatus = 204;
        Boolean fieldFound = true;
        String patchedBody;
        List<String> calls = new List<String>();

        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            calls.add(req.getMethod() + ' ' + req.getEndpoint());

            if (req.getEndpoint().contains('/tooling/query/')) {
                res.setStatusCode(200);
                res.setBody(JSON.serialize(new Map<String, Object>{
                    'records' => fieldFound
                        ? new List<Object>{ new Map<String, Object>{ 'Id' => '00Nh20000002lMDEAY' } }
                        : new List<Object>()
                }));
                return res;
            }
            if (req.getMethod() == 'GET') {
                res.setStatusCode(200);
                res.setBody(JSON.serialize(new Map<String, Object>{
                    'Metadata' => new Map<String, Object>{
                        'label' => 'Budget Aligned',
                        'type' => 'Picklist',
                        'description' => null,
                        'valueSet' => new Map<String, Object>{
                            'restricted' => true,
                            'valueSetName' => null,
                            'valueSetDefinition' => new Map<String, Object>{ 'sorted' => false, 'value' => values }
                        }
                    }
                }));
                return res;
            }
            patchedBody = req.getBody();
            res.setStatusCode(patchStatus);
            res.setBody(patchStatus >= 300 ? '[{"message":"Insufficient access","errorCode":"INSUFFICIENT_ACCESS"}]' : '');
            return res;
        }
    }

    // A callout that throws rather than answering is what an unfinished named credential looks like
    private class FailingMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            throw new CalloutException('We could not access the credential(s).');
        }
    }

    private static ToolingMock mockTooling() {
        LeadPicklistAdmin.allowedInTest = true;
        // Nothing is on the field unless a test says so, so these never depend on the values a given org carries
        LeadPicklistAdmin.onTheFieldInTest = new Set<String>();
        ToolingMock tooling = new ToolingMock();
        Test.setMock(HttpCalloutMock.class, tooling);
        return tooling;
    }

    private static LeadPicklistAdmin.NewValue row(String label, String valueName) {
        LeadPicklistAdmin.NewValue one = new LeadPicklistAdmin.NewValue();
        one.label = label;
        one.valueName = valueName;
        return one;
    }

    // The values the field would be left with, read out of what was sent
    private static List<Object> sentValues(ToolingMock tooling) {
        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(tooling.patchedBody);
        Map<String, Object> metadata = (Map<String, Object>) body.get('Metadata');
        Map<String, Object> valueSet = (Map<String, Object>) metadata.get('valueSet');
        Map<String, Object> definition = (Map<String, Object>) valueSet.get('valueSetDefinition');
        return (List<Object>) definition.get('value');
    }

    private static Integer patchCount(ToolingMock tooling) {
        Integer patches = 0;
        for (String call : tooling.calls) {
            if (call.startsWith('PATCH')) {
                patches++;
            }
        }
        return patches;
    }

    // ---------- ADDING SEVERAL AT ONCE ----------

    @isTest
    static void addsEveryRowInOneWrite() {
        ToolingMock tooling = mockTooling();

        Test.startTest();
        LeadPicklistAdmin.BulkResult answer = LeadPicklistAdmin.addValues(FIELD, new List<LeadPicklistAdmin.NewValue>{
            row('Stretch Budget', 'Stretch Budget'),
            row('Cash Buyer', 'Cash_Buyer'),
            row('Mortgage Buyer', 'Mortgage_Buyer')
        });
        Test.stopTest();

        System.assertEquals(3, answer.addedCount, answer.message);
        System.assertEquals(1, patchCount(tooling), 'The whole set goes in one write: ' + tooling.calls);
        System.assertEquals(5, sentValues(tooling).size(), 'The two it had, plus the three new ones');
        for (LeadPicklistAdmin.RowOutcome outcome : answer.rows) {
            System.assertEquals(true, outcome.added, outcome.valueName + ': ' + outcome.problem);
        }
    }

    // A spare empty row must never stop a save
    @isTest
    static void ignoresARowNobodyFilledIn() {
        ToolingMock tooling = mockTooling();

        Test.startTest();
        LeadPicklistAdmin.BulkResult answer = LeadPicklistAdmin.addValues(FIELD, new List<LeadPicklistAdmin.NewValue>{
            row('Stretch Budget', 'Stretch Budget'),
            row('', ''),
            row(null, null)
        });
        Test.stopTest();

        System.assertEquals(1, answer.addedCount, answer.message);
        System.assertEquals(1, answer.rows.size(), 'The empty rows are not even reported on');
    }

    @isTest
    static void keepsTheValuesTheFieldAlreadyHad() {
        ToolingMock tooling = mockTooling();

        Test.startTest();
        LeadPicklistAdmin.addValues(FIELD, new List<LeadPicklistAdmin.NewValue>{ row('Stretch Budget', 'Stretch Budget') });
        Test.stopTest();

        List<Object> sent = sentValues(tooling);
        System.assertEquals('Below Project Budget', ((Map<String, Object>) sent[0]).get('valueName'));
        System.assertEquals('Luxury Buyer', ((Map<String, Object>) sent[1]).get('valueName'));
        Map<String, Object> added = (Map<String, Object>) sent[2];
        System.assertEquals('Stretch Budget', added.get('valueName'));
        System.assertEquals(true, added.get('isActive'));
    }

    // The Tooling API refuses a body carrying nulls, so every empty property is dropped first
    @isTest
    static void sendsNothingThatIsNull() {
        ToolingMock tooling = mockTooling();

        Test.startTest();
        LeadPicklistAdmin.addValues(FIELD, new List<LeadPicklistAdmin.NewValue>{ row('Stretch Budget', 'Stretch Budget') });
        Test.stopTest();

        System.assert(!tooling.patchedBody.contains('null'), 'No null reached the API: ' + tooling.patchedBody);
        Map<String, Object> switchedOff = (Map<String, Object>) sentValues(tooling)[1];
        System.assertEquals(false, switchedOff.get('isActive'), 'A value that was off stays off');
        System.assertEquals(false, ((Map<String, Object>) sentValues(tooling)[0]).containsKey('isActive'),
            'A value that was on had a null isActive, which is dropped - that still means on');
    }

    // ---------- DUPLICATES ----------

    @isTest
    static void refusesAValueTheFieldAlreadyShowsWithoutCallingOut() {
        ToolingMock tooling = mockTooling();
        LeadPicklistAdmin.onTheFieldInTest = new Set<String>{ 'below project budget' };

        Test.startTest();
        LeadPicklistAdmin.BulkResult answer = LeadPicklistAdmin.addValues(FIELD,
            new List<LeadPicklistAdmin.NewValue>{ row('Below Project Budget', 'Below Project Budget') });
        Test.stopTest();

        System.assertEquals(0, answer.addedCount);
        System.assertEquals(LeadPicklistAdmin.ALREADY_ON_FIELD, answer.rows[0].problem);
        System.assertEquals(0, tooling.calls.size(), 'Nothing was sent anywhere: ' + tooling.calls);
    }

    // The same text with different capitals is still the same value
    @isTest
    static void refusesADuplicateWhateverTheCapitals() {
        mockTooling();
        LeadPicklistAdmin.onTheFieldInTest = new Set<String>{ 'below project budget' };

        Test.startTest();
        LeadPicklistAdmin.BulkResult answer = LeadPicklistAdmin.addValues(FIELD,
            new List<LeadPicklistAdmin.NewValue>{ row('BELOW project BUDGET', 'something_else') });
        Test.stopTest();

        System.assertEquals(0, answer.addedCount, 'A duplicate label is refused even when the API name differs');
        System.assertEquals(LeadPicklistAdmin.ALREADY_ON_FIELD, answer.rows[0].problem);
    }

    // Two rows of the same thing: the first goes in, the second is marked
    @isTest
    static void refusesTheSameValueTypedIntoTwoRows() {
        ToolingMock tooling = mockTooling();

        Test.startTest();
        LeadPicklistAdmin.BulkResult answer = LeadPicklistAdmin.addValues(FIELD, new List<LeadPicklistAdmin.NewValue>{
            row('Stretch Budget', 'Stretch Budget'),
            row('Stretch Budget', 'Stretch Budget')
        });
        Test.stopTest();

        System.assertEquals(1, answer.addedCount, answer.message);
        System.assertEquals(true, answer.rows[0].added);
        System.assertEquals(LeadPicklistAdmin.TWICE_IN_LIST, answer.rows[1].problem);
        System.assertEquals(3, sentValues(tooling).size(), 'Only one of them reached the field');
    }

    @isTest
    static void writesNothingWhenEveryRowIsADuplicate() {
        ToolingMock tooling = mockTooling();
        LeadPicklistAdmin.onTheFieldInTest = new Set<String>{ 'below project budget', 'above project budget' };

        Test.startTest();
        LeadPicklistAdmin.BulkResult answer = LeadPicklistAdmin.addValues(FIELD, new List<LeadPicklistAdmin.NewValue>{
            row('Below Project Budget', 'Below Project Budget'),
            row('Above Project Budget', 'Above Project Budget')
        });
        Test.stopTest();

        System.assertEquals(0, answer.addedCount);
        System.assertEquals(LeadPicklistAdmin.ADDED_NONE, answer.message);
        System.assertEquals(0, tooling.calls.size(), 'The field was never even read');
    }

    // ---------- VALUES THAT ARE THERE BUT SWITCHED OFF ----------

    @isTest
    static void marksAValueThatIsOnTheFieldButSwitchedOff() {
        ToolingMock tooling = mockTooling();

        Test.startTest();
        LeadPicklistAdmin.BulkResult answer = LeadPicklistAdmin.addValues(FIELD,
            new List<LeadPicklistAdmin.NewValue>{ row('Luxury Buyer', 'Luxury Buyer') });
        Test.stopTest();

        System.assertEquals(0, answer.addedCount, 'Nothing is changed without being asked');
        System.assertEquals(true, answer.rows[0].canReactivate);
        System.assertEquals(LeadPicklistAdmin.SWITCHED_OFF, answer.rows[0].problem);
        System.assertEquals(new List<String>{ 'Luxury Buyer' }, answer.reactivatable);
        System.assertEquals(0, patchCount(tooling), 'The field was read but not written to');
    }

    @isTest
    static void switchesValuesBackOn() {
        ToolingMock tooling = mockTooling();

        Test.startTest();
        LeadPicklistAdmin.BulkResult answer = LeadPicklistAdmin.reactivateValues(FIELD, new List<String>{ 'Luxury Buyer' });
        Test.stopTest();

        System.assertEquals(1, answer.addedCount, answer.message);
        Map<String, Object> switchedOn = (Map<String, Object>) sentValues(tooling)[1];
        System.assertEquals('Luxury Buyer', switchedOn.get('valueName'));
        System.assertEquals(true, switchedOn.get('isActive'));
    }

    @isTest
    static void saysSoWhenTheValueToSwitchOnIsGone() {
        mockTooling();

        Test.startTest();
        LeadPicklistAdmin.BulkResult answer = LeadPicklistAdmin.reactivateValues(FIELD, new List<String>{ 'Never Existed' });
        Test.stopTest();

        System.assertEquals(0, answer.addedCount);
        System.assertEquals(LeadPicklistAdmin.NOT_THERE, answer.rows[0].problem);
    }

    // ---------- WHO AND WHAT ----------

    @isTest
    static void refusesSomebodyWithoutCustomizeApplication() {
        mockTooling();
        LeadPicklistAdmin.allowedInTest = false;
        String message;

        Test.startTest();
        try {
            LeadPicklistAdmin.addValues(FIELD, new List<LeadPicklistAdmin.NewValue>{ row('Stretch Budget', 'Stretch Budget') });
        } catch (Exception e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals(LeadPicklistAdmin.NOT_ALLOWED, message);
    }

    // The panel can only ever change the fields it scores, never another field on the lead
    @isTest
    static void refusesAFieldThatIsNotScored() {
        mockTooling();
        String message;

        Test.startTest();
        try {
            LeadPicklistAdmin.addValues('Status', new List<LeadPicklistAdmin.NewValue>{ row('Anything', 'Anything') });
        } catch (Exception e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals(LeadPicklistAdmin.UNKNOWN_FIELD, message);
    }

    @isTest
    static void marksARowMissingItsLabelOrApiName() {
        mockTooling();

        Test.startTest();
        LeadPicklistAdmin.BulkResult answer = LeadPicklistAdmin.addValues(FIELD,
            new List<LeadPicklistAdmin.NewValue>{ row('Stretch Budget', '   ') });
        Test.stopTest();

        System.assertEquals(0, answer.addedCount);
        System.assertEquals(LeadPicklistAdmin.BLANK_VALUE, answer.rows[0].problem);
    }

    @isTest
    static void asksForAtLeastOneRow() {
        mockTooling();
        String message;

        Test.startTest();
        try {
            LeadPicklistAdmin.addValues(FIELD, new List<LeadPicklistAdmin.NewValue>());
        } catch (Exception e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals(LeadPicklistAdmin.NOTHING_TO_ADD, message);
    }

    // ---------- WHEN SALESFORCE SAYS NO ----------

    @isTest
    static void passesOnWhatSalesforceRefused() {
        ToolingMock tooling = mockTooling();
        tooling.patchStatus = 403;
        String message;

        Test.startTest();
        try {
            LeadPicklistAdmin.addValues(FIELD, new List<LeadPicklistAdmin.NewValue>{ row('Stretch Budget', 'Stretch Budget') });
        } catch (Exception e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assert(message.contains('Insufficient access'), 'The real reason is shown: ' + message);
    }

    @isTest
    static void saysSoWhenTheFieldCannotBeFound() {
        ToolingMock tooling = mockTooling();
        tooling.fieldFound = false;
        String message;

        Test.startTest();
        try {
            LeadPicklistAdmin.addValues(FIELD, new List<LeadPicklistAdmin.NewValue>{ row('Stretch Budget', 'Stretch Budget') });
        } catch (Exception e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertEquals(LeadPicklistAdmin.FIELD_NOT_FOUND, message);
    }

    @isTest
    static void saysSoWhenTheCredentialIsNotSetUpYet() {
        mockTooling();
        Test.setMock(HttpCalloutMock.class, new FailingMock());
        String message;

        Test.startTest();
        try {
            LeadPicklistAdmin.addValues(FIELD, new List<LeadPicklistAdmin.NewValue>{ row('Stretch Budget', 'Stretch Budget') });
        } catch (Exception e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assert(message.contains('JKP Org API'), 'It points at the thing to fix: ' + message);
    }

    @isTest
    static void saysWhetherThePersonMayAddValues() {
        LeadPicklistAdmin.allowedInTest = true;
        System.assertEquals(true, LeadPicklistAdmin.canAddValues());
        LeadPicklistAdmin.allowedInTest = false;
        System.assertEquals(false, LeadPicklistAdmin.canAddValues());
    }
}