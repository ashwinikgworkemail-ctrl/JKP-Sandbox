/**
 * Construction Status on the customer portal shows what the mobile app shows (API_ConstructionStatus and
 * API_ConstructionStatusDetails as changed on 2026-12-23): one card per unit the customer has booked, only in
 * projects that have an update, each with the unit's own Construction Progress.
 */
@IsTest
private class CustomerPortalConstructionStatusTest {

    private static final String DOMAIN = '@construction-status-test.example.com';
    private static final String CUSTOMER_ALIAS = 'cpcons';

    // Creating a project update queues its SharePoint folder; nothing may reach SharePoint from a test
    private class NoSharePoint implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(200);
            response.setBody('{}');
            return response;
        }
    }

    private static User newUser(Id profileId, String alias, String lastName) {
        return new User(ProfileId = profileId, LastName = lastName, Alias = alias, Email = alias + DOMAIN,
            Username = alias + '.' + UserInfo.getOrganizationId() + DOMAIN, TimeZoneSidKey = 'Asia/Colombo',
            LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
    }

    /**
     * Alpha Heights (has an update): the customer's A-102 (54.5%) and A-101 (blank), and someone else's A-103.
     * Zen Towers (no update yet): the customer's Z-1.
     */
    private static User customerWithUnits() {
        Test.setMock(HttpCalloutMock.class, new NoSharePoint());
        UserRole role = new UserRole(Name = 'Construction Status Test Owner');
        User owner = newUser([SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1].Id, 'cpcsown', 'Owner');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert role;
            owner.UserRoleId = role.Id;
            insert owner;
        }
        Id customerProfileId = [SELECT Id FROM Profile WHERE Name = 'Customer Community Plus User Cloned' LIMIT 1].Id;
        Id customerType = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Customer').getRecordTypeId();
        User customer = newUser(customerProfileId, CUSTOMER_ALIAS, 'Buyer');
        System.runAs(owner) {
            Account buyer = new Account(Name = 'Construction Buyer', RecordTypeId = customerType);
            Account someoneElse = new Account(Name = 'Another Construction Buyer', RecordTypeId = customerType);
            insert new List<Account>{ buyer, someoneElse };
            Contact contact = new Contact(FirstName = 'Ava', LastName = 'Buyer', Email = 'ava' + DOMAIN, AccountId = buyer.Id);
            insert contact;
            customer.ContactId = contact.Id;
            insert customer;

            Project__c alpha = new Project__c(Name = 'Alpha Heights', Email__c = 'alpha' + DOMAIN,
                Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612, Completion_Percentage__c = 90);
            Project__c zen = new Project__c(Name = 'Zen Towers', Email__c = 'zen' + DOMAIN,
                Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612, Completion_Percentage__c = 10);
            insert new List<Project__c>{ alpha, zen };
            Block__c alphaBlock = new Block__c(Name = 'Tower A', Block_Code__c = 'CPCS-TA', Project__c = alpha.Id);
            Block__c zenBlock = new Block__c(Name = 'Tower Z', Block_Code__c = 'CPCS-TZ', Project__c = zen.Id);
            insert new List<Block__c>{ alphaBlock, zenBlock };
            Floor__c alphaFloor = new Floor__c(Floor_No__c = 1, Block__c = alphaBlock.Id, Project__c = alpha.Id);
            Floor__c zenFloor = new Floor__c(Floor_No__c = 1, Block__c = zenBlock.Id, Project__c = zen.Id);
            insert new List<Floor__c>{ alphaFloor, zenFloor };
            Unit__c a102 = new Unit__c(Unit_Name_Code__c = 'CPCS-A102', Floor__c = alphaFloor.Id, Construction_Progress__c = 54.5);
            Unit__c a101 = new Unit__c(Unit_Name_Code__c = 'CPCS-A101', Floor__c = alphaFloor.Id);
            Unit__c a103 = new Unit__c(Unit_Name_Code__c = 'CPCS-A103', Floor__c = alphaFloor.Id, Construction_Progress__c = 70);
            Unit__c z1 = new Unit__c(Unit_Name_Code__c = 'CPCS-Z1', Floor__c = zenFloor.Id, Construction_Progress__c = 20);
            insert new List<Unit__c>{ a102, a101, a103, z1 };

            List<Opportunity> bookings = new List<Opportunity>();
            for (Unit__c unit : new List<Unit__c>{ a102, a101, z1 }) {
                bookings.add(new Opportunity(Name = 'Booking ' + unit.Unit_Name_Code__c, AccountId = buyer.Id,
                    Unit__c = unit.Id, StageName = 'Offer Letter and Deposit Collection',
                    CloseDate = Date.today().addMonths(3)));
            }
            bookings.add(new Opportunity(Name = 'Booking A-103', AccountId = someoneElse.Id, Unit__c = a103.Id,
                StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3)));
            insert bookings;

            Project_Updates__c november = new Project_Updates__c(Name__c = 'November 2026 Updates', Project__c = alpha.Id);
            Project_Updates__c december = new Project_Updates__c(Name__c = 'December 2026 Updates', Project__c = alpha.Id);
            insert new List<Project_Updates__c>{ november, december };
            // Created a month apart, so newest-first has something to go by
            Test.setCreatedDate(november.Id, Datetime.now().addMonths(-1));
        }
        return customer;
    }

    @IsTest
    static void oneCardPerUnitWithTheUnitsOwnProgress() {
        User customer = customerWithUnits();
        CustomerPortalController.ConstructionStatusPageData page;
        System.runAs(customer) {
            page = CustomerPortalController.getConstructionStatus();
        }

        Assert.areEqual(2, page.projects.size(),
            'One card per unit of theirs in a project with an update: A-101 and A-102, not Zen Towers or A-103.');
        Assert.areEqual('CPCS-A101', page.projects[0].unitNumber, 'Units are in order within the project.');
        Assert.areEqual('CPCS-A102', page.projects[1].unitNumber);
        Assert.areEqual('Alpha Heights', page.projects[1].name);
        Assert.areEqual('CPCS-TA', page.projects[1].block, 'The unit\'s block, as the app shows it.');
        Assert.areEqual(54.5, page.projects[1].progress, 'The unit\'s own progress, not the project\'s 90%.');
        Assert.isNull(page.projects[0].progress, 'A unit with no progress filled in has none.');
        Assert.areEqual([SELECT Id FROM Unit__c WHERE Unit_Name_Code__c = 'CPCS-A102'].Id, page.projects[1].id,
            'The card is the unit, as the app\'s property id is.');
        Assert.areEqual(2, page.projects[1].updates.size(), 'Each card carries its project\'s updates.');
        Assert.areEqual('December 2026 Updates', page.projects[1].updates[0].monthLabel, 'Newest update first.');
    }

    @IsTest
    static void thePortalShowsWhatTheMobileAppShows() {
        User customer = customerWithUnits();
        CustomerPortalController.ConstructionStatusPageData page;
        Map<String, Object> listBody;
        Map<Id, Map<String, Object>> detailsByUnit = new Map<Id, Map<String, Object>>();
        System.runAs(customer) {
            page = CustomerPortalController.getConstructionStatus();

            RestContext.request = new RestRequest();
            RestContext.response = new RestResponse();
            API_ConstructionStatus.getConstructionStatus();
            Assert.areEqual(200, RestContext.response.statusCode, RestContext.response.responseBody.toString());
            listBody = (Map<String, Object>) JSON.deserializeUntyped(RestContext.response.responseBody.toString());

            for (CustomerPortalController.ConstructionProject card : page.projects) {
                RestContext.request = new RestRequest();
                RestContext.request.params.put('propertyId', card.id);
                RestContext.response = new RestResponse();
                API_ConstructionStatusDetails.getConstructionStatusDetails();
                Assert.areEqual(200, RestContext.response.statusCode, RestContext.response.responseBody.toString());
                detailsByUnit.put(card.id, (Map<String, Object>) ((Map<String, Object>)
                    JSON.deserializeUntyped(RestContext.response.responseBody.toString())).get('data'));
            }
        }

        List<Object> appCards = (List<Object>) ((Map<String, Object>) listBody.get('data')).get('properties');
        Assert.areEqual(appCards.size(), page.projects.size(), 'The same number of cards as the app.');
        for (Integer i = 0; i < appCards.size(); i++) {
            Map<String, Object> app = (Map<String, Object>) appCards[i];
            CustomerPortalController.ConstructionProject portal = page.projects[i];
            Assert.areEqual(app.get('id'), portal.id, 'Card ' + i + ' is the same unit, in the same place.');
            Assert.areEqual(app.get('propertyName'), portal.name, 'Card ' + i + ' project name.');
            Assert.areEqual(app.get('unitNumber'), portal.unitNumber, 'Card ' + i + ' unit number.');
            Assert.areEqual(app.get('block'), portal.block, 'Card ' + i + ' block.');
            Assert.areEqual(asDecimal(app.get('progressPercentage')), portal.progress, 'Card ' + i + ' progress.');

            Map<String, Object> details = detailsByUnit.get(portal.id);
            Assert.areEqual(asDecimal(details.get('progressPercentage')), portal.progress,
                'Card ' + i + ' progress on the details screen.');
            Assert.areEqual(((List<Object>) details.get('updates')).size(), portal.updates.size(),
                'Card ' + i + ' has the same updates as the app\'s details screen.');
        }
    }

    private static Decimal asDecimal(Object value) {
        return value == null ? null : Decimal.valueOf(String.valueOf(value));
    }
}