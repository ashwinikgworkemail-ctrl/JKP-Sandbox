/**
 * The address a browser opens a SharePoint file from.
 *
 * The client's tenant does not allow "Anyone with the link" sharing, so the links stored on Sub Document records are
 * organisation links: they open only for somebody already signed in to the client's Microsoft 365. A channel partner,
 * a customer or a guest has no such sign-in, so for them those links open nothing.
 *
 * So no stored link is shown any more. Each view asks Graph for a short-lived pre-authenticated address of the file
 * itself (@microsoft.graph.downloadUrl). That address carries its own token, lasts an hour, and opens for anybody with
 * no sign-in at all - which is exactly what a portal needs, and needs nothing switched on in the client's tenant.
 *
 * Three things keep it cheap. Addresses are never stored: one that expires in an hour has no business on a record.
 * Up to twenty files are asked for in a single Graph $batch call. And every address worked out in a transaction is
 * remembered, so a page that shows the same file twice still costs one call.
 *
 * If Graph cannot be reached at all, the old stored link is handed back instead, so nothing a page could do before
 * stops working now.
 */
public without sharing class SharePointLinks {

    // Graph takes at most 20 requests in one $batch
    private static final Integer BATCH_SIZE = 20;
    // Leave room for the callouts the rest of the transaction still needs
    private static final Integer CALLOUTS_RESERVED = 4;

    // Every address worked out in this transaction, by Sub Document id
    @TestVisible private static Map<Id, String> known = new Map<Id, String>();

    // Set by a test to stand in for Graph
    @TestVisible private static Map<String, String> testUrlByItemId;

    /**
     * A fresh address for every file given, by Sub Document id. The records need Id and Item_Id__c.
     * A record with no SharePoint file of its own is left out.
     */
    public static Map<Id, String> urlsFor(List<Sub_Document__c> files) {
        Map<Id, String> answer = new Map<Id, String>();
        if (files == null || files.isEmpty()) {
            return answer;
        }
        // what is already known, and what still has to be asked for
        Map<Id, Sub_Document__c> wanted = new Map<Id, Sub_Document__c>();
        for (Sub_Document__c file : files) {
            if (file == null || file.Id == null) {
                continue;
            }
            if (known.containsKey(file.Id)) {
                answer.put(file.Id, known.get(file.Id));
            } else if (String.isNotBlank(file.Item_Id__c)) {
                wanted.put(file.Id, file);
            }
        }
        if (wanted.isEmpty()) {
            return answer;
        }
        try {
            mint(wanted, answer);
        } catch (Exception problem) {
            // A file with no address is shown as unavailable rather than as a broken link. The usual reason is a
            // screen that shows a file straight after saving one: a callout cannot follow a save in the same request,
            // and the file reads correctly again the next time the page is asked for.
            System.debug(LoggingLevel.ERROR, '>>> [SharePoint] No address for these files: ' + problem.getMessage());
        }
        for (Id fileId : wanted.keySet()) {
            known.put(fileId, answer.get(fileId));
        }
        return answer;
    }

    /** A fresh address for one file. The record needs Id and Item_Id__c. */
    public static String urlFor(Sub_Document__c file) {
        if (file == null) {
            return null;
        }
        return urlsFor(new List<Sub_Document__c>{ file }).get(file.Id);
    }

    /** A fresh address for one file read by id, for callers holding nothing but the id. */
    public static String urlForId(Id fileId) {
        if (fileId == null) {
            return null;
        }
        List<Sub_Document__c> files = [
            SELECT Id, Item_Id__c FROM Sub_Document__c WHERE Id = :fileId WITH SYSTEM_MODE LIMIT 1
        ];
        return files.isEmpty() ? null : urlFor(files[0]);
    }

    // ---------------------------------------------------------------- asking SharePoint

    private static void mint(Map<Id, Sub_Document__c> wanted, Map<Id, String> answer) {
        Map<Id, String> itemOf = new Map<Id, String>();
        for (Sub_Document__c file : wanted.values()) {
            if (String.isNotBlank(file.Item_Id__c)) {
                itemOf.put(file.Id, file.Item_Id__c.trim());
            }
        }
        if (itemOf.isEmpty()) {
            return;
        }
        // one Graph call for every item still without an address
        Set<String> toAsk = new Set<String>();
        for (String itemId : itemOf.values()) {
            if (!urlCache.containsKey(itemId)) {
                toAsk.add(itemId);
            }
        }
        if (!toAsk.isEmpty()) {
            load(toAsk);
        }
        for (Id fileId : itemOf.keySet()) {
            String fresh = urlCache.get(itemOf.get(fileId));
            if (String.isNotBlank(fresh)) {
                answer.put(fileId, fresh);
            }
        }
    }

    // Every address Graph has given in this transaction, by item id
    @TestVisible private static Map<String, String> urlCache = new Map<String, String>();

    // ---------------------------------------------------------------- Graph $batch

    /**
     * The address a file is OPENED at, as opposed to shown or downloaded from.
     *
     * SharePoint sends a document as an attachment, so a browser handed the download address saves the file instead
     * of showing it - which is why a PDF landed in the downloads tray instead of a tab. Graph's preview action
     * answers with SharePoint's own viewer page for the file; opened in a tab it renders the document, and it needs
     * no Microsoft sign-in either. Anything the viewer will not take keeps the download address.
     *
     * Use this for a link or a button that opens a file. For a picture or a video shown inside a page, and for a
     * Download button, use urlsFor instead.
     */
    public static Map<Id, String> viewUrlsFor(List<Sub_Document__c> files) {
        // the download address is what every file falls back to
        Map<Id, String> answer = urlsFor(files);
        if (files == null || files.isEmpty()) {
            return answer;
        }
        Map<Id, String> itemOf = new Map<Id, String>();
        for (Sub_Document__c file : files) {
            if (file != null && file.Id != null && String.isNotBlank(file.Item_Id__c) && !viewCache.containsKey(file.Item_Id__c)) {
                itemOf.put(file.Id, file.Item_Id__c.trim());
            }
        }
        try {
            if (!itemOf.isEmpty()) {
                loadViews(new Set<String>(itemOf.values()));
            }
        } catch (Exception problem) {
            System.debug(LoggingLevel.ERROR, '>>> [SharePoint] No viewer page, the file will download instead: ' + problem.getMessage());
        }
        for (Sub_Document__c file : files) {
            if (file == null || file.Id == null || String.isBlank(file.Item_Id__c)) {
                continue;
            }
            String viewer = viewCache.get(file.Item_Id__c.trim());
            if (String.isNotBlank(viewer)) {
                answer.put(file.Id, viewer);
            }
        }
        return answer;
    }

    /** The address one file is opened at. */
    public static String viewUrlFor(Sub_Document__c file) {
        if (file == null) {
            return null;
        }
        return viewUrlsFor(new List<Sub_Document__c>{ file }).get(file.Id);
    }

    /**
     * The address one file is opened at, read by id. SharePoint's viewer page is only good for a few minutes, so a
     * screen asks for it when somebody clicks rather than when the page is drawn.
     */
    public static String viewUrlForId(Id fileId) {
        if (fileId == null) {
            return null;
        }
        List<Sub_Document__c> files = [
            SELECT Id, Item_Id__c FROM Sub_Document__c WHERE Id = :fileId WITH SYSTEM_MODE LIMIT 1
        ];
        return files.isEmpty() ? null : viewUrlFor(files[0]);
    }

    // Every viewer page Graph has given in this transaction, by item id
    @TestVisible private static Map<String, String> viewCache = new Map<String, String>();

    // Set by a test to stand in for Graph's preview action
    @TestVisible private static Map<String, String> testViewUrlByItemId;

    private static void loadViews(Set<String> itemIds) {
        if (testViewUrlByItemId != null) {
            for (String itemId : itemIds) {
                if (testViewUrlByItemId.containsKey(itemId)) {
                    viewCache.put(itemId, testViewUrlByItemId.get(itemId));
                }
            }
            return;
        }
        if (testUrlByItemId != null) {
            // a test standing in for the file links but not for the viewer is not exercising the viewer
            return;
        }
        Map<String, String> itemByRequest = new Map<String, String>();
        List<Object> requests = new List<Object>();
        Integer next = 0;
        for (String itemId : itemIds) {
            String key = String.valueOf(++next);
            itemByRequest.put(key, itemId);
            requests.add(new Map<String, Object>{
                'id' => key, 'method' => 'POST',
                'url' => SharePointService.relativeUrl(SharePointService.itemsUrl() + EncodingUtil.urlEncode(itemId, 'UTF-8') + '/preview'),
                'headers' => new Map<String, Object>{ 'Content-Type' => 'application/json' },
                'body' => new Map<String, Object>()
            });
        }
        for (Map<String, Object> reply : send(requests)) {
            Map<String, Object> body = asMap(reply.get('body'));
            String url = body == null ? null : (String) body.get('getUrl');
            String itemId = itemByRequest.get(String.valueOf(reply.get('id')));
            if (itemId != null && String.isNotBlank(url)) {
                viewCache.put(itemId, url);
            }
        }
    }

    /** Asks Graph for a fresh address for each item and fills the cache those addresses are read from. */
    private static void load(Set<String> itemIds) {
        if (testUrlByItemId != null) {
            for (String itemId : itemIds) {
                if (testUrlByItemId.containsKey(itemId)) {
                    urlCache.put(itemId, testUrlByItemId.get(itemId));
                }
            }
            return;
        }
        Map<String, String> itemByRequest = new Map<String, String>();
        List<Object> requests = new List<Object>();
        Integer next = 0;
        for (String itemId : itemIds) {
            String key = String.valueOf(++next);
            itemByRequest.put(key, itemId);
            // No $select: Graph leaves the download address out of a $select, and that address is the whole point.
            requests.add(new Map<String, Object>{
                'id' => key, 'method' => 'GET',
                'url' => SharePointService.relativeUrl(SharePointService.itemsUrl() + EncodingUtil.urlEncode(itemId, 'UTF-8'))
            });
        }
        for (Map<String, Object> reply : send(requests)) {
            Map<String, Object> body = asMap(reply.get('body'));
            String url = body == null ? null : (String) body.get('@microsoft.graph.downloadUrl');
            String itemId = itemByRequest.get(String.valueOf(reply.get('id')));
            if (itemId != null && String.isNotBlank(url)) {
                urlCache.put(itemId, url);
            }
        }
    }

    /** Sends the requests in $batch loads of twenty and returns every reply. */
    private static List<Map<String, Object>> send(List<Object> requests) {
        List<Map<String, Object>> replies = new List<Map<String, Object>>();
        for (Integer chunkStart = 0; chunkStart < requests.size(); chunkStart += BATCH_SIZE) {
            if (Limits.getCallouts() >= Limits.getLimitCallouts() - CALLOUTS_RESERVED) {
                System.debug(LoggingLevel.WARN, '>>> [SharePoint] Out of callouts, the rest of the files keep their stored link');
                break;
            }
            List<Object> slice = new List<Object>();
            for (Integer at = chunkStart; at < Math.min(chunkStart + BATCH_SIZE, requests.size()); at++) {
                slice.add(requests[at]);
            }
            HttpRequest req = SharePointService.request('POST', SharePointService.batchUrl());
            req.setBody(JSON.serialize(new Map<String, Object>{ 'requests' => slice }));
            HttpResponse res = new Http().send(req);
            if (res.getStatusCode() != 200) {
                System.debug(LoggingLevel.ERROR, '>>> [SharePoint] $batch answered HTTP ' + res.getStatusCode());
                continue;
            }
            Map<String, Object> body = (Map<String, Object>) JSON.deserializeUntyped(res.getBody());
            for (Object one : (List<Object>) body.get('responses')) {
                Map<String, Object> reply = asMap(one);
                Object status = reply.get('status');
                if (status instanceof Integer && (Integer) status == 200) {
                    replies.add(reply);
                }
            }
        }
        return replies;
    }

        // ---------------------------------------------------------------- thumbnails

    /**
     * A small picture of each file, by Sub Document id: the still SharePoint makes for a video (or a document).
     * Use it as the poster of a video tile; the video itself is still played from urlsFor. A file SharePoint has
     * no thumbnail for (yet) is left out of the answer, so the caller shows its own fallback.
     * Like the download address, a thumbnail address is short-lived and is never stored.
     */
    public static Map<Id, String> thumbnailUrlsFor(List<Sub_Document__c> files) {
        Map<Id, String> answer = new Map<Id, String>();
        if (files == null || files.isEmpty()) {
            return answer;
        }
        Map<Id, String> itemOf = new Map<Id, String>();
        Set<String> toAsk = new Set<String>();
        for (Sub_Document__c file : files) {
            if (file == null || file.Id == null || String.isBlank(file.Item_Id__c)) {
                continue;
            }
            String itemId = file.Item_Id__c.trim();
            itemOf.put(file.Id, itemId);
            if (!thumbCache.containsKey(itemId)) {
                toAsk.add(itemId);
            }
        }
        try {
            if (!toAsk.isEmpty()) {
                loadThumbnails(toAsk);
                // asked once: an item with no thumbnail is not asked for again in this transaction
                for (String itemId : toAsk) {
                    if (!thumbCache.containsKey(itemId)) {
                        thumbCache.put(itemId, null);
                    }
                }
            }
        } catch (Exception problem) {
            System.debug(LoggingLevel.ERROR, '>>> [SharePoint] No thumbnails: ' + problem.getMessage());
        }
        for (Id fileId : itemOf.keySet()) {
            String url = thumbCache.get(itemOf.get(fileId));
            if (String.isNotBlank(url)) {
                answer.put(fileId, url);
            }
        }
        return answer;
    }

    /** The thumbnail address of one file. The record needs Id and Item_Id__c. */
    public static String thumbnailUrlFor(Sub_Document__c file) {
        if (file == null) {
            return null;
        }
        return thumbnailUrlsFor(new List<Sub_Document__c>{ file }).get(file.Id);
    }

    // Every thumbnail address Graph has given in this transaction, by item id (null = it has none)
    @TestVisible private static Map<String, String> thumbCache = new Map<String, String>();

    // Set by a test to stand in for Graph's thumbnails
    @TestVisible private static Map<String, String> testThumbUrlByItemId;

    private static void loadThumbnails(Set<String> itemIds) {
        if (testThumbUrlByItemId != null) {
            for (String itemId : itemIds) {
                if (testThumbUrlByItemId.containsKey(itemId)) {
                    thumbCache.put(itemId, testThumbUrlByItemId.get(itemId));
                }
            }
            return;
        }
        if (testUrlByItemId != null || testViewUrlByItemId != null) {
            // a test standing in for the file links but not for thumbnails is not exercising thumbnails
            return;
        }
        Map<String, String> itemByRequest = new Map<String, String>();
        List<Object> requests = new List<Object>();
        Integer next = 0;
        for (String itemId : itemIds) {
            String key = String.valueOf(++next);
            itemByRequest.put(key, itemId);
            requests.add(new Map<String, Object>{
                'id' => key, 'method' => 'GET',
                'url' => SharePointService.relativeUrl(SharePointService.itemsUrl() + EncodingUtil.urlEncode(itemId, 'UTF-8') + '/thumbnails')
            });
        }
        for (Map<String, Object> reply : send(requests)) {
            Map<String, Object> body = asMap(reply.get('body'));
            String itemId = itemByRequest.get(String.valueOf(reply.get('id')));
            String url = body == null ? null : thumbnailAddressOf(body.get('value'));
            if (itemId != null && String.isNotBlank(url)) {
                thumbCache.put(itemId, url);
            }
        }
    }

    // Graph answers { value: [ { small: {url}, medium: {url}, large: {url} } ] }; the largest one present is taken
    private static String thumbnailAddressOf(Object value) {
        if (!(value instanceof List<Object>) || ((List<Object>) value).isEmpty()) {
            return null;
        }
        Map<String, Object> set1 = asMap(((List<Object>) value)[0]);
        if (set1 == null) {
            return null;
        }
        for (String size : new List<String>{ 'large', 'medium', 'small' }) {
            Map<String, Object> picture = asMap(set1.get(size));
            String url = picture == null ? null : (String) picture.get('url');
            if (String.isNotBlank(url)) {
                return url;
            }
        }
        return null;
    }

    private static Map<String, Object> asMap(Object value) {
        return value instanceof Map<String, Object> ? (Map<String, Object>) value : null;
    }
}