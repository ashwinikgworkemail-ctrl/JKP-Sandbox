@isTest
private class SharePointAccountFolderBatchTest {

    // Graph as the batch uses it: look the top folder up, read where an account folder sits, move it
    private class GraphMock implements HttpCalloutMock {
        // Where every account folder sits before the batch runs
        String sitsIn = 'library-root';
        Integer moveStatus = 200;
        Integer moves = 0;
        List<String> movedItems = new List<String>();

        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            if (req.getMethod() == 'GET' && req.getEndpoint().contains('/root:/')) {
                res.setStatusCode(200);
                res.setBody(JSON.serialize(new Map<String, Object>{
                    'id' => req.getEndpoint().contains('Customer') ? 'customer-folder' : 'partner-folder'
                }));
            } else if (req.getMethod() == 'GET') {
                res.setStatusCode(200);
                res.setBody(JSON.serialize(new Map<String, Object>{
                    'parentReference' => new Map<String, Object>{ 'id' => sitsIn } }));
            } else {
                moves++;
                movedItems.add(req.getEndpoint().substringAfterLast('/items/'));
                res.setStatusCode(moveStatus);
                res.setBody(moveStatus == 200 ? '{"id":"moved"}' : '{"error":{"code":"accessDenied"}}');
            }
            return res;
        }
    }

    private static GraphMock mockGraph() {
        SharePointService.testDriveId = 'DRIVE-1';
        SharePointAccountFolders.ID_BY_NAME.clear();
        GraphMock graph = new GraphMock();
        Test.setMock(HttpCalloutMock.class, graph);
        return graph;
    }

    private static Id recordTypeId(String developerName) {
        return Account.SObjectType.getDescribe().getRecordTypeInfosByDeveloperName()
            .get(developerName).getRecordTypeId();
    }

    // Accounts that already carry a folder id, so inserting them queues no folder job of its own
    private static void makeAccounts() {
        insert new List<Account>{
            new Account(Name = 'Harbour Realty', RecordTypeId = recordTypeId('Channel_Partner'), Document_Id__c = 'partner-1'),
            new Account(Name = 'Lanka Associates', RecordTypeId = recordTypeId('Channel_Partner'), Document_Id__c = 'partner-2'),
            new Account(Name = 'Nimal Perera', RecordTypeId = recordTypeId('Customer'), Document_Id__c = 'customer-1')
        };
    }

    // Every account folder is filed under the folder its record type calls for
    @isTest
    static void filesEveryAccountFolderUnderItsRecordTypesFolder() {
        makeAccounts();
        GraphMock graph = mockGraph();

        Test.startTest();
        SharePointAccountFolderBatch.run();
        Test.stopTest();

        System.assertEquals(3, graph.moves, 'All three were moved: ' + graph.movedItems);
        System.assert(graph.movedItems.contains('partner-1'), graph.movedItems + '');
        System.assert(graph.movedItems.contains('partner-2'), graph.movedItems + '');
        System.assert(graph.movedItems.contains('customer-1'), graph.movedItems + '');
    }

    // Running it a second time costs the reads but moves nothing
    @isTest
    static void leavesAFolderThatIsAlreadyFiledAlone() {
        makeAccounts();
        GraphMock graph = mockGraph();
        graph.sitsIn = 'partner-folder';

        Test.startTest();
        SharePointAccountFolderBatch.run();
        Test.stopTest();

        System.assertEquals(1, graph.moves,
            'Only the customer moved; both partners were already in the Channel Partner folder: ' + graph.movedItems);
        System.assertEquals(new List<String>{ 'customer-1' }, graph.movedItems);
    }

    // One folder SharePoint refuses does not stop the others
    @isTest
    static void carriesOnWhenOneFolderCannotBeMoved() {
        makeAccounts();
        GraphMock graph = mockGraph();
        graph.moveStatus = 403;

        Test.startTest();
        SharePointAccountFolderBatch.run();
        Test.stopTest();

        System.assertEquals(3, graph.moves, 'Each one was tried even though every move was refused');
    }
}