/**
 * A customer's own folders ("My Documents") are kept once on their account: made in the account's SharePoint folder,
 * shown on the account and on every booking, never made twice, and moved there from the bookings of customers set up
 * before (SharePointAccountDocumentsMove).
 */
@IsTest
private class SharePointAccountDocumentsMoveTest {

    private static final String LIBRARY = 'callout:SharePoint_Graph/v1.0/drives/DRIVE-1';
    private static final String ACCOUNT_FOLDER = 'ACC-FOLDER';

    // Answers the Graph calls by method and address and remembers them
    private class GraphMock implements HttpCalloutMock {
        List<String> calls = new List<String>();
        Map<String, Map<String, Object>> childrenByFolder = new Map<String, Map<String, Object>>();
        Map<String, String> nameAfterMove = new Map<String, String>();
        Integer created = 0;

        public HttpResponse respond(HttpRequest req) {
            String url = req.getEndpoint().removeStart(LIBRARY);
            calls.add(req.getMethod() + ' ' + url);
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setStatusCode(200);
            if (req.getMethod() == 'POST' && url.endsWith('/children')) {
                res.setStatusCode(201);
                res.setBody(JSON.serialize(new Map<String, Object>{ 'id' => 'NEW-FOLDER-' + (++created) }));
            } else if (req.getMethod() == 'GET' && url.contains('/children?')) {
                String folder = url.removeStart('/items/').substringBefore('/children');
                Map<String, Object> page = childrenByFolder.get(folder);
                res.setBody(JSON.serialize(page == null ? new Map<String, Object>{ 'value' => new List<Object>() } : page));
            } else if (req.getMethod() == 'PATCH') {
                String itemId = url.removeStart('/items/');
                res.setBody(JSON.serialize(new Map<String, Object>{ 'id' => itemId, 'name' => nameAfterMove.get(itemId) }));
            } else if (req.getMethod() == 'DELETE') {
                res.setStatusCode(204);
            } else {
                // The account folder holds no "My Documents" yet
                res.setStatusCode(404);
                res.setBody('{"error":{"code":"itemNotFound"}}');
            }
            return res;
        }
    }

    private static GraphMock mockGraph() {
        SharePointService.testDriveId = 'DRIVE-1';
        GraphMock graph = new GraphMock();
        Test.setMock(HttpCalloutMock.class, graph);
        return graph;
    }

    private static Map<String, Object> folderHolding(List<List<String>> items) {
        List<Object> value = new List<Object>();
        for (List<String> item : items) {
            value.add(new Map<String, Object>{ 'id' => item[0], 'name' => item[1] });
        }
        return new Map<String, Object>{ 'value' => value };
    }

