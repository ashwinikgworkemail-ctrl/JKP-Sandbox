@isTest
private class SharePointLinksTest {

    private static final String VIEWER_URL =
        'https://contoso.sharepoint.com/sites/Data/_layouts/15/embed.aspx?uniqueId=abc&access_token=t1';
    private static final String FRESH_URL =
        'https://contoso.sharepoint.com/sites/Data/_layouts/15/download.aspx?UniqueId=abc&Translate=false&tempauth=v1.token&ApiVersion=2.0';

    // Answers Graph's $batch with one reply per request, each carrying what the test asked for
    private class BatchMock implements HttpCalloutMock {
        Map<String, Object> bodyOf;       // request url fragment -> body to answer with
        Integer calls = 0;
        BatchMock(Map<String, Object> bodyOf) {
            this.bodyOf = bodyOf;
        }
        public HttpResponse respond(HttpRequest req) {
            calls++;
            Map<String, Object> sent = (Map<String, Object>) JSON.deserializeUntyped(req.getBody());
            List<Object> replies = new List<Object>();
            for (Object one : (List<Object>) sent.get('requests')) {
                Map<String, Object> ask = (Map<String, Object>) one;
                String url = (String) ask.get('url');
                Object body = null;
                for (String fragment : bodyOf.keySet()) {
                    if (url.contains(fragment)) {
                        body = bodyOf.get(fragment);
                    }
                }
                replies.add(new Map<String, Object>{
                    'id' => ask.get('id'), 'status' => body == null ? 404 : 200, 'body' => body
                });
            }
            HttpResponse res = new HttpResponse();
            res.setStatusCode(200);
            res.setHeader('Content-Type', 'application/json');
            res.setBody(JSON.serialize(new Map<String, Object>{ 'responses' => replies }));
            return res;
        }
    }

    private static void useSite() {
        SharePointService.settingRecord = new SharePoint_Setting__mdt(Credential__c = 'Test_Graph',
            Site_Url__c = 'https://contoso.sharepoint.com/sites/Data', Drive_Id__c = 'b!library',
            Host__c = 'contoso.sharepoint.com', Max_Upload_MB__c = 50);
        SharePointService.testDriveId = 'b!library';
    }

    private static void forget() {
        SharePointLinks.known.clear();
        SharePointLinks.urlCache.clear();
        SharePointLinks.viewCache.clear();
        SharePointLinks.testUrlByItemId = null;
        SharePointLinks.testViewUrlByItemId = null;
    }

    private static Sub_Document__c file(String name, String itemId) {
        Sub_Document__c record = new Sub_Document__c(Name = name, Item_Id__c = itemId);
        insert record;
        return record;
    }

    @isTest
    static void aStoredItemIdIsTurnedIntoAFreshLink() {
        useSite();
        forget();
        Sub_Document__c record = file('brochure.pdf', 'item-1');
        BatchMock graph = new BatchMock(new Map<String, Object>{
            'items/item-1' => new Map<String, Object>{ 'id' => 'item-1', '@microsoft.graph.downloadUrl' => FRESH_URL }
        });
        Test.setMock(HttpCalloutMock.class, graph);

        Test.startTest();
        String url = SharePointLinks.urlFor([SELECT Id, Item_Id__c FROM Sub_Document__c WHERE Id = :record.Id]);
        Test.stopTest();

        System.assertEquals(FRESH_URL, url, 'the file is shown from a link minted for this view');
        System.assertEquals(1, graph.calls, 'one file costs one call');
    }

    @isTest
    static void manyFilesCostOneCall() {
        useSite();
        forget();
        List<Sub_Document__c> records = new List<Sub_Document__c>();
        Map<String, Object> answers = new Map<String, Object>();
        for (Integer i = 1; i <= 5; i++) {
            records.add(new Sub_Document__c(Name = 'file' + i + '.pdf', Item_Id__c = 'item-' + i));
            answers.put('items/item-' + i,
                new Map<String, Object>{ 'id' => 'item-' + i, '@microsoft.graph.downloadUrl' => FRESH_URL + '&n=' + i });
        }
        insert records;
        BatchMock graph = new BatchMock(answers);
        Test.setMock(HttpCalloutMock.class, graph);

        Test.startTest();
        Map<Id, String> urls = SharePointLinks.urlsFor(
            [SELECT Id, Item_Id__c FROM Sub_Document__c WHERE Id IN :records]);
        Test.stopTest();

        System.assertEquals(5, urls.size(), 'every file has an address');
        System.assertEquals(1, graph.calls, 'five files still cost one call: they go in one $batch');
        for (Sub_Document__c record : records) {
            System.assert(urls.get(record.Id).contains('tempauth'), 'each one is a minted link');
        }
    }

