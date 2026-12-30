/**
 * My Accounts and My Documents on the customer portal, made dynamic from the mobile app's API_MyAccountsDetails and
 * API_DocumentDetails: the figures of the customer's own booking, the payables per SAP charge type, the Account
 * Summary PDF, the document folders and files of their bookings, and file addresses only for their own files.
 */
@IsTest
private class CustomerPortalMyAccountsDocumentsTest {

    private static final String DOMAIN = '@my-accounts-docs-test.example.com';
    private static final String CUSTOMER_ALIAS = 'cpmacc';

    @TestSetup
    static void createCustomerWithABooking() {
        UserRole role = new UserRole(Name = 'My Accounts Test Owner');
        User owner = newUser([SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1].Id, 'cpmaown', 'Owner');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert role;
            owner.UserRoleId = role.Id;
            insert owner;
        }
        Id customerProfileId = [SELECT Id FROM Profile WHERE Name = 'Customer Community Plus User Cloned' LIMIT 1].Id;
        Id customerType = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Customer').getRecordTypeId();
        System.runAs(owner) {
            Account buyer = new Account(Name = 'My Accounts Buyer', RecordTypeId = customerType);
            Account someoneElse = new Account(Name = 'Another Buyer', RecordTypeId = customerType);
            insert new List<Account>{ buyer, someoneElse };
            Contact contact = new Contact(FirstName = 'Ava', LastName = 'Buyer', Email = 'ava' + DOMAIN, AccountId = buyer.Id);
            insert contact;
            User customer = newUser(customerProfileId, CUSTOMER_ALIAS, 'Buyer');
            customer.ContactId = contact.Id;
            insert customer;

            Project__c project = new Project__c(Name = 'My Accounts Project', Email__c = 'project' + DOMAIN,
                Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
            insert project;
            Block__c block = new Block__c(Name = 'Tower B', Project__c = project.Id);
            insert block;
            Floor__c floor = new Floor__c(Floor_No__c = 3, Block__c = block.Id, Project__c = project.Id);
            insert floor;
            Unit__c unit = new Unit__c(Unit_Name_Code__c = 'B303AC1', Floor__c = floor.Id);
            Unit__c otherUnit = new Unit__c(Unit_Name_Code__c = 'B304AC1', Floor__c = floor.Id);
            insert new List<Unit__c>{ unit, otherUnit };

            Opportunity booking = new Opportunity(Name = 'My Accounts Booking', AccountId = buyer.Id, Unit__c = unit.Id,
                StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3),
                Total_Amount_Including_Tax__c = 1000000,
                SPA_Signed_Date__c = Date.newInstance(2026, 5, 20));
            Opportunity notTheirs = new Opportunity(Name = 'Another Booking', AccountId = someoneElse.Id,
                Unit__c = otherUnit.Id, StageName = 'Offer Letter and Deposit Collection',
                CloseDate = Date.today().addMonths(3));
            insert new List<Opportunity>{ booking, notTheirs };

            // Utility: 10,500 invoiced (DR) and 5,250 paid (DZ); the reversed bill does not count
            insert new List<SAP_Receipt__c>{
                receipt(booking, buyer, 'DR', 'UTILITY', 10500, Date.newInstance(2026, 5, 24), false),
                receipt(booking, buyer, 'DZ', 'UTILITY', 5250, Date.newInstance(2026, 6, 25), false),
                receipt(booking, buyer, 'DR', 'UTILITY', 99999, Date.newInstance(2026, 6, 1), true)
            };

            Document__c myDocuments = new Document__c(Name = 'My Documents', Opportunity__c = booking.Id);
            Document__c homeLoan = new Document__c(Name = 'Home Loan', Opportunity__c = booking.Id);
            Document__c otherFolder = new Document__c(Name = 'My Documents', Opportunity__c = notTheirs.Id);
            insert new List<Document__c>{ myDocuments, homeLoan, otherFolder };
            insert new List<Sub_Document__c>{
                new Sub_Document__c(Name = 'Sale Deed.pdf', Document__c = myDocuments.Id, Item_Id__c = 'ITEM-PDF'),
                new Sub_Document__c(Name = 'Site photo.png', Document__c = myDocuments.Id, Item_Id__c = 'ITEM-PNG'),
                new Sub_Document__c(Name = 'Not yours.pdf', Document__c = otherFolder.Id, Item_Id__c = 'ITEM-OTHER')
            };
        }
    }

    private static SAP_Receipt__c receipt(Opportunity booking, Account customer, String documentType,
            String transactionType, Decimal amount, Date documentDate, Boolean reversed) {
        return new SAP_Receipt__c(Opportunity__c = booking.Id, Customer__c = customer.Id,
            Document_Type__c = documentType, Transaction_Type__c = transactionType, Amount__c = amount,
            Document_Date__c = documentDate, Transaction_Date__c = documentDate, Reversed__c = reversed);
    }

    private static User newUser(Id profileId, String alias, String lastName) {
        return new User(ProfileId = profileId, LastName = lastName, Alias = alias, Email = alias + DOMAIN,
            Username = alias + '.' + UserInfo.getOrganizationId() + DOMAIN, TimeZoneSidKey = 'Asia/Colombo',
            LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
    }

    private static User customer() {
        return [SELECT Id FROM User WHERE Alias = :CUSTOMER_ALIAS AND Email = :CUSTOMER_ALIAS + DOMAIN LIMIT 1];
    }

    private static Id unitId(String code) {
        return [SELECT Id FROM Unit__c WHERE Unit_Name_Code__c = :code LIMIT 1].Id;
    }

    private static Id fileId(String name) {
        return [SELECT Id FROM Sub_Document__c WHERE Name = :name LIMIT 1].Id;
    }

    @IsTest
    static void accountDetailsShowTheFiguresOfTheirBooking() {
        CustomerPortalController.MyAccountDetails details;
        System.runAs(customer()) {
            details = CustomerPortalController.getMyAccountDetails(unitId('B303AC1'));
        }

        Assert.areEqual('My Accounts Project', details.projectName);
        Assert.areEqual('B303AC1', details.unitNumber);
        String currencyCode = [SELECT CurrencyIsoCode FROM Opportunity WHERE Name = 'My Accounts Booking'].CurrencyIsoCode;
        Assert.areEqual(currencyCode + ' 1,000,000', details.accountSummary.purchasedPrice);
        Assert.areEqual(currencyCode + ' 0', details.accountSummary.customisationCharges);
        Assert.areEqual('0.00%', details.accountSummary.percentagePaid, 'Nothing billed yet.');
    }

    @IsTest
    static void payablesAddUpTheReceiptsOfEachTypeAsTheAppDoes() {
        CustomerPortalController.MyAccountDetails details;
        System.runAs(customer()) {
            details = CustomerPortalController.getMyAccountDetails(unitId('B303AC1'));
        }

        Assert.areEqual(1, details.payables.size(), 'One line per SAP transaction type: ' + JSON.serialize(details.payables));
        CustomerPortalController.PayableItem utility = details.payables[0];
        Assert.areEqual('UTILITY', utility.type);
        Assert.isTrue(utility.amount.endsWith(' 15,750'), 'The non-reversed receipts added up: ' + utility.amount);
        Assert.isTrue(utility.totalInvoiced.endsWith(' 15,750 , 20/05/2026'), 'Dated the SPA signing: ' + utility.totalInvoiced);
        Assert.isTrue(utility.totalPaid.endsWith(' 15,750 , 25/06/2026'), 'Dated the latest receipt: ' + utility.totalPaid);
    }

    @IsTest
    static void theScreenShowsWhatTheMobileAppShows() {
        Opportunity booking = [SELECT Id, AccountId FROM Opportunity WHERE Name = 'My Accounts Booking'];
        Account buyer = new Account(Id = booking.AccountId);
        insert new Payment_Schedule__c(Opportunity__c = booking.Id, Name = 'Booking Amount', Installment_Sequence__c = 1,
            Agreement_Value__c = 100000, Tax_Amount__c = 0, Other_Charges__c = 0, Other_Tax_Amount__c = 0,
            Demand_Letter_Sent__c = true);
        insert new List<SAP_Receipt__c>{
            receipt(booking, buyer, 'DR', 'DEPOSIT', 100000, Date.newInstance(2026, 6, 1), false),
            receipt(booking, buyer, 'DZ', 'DEPOSIT', 100000, Date.newInstance(2026, 6, 10), false),
            receipt(booking, buyer, 'DZ', 'CUSTOMIZ', 5000, Date.newInstance(2026, 7, 1), false)
        };

        CustomerPortalController.MyAccountDetails details;
        RestContext.request = new RestRequest();
        RestContext.request.params.put('unitId', String.valueOf(unitId('B303AC1')));
        RestContext.response = new RestResponse();
        System.runAs(customer()) {
            details = CustomerPortalController.getMyAccountDetails(unitId('B303AC1'));
            API_MyAccountsDetails.getMyAccounts();
        }
        Assert.areEqual(200, RestContext.response.statusCode, RestContext.response.responseBody.toString());
        Map<String, Object> data = (Map<String, Object>) ((Map<String, Object>) JSON.deserializeUntyped(
            RestContext.response.responseBody.toString())).get('data');

        // My Account: every figure as the app writes it (the app's percentage reads "x.xx %")
        Map<String, Object> app = (Map<String, Object>) data.get('myAccount');
        Map<String, String> figures = new Map<String, String>();
        for (Object entry : (List<Object>) app.get('figures')) {
            Map<String, Object> figure = (Map<String, Object>) entry;
            figures.put((String) figure.get('key'), (String) figure.get('formatted'));
        }
        CustomerPortalController.AccountSummary summary = details.accountSummary;
        Assert.areEqual((String) ((Map<String, Object>) app.get('purchasePrice')).get('formatted'), summary.purchasedPrice, 'Purchased Price');
        Assert.areEqual(figures.get('total_value_billed'), summary.totalValueBilled, 'Total Value Billed');
        Assert.areEqual(figures.get('total_amount_paid'), summary.totalAmountPaid, 'Total Amount Paid');
        Assert.areEqual(figures.get('total_amount_due'), summary.totalAmountDue, 'Total Amount Due');
        Assert.areEqual(figures.get('percentage_paid').remove(' '), summary.percentagePaid, 'Percentage Paid');
        Assert.areEqual(figures.get('customization_amount'), summary.customisationCharges, 'Customisation Charges');
        Assert.areEqual(figures.get('total_interest_accumulated'), summary.totalInterestAccumulated, 'Total Interest Accumulated');
        Assert.areEqual((String) ((Map<String, Object>) app.get('totalPayable')).get('formatted'), summary.totalPayable, 'Total Payable');

        // My Payables: the same lines, sums and dates
        List<Object> appPayables = (List<Object>) data.get('myPayables');
        Assert.areEqual(appPayables.size(), details.payables.size(), JSON.serialize(details.payables));
        for (Integer at = 0; at < appPayables.size(); at++) {
            Map<String, Object> line = (Map<String, Object>) appPayables[at];
            Map<String, Object> breakdown = (Map<String, Object>) line.get('breakdown');
            CustomerPortalController.PayableItem shown = details.payables[at];
            Assert.areEqual((String) line.get('label'), shown.type);
            Assert.areEqual((String) line.get('formatted'), shown.amount, shown.type);
            Assert.areEqual(asShown((Map<String, Object>) breakdown.get('totalInvoiced')), shown.totalInvoiced, shown.type + ' invoiced');
            Assert.areEqual(asShown((Map<String, Object>) breakdown.get('totalPaid')), shown.totalPaid, shown.type + ' paid');
        }
        Assert.areEqual(3, details.payables.size(), 'Customize, Deposit and Utility');
        Assert.isTrue(details.payables[1].amount.endsWith(' 200,000'), 'The app adds the bill and the payment: ' + details.payables[1].amount);
    }

    // The app's breakdown entry as the portal writes it: "LKR 10,500 , 24/05/2026"
    private static String asShown(Map<String, Object> entry) {
        String amount = (String) entry.get('formatted');
        String onDate = (String) entry.get('formattedDate');
        return String.isBlank(onDate) ? amount : amount + ' , ' + onDate;
    }

    @IsTest
    static void theMobileAppGetsItsPayables() {
        RestContext.request = new RestRequest();
        RestContext.request.params.put('unitId', String.valueOf(unitId('B303AC1')));
        RestContext.response = new RestResponse();
        System.runAs(customer()) {
            API_MyAccountsDetails.getMyAccounts();
        }

        Assert.areEqual(200, RestContext.response.statusCode, RestContext.response.responseBody.toString());
        Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(RestContext.response.responseBody.toString());
        List<Object> payables = (List<Object>) ((Map<String, Object>) body.get('data')).get('myPayables');
        Assert.areEqual(1, payables.size(), 'One line per SAP transaction type.');
        Map<String, Object> utility = (Map<String, Object>) payables[0];
        Map<String, Object> breakdown = (Map<String, Object>) utility.get('breakdown');
        Assert.isTrue(number(utility.get('amount')) == 15750, 'The receipts added up: ' + utility.get('amount'));
        Assert.isTrue(number(((Map<String, Object>) breakdown.get('totalInvoiced')).get('amount')) == 15750, 'totalInvoiced: ' + breakdown.get('totalInvoiced'));
        Assert.areEqual('20/05/2026', ((Map<String, Object>) breakdown.get('totalInvoiced')).get('formattedDate'));
        Assert.isTrue(number(((Map<String, Object>) breakdown.get('totalPaid')).get('amount')) == 15750, 'totalPaid: ' + breakdown.get('totalPaid'));
        Assert.areEqual('25/06/2026', ((Map<String, Object>) breakdown.get('totalPaid')).get('formattedDate'));
        Assert.isFalse(breakdown.containsKey('totalDue'), 'The app sends no Total Due.');
    }

    // A JSON number comes back as an Integer or a Decimal
    private static Decimal number(Object value) {
        return value == null ? null : Decimal.valueOf(String.valueOf(value));
    }

    @IsTest
    static void theAccountSummaryOfAUnitHoldsOnlyThatUnitsPayments() {
        Opportunity booking = [SELECT Id, AccountId, Unit__r.Floor__c FROM Opportunity WHERE Name = 'My Accounts Booking'];
        Unit__c secondUnit = new Unit__c(Unit_Name_Code__c = 'B305AC1', Floor__c = booking.Unit__r.Floor__c);
        insert secondUnit;
        Opportunity secondBooking = new Opportunity(Name = 'My Accounts Second Booking', AccountId = booking.AccountId,
            Unit__c = secondUnit.Id, StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3));
        insert secondBooking;
        Account buyer = new Account(Id = booking.AccountId);
        insert new List<SAP_Receipt__c>{
            receipt(booking, buyer, 'DZ', 'CUSTOMIZ', 1000, Date.newInstance(2026, 7, 1), false),
            receipt(secondBooking, buyer, 'DZ', 'CUSTOMIZ', 4000, Date.newInstance(2026, 7, 2), false)
        };

        AccountSummaryPdfController statement;
        System.runAs(customer()) {
            PageReference page = Page.AccountSummaryPdf;
            page.getParameters().put('opportunityId', String.valueOf(booking.Id));
            Test.setCurrentPage(page);
            statement = new AccountSummaryPdfController();
        }

        Assert.isTrue(statement.hasData, 'The statement is made for the customer\'s own booking.');
        Assert.areEqual('(1,000.00)', statement.customizationReceived, 'The other unit\'s payment is not on this unit\'s statement.');
    }

    @IsTest
    static void accountSummaryPdfIsMadeForTheirUnit() {
        CustomerPortalController.AccountSummaryFile file;
        System.runAs(customer()) {
            file = CustomerPortalController.getMyAccountSummaryPdf(unitId('B303AC1'));
        }

        Assert.areEqual('Account Summary - B303AC1.pdf', file.fileName);
        Assert.areEqual('Test PDF', EncodingUtil.base64Decode(file.base64Data).toString());
    }

    @IsTest
    static void aUnitThatIsNotTheirsIsRefused() {
        Id otherUnit = unitId('B304AC1');
        Integer refused = 0;
        System.runAs(customer()) {
            try {
                CustomerPortalController.getMyAccountDetails(otherUnit);
            } catch (AuraHandledException e) {
                refused++;
            }
            try {
                CustomerPortalController.getMyAccountSummaryPdf(otherUnit);
            } catch (AuraHandledException e) {
                refused++;
            }
            try {
                CustomerPortalController.getMyAccountDetails('not-an-id');
            } catch (AuraHandledException e) {
                refused++;
            }
        }
        Assert.areEqual(3, refused);
    }

    @IsTest
    static void documentsListTheFoldersAndFilesOfTheirBookings() {
        CustomerPortalController.MyDocumentsPageData data;
        System.runAs(customer()) {
            data = CustomerPortalController.getMyDocumentsPageData();
        }

        Assert.areEqual(1, data.projects.size(), 'One card per unit of theirs.');
        CustomerPortalController.DocumentProject card = data.projects[0];
        Assert.areEqual(String.valueOf(unitId('B303AC1')), card.id);
        Assert.areEqual('My Accounts Project', card.name);
        Assert.isTrue(card.address.startsWith('B303AC1'), card.address);

        Assert.areEqual(2, card.documentCategories.size());
        Assert.areEqual('myDocuments', card.documentCategories[0].key, 'My Documents comes first.');
        Assert.areEqual('homeLoan', card.documentCategories[1].key);
        Assert.areEqual(0, card.documentCategories[1].documents.size(), 'An empty folder still gets its tab.');

        CustomerPortalController.DocumentWrapper deed = card.documentCategories[0].documents[0];
        Assert.areEqual('Sale Deed', deed.name);
        Assert.areEqual('Sale Deed.pdf', deed.fileName);
        Assert.areEqual('pdf', deed.fileType);
        Assert.isNull(deed.documentUrl, 'Addresses are asked for on the click.');
    }

    // My Documents kept once on the customer's account joins the My Documents tab of their bookings, and opens for them
    // only
    @IsTest
    static void theCustomersOwnMyDocumentsShowsWithTheirBookingsFolders() {
        Id buyerId = [SELECT Id FROM Account WHERE Name = 'My Accounts Buyer' LIMIT 1].Id;
        Id otherId = [SELECT Id FROM Account WHERE Name = 'Another Buyer' LIMIT 1].Id;
        Document__c mine = new Document__c(Name = 'My Documents', Account__c = buyerId);
        Document__c theirs = new Document__c(Name = 'My Documents', Account__c = otherId);
        insert new List<Document__c>{ mine, theirs };
        insert new List<Sub_Document__c>{
            new Sub_Document__c(Name = 'Passport.pdf', Document__c = mine.Id, Item_Id__c = 'ITEM-PASSPORT'),
            new Sub_Document__c(Name = 'Their passport.pdf', Document__c = theirs.Id, Item_Id__c = 'ITEM-THEIRS')
        };
        SharePointLinks.testUrlByItemId = new Map<String, String>{
            'ITEM-PASSPORT' => 'https://files.example.com/passport.pdf',
            'ITEM-THEIRS' => 'https://files.example.com/theirs.pdf'
        };

        Id passport = fileId('Passport.pdf');
        Id notYours = fileId('Their passport.pdf');
        CustomerPortalController.MyDocumentsPageData data;
        String link;
        Boolean refused = false;
        System.runAs(customer()) {
            data = CustomerPortalController.getMyDocumentsPageData();
            link = CustomerPortalController.getMyDocumentLink(passport, 'download');
            try {
                CustomerPortalController.getMyDocumentLink(notYours, 'download');
            } catch (AuraHandledException e) {
                refused = true;
            }
        }

        CustomerPortalController.DocumentCategory myDocuments = data.projects[0].documentCategories[0];
        Assert.areEqual('myDocuments', myDocuments.key);
        Set<String> names = new Set<String>();
        for (CustomerPortalController.DocumentWrapper doc : myDocuments.documents) {
            names.add(doc.fileName);
        }
        Assert.areEqual(new Set<String>{ 'Passport.pdf', 'Sale Deed.pdf', 'Site photo.png' }, names,
            'One tab: the customer\'s own file and the booking\'s.');
        Assert.areEqual(2, data.projects[0].documentCategories.size(), 'No second My Documents tab.');
        Assert.areEqual('https://files.example.com/passport.pdf', link);
        Assert.isTrue(refused, 'Another customer\'s own file is never answered.');
    }

    @IsTest
    static void aDocumentOpensOnlyForItsOwner() {
        SharePointLinks.testUrlByItemId = new Map<String, String>{
            'ITEM-PDF' => 'https://files.example.com/deed.pdf',
            'ITEM-PNG' => 'https://files.example.com/photo.png',
            'ITEM-OTHER' => 'https://files.example.com/other.pdf'
        };
        SharePointLinks.testViewUrlByItemId = new Map<String, String>{
            'ITEM-PDF' => 'https://viewer.example.com/deed'
        };
        Id deed = fileId('Sale Deed.pdf');
        Id photo = fileId('Site photo.png');
        Id notYours = fileId('Not yours.pdf');

        String preview, download, picture;
        Boolean refused = false;
        System.runAs(customer()) {
            preview = CustomerPortalController.getMyDocumentLink(deed, 'preview');
            download = CustomerPortalController.getMyDocumentLink(deed, 'download');
            picture = CustomerPortalController.getMyDocumentLink(photo, 'preview');
            try {
                CustomerPortalController.getMyDocumentLink(notYours, 'download');
            } catch (AuraHandledException e) {
                refused = true;
            }
        }

        Assert.areEqual('https://viewer.example.com/deed', preview, 'A PDF previews in SharePoint\'s viewer.');
        Assert.areEqual('https://files.example.com/deed.pdf', download);
        Assert.areEqual('https://files.example.com/photo.png', picture, 'A picture is shown from the file itself.');
        Assert.isTrue(refused, 'Another customer\'s file is never answered.');
    }

    @IsTest
    static void supportOffersOnlyTheCustomerIssuesAndTakesATypedUnitNumber() {
        Id projectId = [SELECT Id FROM Project__c WHERE Name = 'My Accounts Project'].Id;
        CustomerPortalController.SupportPageData page;
        CustomerPortalController.SupportActionResponse raised;
        String refusedType, refusedUnit;
        System.runAs(customer()) {
            page = CustomerPortalController.getSupportPageData();
            // typed as a customer might: lower case, a stray space; no "Others", so the subject is made up
            raised = CustomerPortalController.createServiceRequest('Deed of Assignment', projectId, ' b303 ac1 ', '',
                'Please start the transfer of my unit.', null, null, null, null);
            try {
                CustomerPortalController.createServiceRequest('Sale Order Cancellation', projectId, 'B303AC1', '',
                    'Cancel please.', null, null, null, null);
            } catch (AuraHandledException e) {
                refusedType = e.getMessage();
            }
            try {
                CustomerPortalController.createServiceRequest('Deed of Assignment', projectId, 'B304AC1', '',
                    'Not my unit.', null, null, null, null);
            } catch (AuraHandledException e) {
                refusedUnit = e.getMessage();
            }
        }

        Set<String> offered = new Set<String>();
        for (CustomerPortalController.SupportIssueOption option : page.issueOptions) {
            offered.add(option.value);
        }
        Assert.isFalse(offered.contains('Deed of Cancellation'), 'Raised by the team, not offered to customers.');
        Assert.isFalse(offered.contains('Sale Order Cancellation'), 'Raised by the team, not offered to customers.');
        Assert.isTrue(offered.contains('Deed of Assignment'));

        Assert.isTrue(raised.success);
        Case ticket = [SELECT Subject, Type, Unit__r.Unit_Name_Code__c FROM Case WHERE Type = 'Deed of Assignment' LIMIT 1];
        Assert.areEqual('B303AC1', ticket.Unit__r.Unit_Name_Code__c);
        Assert.areEqual('Deed of Assignment - B303AC1', ticket.Subject, 'No "Others": the subject is the issue and the unit.');
        Assert.areEqual('Please choose one of the issues listed.', refusedType);
        Assert.isTrue(refusedUnit.contains('B303AC1'), 'The refusal lists the customer\'s own units: ' + refusedUnit);
    }
}