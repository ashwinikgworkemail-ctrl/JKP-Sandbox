@isTest
private class SharePointAccountFoldersTest {

    private static final String LIBRARY = 'callout:SharePoint_Graph/v1.0/drives/DRIVE-1';

    // Graph as this class talks to it: a GET on /root:/<name> looks a top folder up, a POST on /root/children makes
    // one, a GET on an item reads where it sits and a PATCH moves it.
    private class GraphMock implements HttpCalloutMock {
        Boolean folderExists = true;
        Integer createStatus = 201;
        Integer readStatus = 200;
        Integer moveStatus = 200;
        String sitsIn = 'somewhere-else';
        List<String> urls = new List<String>();
        List<String> bodies = new List<String>();

        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            urls.add(req.getMethod() + ' ' + req.getEndpoint());
            // a GET carries no body; only the ones that send JSON are kept
            if (String.isNotBlank(req.getBody())) {
                bodies.add(req.getBody());
            }
            if (req.getMethod() == 'GET' && req.getEndpoint().contains('/root:/')) {
                res.setStatusCode(folderExists ? 200 : 404);
                res.setBody(folderExists
                    ? JSON.serialize(new Map<String, Object>{ 'id' => 'top-folder' })
                    : '{"error":{"code":"itemNotFound"}}');
            } else if (req.getMethod() == 'GET') {
                res.setStatusCode(readStatus);
                res.setBody(readStatus == 200
                    ? JSON.serialize(new Map<String, Object>{
                        'parentReference' => new Map<String, Object>{ 'id' => sitsIn } })
                    : '{"error":{"code":"itemNotFound"}}');
            } else if (req.getMethod() == 'PATCH') {
                res.setStatusCode(moveStatus);
                res.setBody(moveStatus == 200 ? '{"id":"moved"}' : '{"error":{"code":"nameAlreadyExists"}}');
            } else {
                if (createStatus == 409) {
                    // the other job got there first
                    folderExists = true;
                }
                res.setStatusCode(createStatus);
                res.setBody(createStatus >= 200 && createStatus < 300
                    ? JSON.serialize(new Map<String, Object>{ 'id' => 'made-folder' })
                    : '{"error":{"code":"nameAlreadyExists"}}');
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

    // ---------- WHICH FOLDER A RECORD TYPE STANDS FOR ----------

    @isTest
    static void readsTheFolderFromTheAccountRecordType() {
        Test.startTest();
        String partnerFolder = SharePointAccountFolders.folderNameFor(recordTypeId('Channel_Partner'));
        String customerFolder = SharePointAccountFolders.folderNameFor(recordTypeId('Customer'));
        Test.stopTest();

        System.assertEquals(SharePointAccountFolders.CHANNEL_PARTNER_FOLDER, partnerFolder);
        System.assertEquals(SharePointAccountFolders.CUSTOMER_FOLDER, customerFolder);
    }

    // An account with no record type is left where account folders have always been: the top of the library
    @isTest
    static void leavesAnAccountWithoutARecordTypeAtTheTop() {
        GraphMock graph = mockGraph();

        Test.startTest();
        String parent = SharePointAccountFolders.parentFolderFor(null);
        Test.stopTest();

        System.assertEquals(null, parent);
        System.assertEquals(0, graph.urls.size(), 'SharePoint is not asked anything');
    }

    // ---------- FINDING AND MAKING THE TWO FOLDERS ----------

    @isTest
    static void usesTheFolderThatIsAlreadyInTheLibrary() {
        GraphMock graph = mockGraph();

        Test.startTest();
        String parent = SharePointAccountFolders.parentFolderFor(recordTypeId('Channel_Partner'));
        Test.stopTest();

        System.assertEquals('top-folder', parent);
        System.assertEquals(1, graph.urls.size(), 'Found in one look-up, nothing created');
        System.assertEquals('GET ' + LIBRARY + '/root:/Channel%20Partner?$select=id', graph.urls[0]);
    }

    @isTest
    static void makesTheFolderWhenItIsNotThereYet() {
        GraphMock graph = mockGraph();
        graph.folderExists = false;

        Test.startTest();
        String parent = SharePointAccountFolders.parentFolderFor(recordTypeId('Customer'));
        Test.stopTest();

        System.assertEquals('made-folder', parent);
        System.assertEquals('GET ' + LIBRARY + '/root:/Customer?$select=id', graph.urls[0]);
        System.assertEquals('POST ' + LIBRARY + '/root/children', graph.urls[1], 'Made at the top of the library');
        System.assert(graph.bodies[0].contains('"name":"Customer"'), graph.bodies[0]);
        System.assert(graph.bodies[0].contains('"@microsoft.graph.conflictBehavior":"fail"'),
            'Never "rename", or a race would leave a "Customer 1" behind: ' + graph.bodies[0]);
    }

    // Two jobs asking at the same moment: the one whose create is refused reads the folder the other made
    @isTest
    static void takesTheOtherJobsFolderWhenTheyRace() {
        GraphMock graph = mockGraph();
        graph.folderExists = false;
        graph.createStatus = 409;

        Test.startTest();
        String parent = SharePointAccountFolders.parentFolderFor(recordTypeId('Channel_Partner'));
        Test.stopTest();

        System.assertEquals('top-folder', parent, 'The folder the other job made is used');
        System.assertEquals(3, graph.urls.size(), 'Look up, try to create, look up again: ' + graph.urls);
    }

    @isTest
    static void looksEachFolderUpOnlyOnceInATransaction() {
        GraphMock graph = mockGraph();

        Test.startTest();
        SharePointAccountFolders.parentFolderFor(recordTypeId('Channel_Partner'));
        SharePointAccountFolders.parentFolderFor(recordTypeId('Channel_Partner'));
        SharePointAccountFolders.parentFolderFor(recordTypeId('Channel_Partner'));
        Test.stopTest();

        System.assertEquals(1, graph.urls.size(), 'The id is remembered for the rest of the transaction');
    }

    @isTest
    static void makesBothFoldersInOneGo() {
        GraphMock graph = mockGraph();

        Test.startTest();
        Map<String, String> folders = SharePointAccountFolders.ensureFolders();
        Test.stopTest();

        System.assertEquals(2, folders.size());
        System.assertEquals('top-folder', folders.get(SharePointAccountFolders.CHANNEL_PARTNER_FOLDER));
        System.assertEquals('top-folder', folders.get(SharePointAccountFolders.CUSTOMER_FOLDER));
        System.assertEquals(2, graph.urls.size(), 'One look-up each: ' + graph.urls);
    }

    @isTest
    static void saysSoWhenSharePointRefusesTheLookUp() {
        GraphMock graph = mockGraph();
        graph.folderExists = false;
        graph.createStatus = 403;
        String message;

        Test.startTest();
        try {
            SharePointAccountFolders.parentFolderFor(recordTypeId('Channel_Partner'));
        } catch (SharePointAccountFolders.FolderException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertNotEquals(null, message, 'A refused folder is reported');
        System.assert(message.contains('403'), message);
        System.assert(message.contains('Channel Partner'), message);
    }

    // ---------- MOVING A FOLDER THAT IS ALREADY THERE ----------

    @isTest
    static void readsWhereAFolderSitsToday() {
        GraphMock graph = mockGraph();
        graph.sitsIn = 'root-of-library';

        Test.startTest();
        String parent = SharePointAccountFolders.parentOf('account-folder');
        Test.stopTest();

        System.assertEquals('root-of-library', parent);
        System.assertEquals('GET ' + LIBRARY + '/items/account-folder?$select=parentReference', graph.urls[0]);
    }

    @isTest
    static void movesAFolderUnderItsNewParent() {
        GraphMock graph = mockGraph();

        Test.startTest();
        SharePointAccountFolders.move('account-folder', 'top-folder');
        Test.stopTest();

        System.assertEquals('PATCH ' + LIBRARY + '/items/account-folder', graph.urls[0]);
        System.assert(graph.bodies[0].contains('"id":"top-folder"'), graph.bodies[0]);
        System.assert(graph.bodies[0].contains('"@microsoft.graph.conflictBehavior":"rename"'),
            'A name already taken is renamed rather than failing the move: ' + graph.bodies[0]);
    }

    @isTest
    static void saysSoWhenAMoveIsRefused() {
        GraphMock graph = mockGraph();
        graph.moveStatus = 409;
        String message;

        Test.startTest();
        try {
            SharePointAccountFolders.move('account-folder', 'top-folder');
        } catch (SharePointAccountFolders.FolderException e) {
            message = e.getMessage();
        }
        Test.stopTest();

        System.assertNotEquals(null, message, 'A refused move is reported');
        System.assert(message.contains('409'), message);
    }
}