    @isTest
    static void theSameFileTwiceIsOnlyAskedForOnce() {
        useSite();
        forget();
        Sub_Document__c record = file('twice.pdf', 'item-9');
        BatchMock graph = new BatchMock(new Map<String, Object>{
            'items/item-9' => new Map<String, Object>{ 'id' => 'item-9', '@microsoft.graph.downloadUrl' => FRESH_URL }
        });
        Test.setMock(HttpCalloutMock.class, graph);
        List<Sub_Document__c> loaded = [SELECT Id, Item_Id__c FROM Sub_Document__c WHERE Id = :record.Id];

        Test.startTest();
        SharePointLinks.urlsFor(loaded);
        SharePointLinks.urlsFor(loaded);
        Test.stopTest();

        System.assertEquals(1, graph.calls, 'a page that shows a file twice does not ask SharePoint twice');
    }

    @isTest
    static void aFileWithNoSharePointItemHasNoAddress() {
        useSite();
        forget();
        Sub_Document__c record = new Sub_Document__c(Name = 'never-uploaded.pdf');
        insert record;
        Test.setMock(HttpCalloutMock.class, new BatchMock(new Map<String, Object>()));

        Test.startTest();
        String url = SharePointLinks.urlFor([SELECT Id, Item_Id__c FROM Sub_Document__c WHERE Id = :record.Id]);
        Test.stopTest();

        System.assertEquals(null, url,
            'a record with no file behind it has no address, and the page shows it as unavailable');
    }

    @isTest
    static void sharePointGoingDownLeavesNoAddressRatherThanABrokenOne() {
        useSite();
        forget();
        Sub_Document__c record = file('outage.pdf', 'item-down');
        Test.setMock(HttpCalloutMock.class, new BatchMock(new Map<String, Object>()));

        Test.startTest();
        String url = SharePointLinks.urlFor([SELECT Id, Item_Id__c FROM Sub_Document__c WHERE Id = :record.Id]);
        Test.stopTest();

        System.assertEquals(null, url, 'no address comes back, and nothing pretends to be one');
    }

    @isTest
    static void nothingAskedForCostsNothing() {
        useSite();
        forget();
        System.assertEquals(0, SharePointLinks.urlsFor(null).size(), 'no files, no work');
        System.assertEquals(0, SharePointLinks.urlsFor(new List<Sub_Document__c>()).size(), 'an empty list likewise');
        System.assertEquals(null, SharePointLinks.urlFor(null), 'and no record at all is not an error');
        System.assertEquals(null, SharePointLinks.urlForId(null), 'nor is no id');
    }

    @isTest
    static void aDocumentIsOpenedAtSharePointsViewerPage() {
        useSite();
        forget();
        Sub_Document__c record = file('contract.pdf', 'item-view');
        SharePointLinks.testUrlByItemId = new Map<String, String>{ 'item-view' => FRESH_URL };
        SharePointLinks.testViewUrlByItemId = new Map<String, String>{ 'item-view' => VIEWER_URL };
        List<Sub_Document__c> loaded = [SELECT Id, Item_Id__c FROM Sub_Document__c WHERE Id = :record.Id];

        Test.startTest();
        String opened = SharePointLinks.viewUrlsFor(loaded).get(record.Id);
        String shown = SharePointLinks.urlsFor(loaded).get(record.Id);
        Test.stopTest();

        System.assertEquals(VIEWER_URL, opened,
            'a document is opened at the viewer page, so it reads in a tab instead of landing in the downloads tray');
        System.assertEquals(FRESH_URL, shown,
            'the file itself is still what a picture is shown from and a Download saves');
    }

    @isTest
    static void aFileTheViewerWillNotTakeStillOpens() {
        useSite();
        forget();
        Sub_Document__c record = file('clip.mp4', 'item-video');
        SharePointLinks.testUrlByItemId = new Map<String, String>{ 'item-video' => FRESH_URL };
        // the preview action answers with nothing for this one
        SharePointLinks.testViewUrlByItemId = new Map<String, String>();

        Test.startTest();
        String opened = SharePointLinks.viewUrlFor(
            [SELECT Id, Item_Id__c FROM Sub_Document__c WHERE Id = :record.Id]);
        Test.stopTest();

        System.assertEquals(FRESH_URL, opened,
            'what SharePoint will not show in its viewer falls back to the file itself, which browsers play or save');
    }

}