    @TestSetup
    static void customerWithTwoBookings() {
        Document_Master__c master = new Document_Master__c(Name = 'Customer', Record_Type__c = 'Customer');
        insert master;
        insert new Document_Category__c(Name = 'My Documents', Document_Master__c = master.Id);

        Id customerType = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Customer').getRecordTypeId();
        // A folder id already set keeps the account trigger from queueing a folder job of its own
        Account buyer = new Account(Name = 'Folder Test Buyer', RecordTypeId = customerType, Document_Id__c = ACCOUNT_FOLDER);
        insert buyer;
        Opportunity first = new Opportunity(Name = 'Folder Test Booking 1', AccountId = buyer.Id,
            StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3), Document_Id__c = 'OPP-1');
        Opportunity second = new Opportunity(Name = 'Folder Test Booking 2', AccountId = buyer.Id,
            StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3), Document_Id__c = 'OPP-2');
        insert new List<Opportunity>{ first, second };

        // How a customer was set up before: a My Documents folder in each booking
        Document__c firstMine = new Document__c(Name = 'My Documents', Opportunity__c = first.Id, Document_Id__c = 'OPP-1-MINE');
        Document__c secondMine = new Document__c(Name = 'My Documents', Opportunity__c = second.Id, Document_Id__c = 'OPP-2-MINE');
        Document__c homeLoan = new Document__c(Name = 'Home Loan', Opportunity__c = first.Id, Document_Id__c = 'OPP-1-LOAN');
        insert new List<Document__c>{ firstMine, secondMine, homeLoan };
        insert new List<Sub_Document__c>{
            new Sub_Document__c(Name = 'Passport.pdf', Document__c = firstMine.Id, Item_Id__c = 'FILE-1'),
            new Sub_Document__c(Name = 'Passport.pdf', Document__c = secondMine.Id, Item_Id__c = 'FILE-2'),
            new Sub_Document__c(Name = 'Loan offer.pdf', Document__c = homeLoan.Id, Item_Id__c = 'FILE-LOAN')
        };
    }

    private static Account buyer() {
        return [SELECT Id, Name, RecordTypeId, Document_Id__c FROM Account WHERE Name = 'Folder Test Buyer' LIMIT 1];
    }

    private static Opportunity booking(String name) {
        return [SELECT Id FROM Opportunity WHERE Name = :name LIMIT 1];
    }

    @IsTest
    static void movesEveryBookingsMyDocumentsIntoOneFolderOnTheAccount() {
        GraphMock graph = mockGraph();
        graph.childrenByFolder.put('OPP-1-MINE', folderHolding(new List<List<String>>{
            new List<String>{ 'FILE-1', 'Passport.pdf' },
            new List<String>{ 'UNTRACKED', 'Scan.png' }        // put in SharePoint directly, never in Salesforce
        }));
        graph.childrenByFolder.put('OPP-2-MINE', folderHolding(new List<List<String>>{
            new List<String>{ 'FILE-2', 'Passport.pdf' }
        }));
        graph.nameAfterMove.put('FILE-1', 'Passport.pdf');
        graph.nameAfterMove.put('UNTRACKED', 'Scan.png');
        graph.nameAfterMove.put('FILE-2', 'Passport 1.pdf');   // the name was taken, SharePoint numbered it

        Test.startTest();
        Database.executeBatch(new SharePointAccountDocumentsMove(), 1);
        Test.stopTest();

        Account customer = buyer();
        List<Document__c> mine = DocumentCreationHandler.accountLevelDocuments(new Set<Id>{ customer.Id });
        Assert.areEqual(1, mine.size(), 'One My Documents for the customer.');
        Assert.areEqual('My Documents', mine[0].Name);
        Assert.areEqual('NEW-FOLDER-1', mine[0].Document_Id__c);
        Assert.isTrue(graph.calls.contains('POST /items/' + ACCOUNT_FOLDER + '/children'), 'Made inside the account folder: ' + graph.calls);

        Map<String, Sub_Document__c> files = new Map<String, Sub_Document__c>();
        for (Sub_Document__c file : [SELECT Name, Item_Id__c, Document__c FROM Sub_Document__c]) {
            files.put(file.Item_Id__c, file);
        }
        Assert.areEqual(mine[0].Id, files.get('FILE-1').Document__c);
        Assert.areEqual(mine[0].Id, files.get('FILE-2').Document__c);
        Assert.areEqual('Passport 1.pdf', files.get('FILE-2').Name, 'The record takes the name the file has in SharePoint.');
        Assert.isTrue(graph.calls.contains('PATCH /items/UNTRACKED'), 'A file only in SharePoint moves too, so nothing is deleted with its folder.');

        Assert.isTrue(graph.calls.contains('DELETE /items/OPP-1-MINE'));
        Assert.isTrue(graph.calls.contains('DELETE /items/OPP-2-MINE'));
        Assert.areEqual(0, [SELECT COUNT() FROM Document__c WHERE Name = 'My Documents' AND Opportunity__c != null],
            'The bookings\' own My Documents are gone.');
        Assert.areEqual(booking('Folder Test Booking 1').Id,
            [SELECT Opportunity__c FROM Document__c WHERE Name = 'Home Loan'].Opportunity__c, 'Other booking folders stay.');
        Assert.areEqual('Loan offer.pdf', files.get('FILE-LOAN').Name);
        Assert.isFalse(graph.calls.contains('DELETE /items/OPP-1-LOAN'));

        // A second run finds everything in place and changes nothing
        Integer callsBefore = graph.calls.size();
        SharePointAccountDocumentsMove.moveFor(customer);
        Assert.areEqual(callsBefore, graph.calls.size(), 'Nothing left to move: ' + graph.calls);
        Assert.areEqual(1, DocumentCreationHandler.accountLevelDocuments(new Set<Id>{ customer.Id }).size());
    }

    @IsTest
    static void aBookingAndItsAccountShowTheSameMyDocuments() {
        Account customer = buyer();
        Document__c mine = new Document__c(Name = 'My Documents', Account__c = customer.Id, Document_Id__c = 'ACC-MINE');
        // Another folder of the account's own: it stays on the account and is not shown on the bookings
        Document__c kyc = new Document__c(Name = 'KYC', Account__c = customer.Id, Document_Id__c = 'ACC-KYC');
        insert new List<Document__c>{ mine, kyc };
        insert new Sub_Document__c(Name = 'NIC.pdf', Document__c = mine.Id, Item_Id__c = 'FILE-NIC');
        SharePointLinks.testUrlByItemId = new Map<String, String>{
            'FILE-NIC' => 'https://files.example.com/nic', 'FILE-1' => 'https://files.example.com/1',
            'FILE-2' => 'https://files.example.com/2', 'FILE-LOAN' => 'https://files.example.com/loan'
        };

        List<SharePointDocumentManagerController.DocumentFolder> onBooking =
            SharePointDocumentManagerController.getDocuments(booking('Folder Test Booking 2').Id, null);
        List<SharePointDocumentManagerController.DocumentFolder> onAccount =
            SharePointDocumentManagerController.getDocuments(customer.Id, 'Account__c');

        Assert.areEqual(mine.Id, onBooking[0].id, 'The customer\'s My Documents comes first on the booking.');
        Assert.areEqual('NIC.pdf', onBooking[0].files[0].name);
        Assert.areEqual(2, onBooking.size(), 'Then the booking\'s own folders, and none of the account\'s other folders: ' + onBooking);
        for (SharePointDocumentManagerController.DocumentFolder folder : onBooking) {
            Assert.areNotEqual(kyc.Id, folder.id, 'Only My Documents is shared with the bookings.');
        }
        Assert.areEqual(2, onAccount.size(), 'The account shows all its own folders: ' + onAccount);
        Set<Id> onAccountIds = new Set<Id>{ onAccount[0].id, onAccount[1].id };
        Assert.isTrue(onAccountIds.contains(mine.Id), 'The same My Documents on the account.');
    }

    @IsTest
    static void aBookingShowsEveryApplicantsMyDocuments() {
        Account customer = buyer();
        Opportunity opp = booking('Folder Test Booking 2');
        Account partner = new Account(Name = 'Folder Test Co-buyer', RecordTypeId = customer.RecordTypeId, Document_Id__c = 'ACC-CO');
        Account stranger = new Account(Name = 'Folder Test Stranger', RecordTypeId = customer.RecordTypeId, Document_Id__c = 'ACC-X');
        Account noFolder = new Account(Name = 'Folder Test No Folder', RecordTypeId = customer.RecordTypeId, Document_Id__c = 'ACC-N');
        Account third = new Account(Name = 'Folder Test Third Buyer', RecordTypeId = customer.RecordTypeId, Document_Id__c = 'ACC-3');
        insert new List<Account>{ partner, stranger, noFolder, third };
        // The co-applicant's folder is the older one: the order must come from the applicants, not the folders
        Document__c partnerMine = new Document__c(Name = 'My Documents', Account__c = partner.Id, Document_Id__c = 'CO-MINE');
        insert partnerMine;
        Document__c mine = new Document__c(Name = 'My Documents', Account__c = customer.Id, Document_Id__c = 'ACC-MINE');
        insert new List<Document__c>{
            mine,
            new Document__c(Name = 'My Documents', Account__c = third.Id, Document_Id__c = 'THIRD-MINE'),
            new Document__c(Name = 'KYC', Account__c = partner.Id, Document_Id__c = 'CO-KYC'),
            new Document__c(Name = 'My Documents', Account__c = stranger.Id, Document_Id__c = 'X-MINE')
        };
        insert new Sub_Document__c(Name = 'Scan 01.pdf', Document__c = partnerMine.Id, Item_Id__c = 'FILE-CO',
            Document_Type__c = 'NIC', Returned__c = true);
        // The co-applicant is listed twice, and the customer may already have the primary row the booking made
        insert new List<Applicant__c>{
            new Applicant__c(Opportunity__c = opp.Id, Account__c = partner.Id),
            new Applicant__c(Opportunity__c = opp.Id, Account__c = partner.Id),
            new Applicant__c(Opportunity__c = opp.Id, Account__c = noFolder.Id),
            new Applicant__c(Opportunity__c = opp.Id, Account__c = third.Id)
        };
        SharePointLinks.testUrlByItemId = new Map<String, String>{
            'FILE-CO' => 'https://files.example.com/co', 'FILE-2' => 'https://files.example.com/2'
        };

        List<SharePointDocumentManagerController.DocumentFolder> folders =
            SharePointDocumentManagerController.getDocuments(opp.Id, null);

        Assert.areEqual(4, folders.size(), 'Each applicant with a folder once, then the booking\'s own folder: ' + folders);
        Assert.areEqual(mine.Id, folders[0].id, 'The booking\'s customer comes first.');
        Assert.areEqual('Folder Test Buyer', folders[0].ownerName);
        Assert.areEqual('Primary Applicant', folders[0].ownerRole);
        Assert.areEqual(partnerMine.Id, folders[1].id);
        Assert.areEqual('Folder Test Co-buyer', folders[1].ownerName);
        Assert.areEqual('Co-Applicant 1', folders[1].ownerRole);
        Assert.areEqual('Folder Test Third Buyer', folders[2].ownerName);
        Assert.areEqual('Co-Applicant 3', folders[2].ownerRole, 'The applicant without a folder keeps number 2.');
        Assert.areEqual('NIC', folders[1].files[0].documentType);
        Assert.isTrue(folders[1].files[0].returned);
        Assert.isNull(folders[3].ownerName, 'The booking\'s own folder belongs to no applicant.');
    }

    @IsTest
    static void theCustomersFolderIsMadeOnceInTheirAccountFolder() {
        Account customer = buyer();
        GraphMock graph = mockGraph();

        Test.startTest();
        new DocumentCreationHandler().CreateDocuments(new List<SObject>{ customer });
        // Made again, as a re-run of the account's folder job would
        new DocumentCreationHandler().CreateDocuments(new List<SObject>{ customer });
        Test.stopTest();

        List<Document__c> mine = DocumentCreationHandler.accountLevelDocuments(new Set<Id>{ customer.Id });
        Assert.areEqual(1, mine.size(), 'Never a second My Documents.');
        Assert.areEqual('NEW-FOLDER-1', mine[0].Document_Id__c);
        Assert.areEqual(new List<String>{ 'POST /items/' + ACCOUNT_FOLDER + '/children' }, graph.calls,
            'One folder, inside the account folder.');
    }

    @IsTest
    static void aFolderRecordThatHasItsFolderIsNeverGivenASecondOne() {
        Document__c mine = new Document__c(Name = 'My Documents', Account__c = buyer().Id, Document_Id__c = 'ACC-MINE');
        insert mine;
        GraphMock graph = mockGraph();

        Test.startTest();
        CreateSharePointFoldersQueueable.processData(mine.Id);
        Test.stopTest();

        Assert.areEqual(0, graph.calls.size(), 'SharePoint is not asked for anything: ' + graph.calls);
        Assert.areEqual('ACC-MINE', [SELECT Document_Id__c FROM Document__c WHERE Id = :mine.Id].Document_Id__c);
    }
}