/**
 * What every scheduled pull from SAP shares: its setting, the call, the retry rules, reading the
 * list out of SAP's answer, and the log of a call that failed. Used by SAPInventorySync and
 * SAPReceiptSync, so both behave and log the same way.
 *
 * Each pull has a record in SAP_Interface_Setting__mdt (Inventory, Payments): Named Credential,
 * path, records per transaction, batch size, retry delays and the Active switch, all changed in
 * Setup without a deploy.
 *
 * SAP takes the request's parameters (dates, company code...) as a JSON body, not in the URL, and
 * sends everything asked for in one answer: there are no pages.
 */
public without sharing class SAPCallout {

    public static final String DIRECTION = 'SAP - SFDC';
    /**
     * The parameters travel in the body, which a GET is not meant to carry (servers and proxies may
     * drop it), so the call is a POST. It only reads from SAP.
     */
    public static final String METHOD = 'POST';
    /** How SAP takes dates in a request, e.g. 25.11.2026. */
    public static final String DATE_FORMAT = 'dd.MM.yyyy';
    /** A queueable can be delayed by 10 minutes at most, so no wait is longer. */
    public static final Integer MAX_DELAY_MINUTES = 10;

    /** Settings used by tests, by DeveloperName: a test cannot create custom metadata records. */
    @TestVisible private static Map<String, SAP_Interface_Setting__mdt> settingsInTest = new Map<String, SAP_Interface_Setting__mdt>();

    /** One call to SAP and what came back. */
    public class Response {
        public String endpoint;
        /** The JSON body that was sent. */
        public String requestBody;
        /** Null when SAP did not answer at all (timeout, unknown Named Credential...). */
        public Integer statusCode;
        public String body;

        public Boolean isSuccess() {
            return statusCode != null && statusCode >= 200 && statusCode <= 299;
        }

        /** The Integration_Log__c category; no answer at all is a technical error. */
        public String category() {
            return statusCode == null
                ? SAPErrorClassifier.getCategoryLabel(SAPErrorClassifier.ErrorCategory.TECHNICAL)
                : SAPErrorClassifier.classify(statusCode, body);
        }

        /**
         * A failure that may pass by itself, so worth trying again: no answer, 5xx or 429. An
         * authentication or bad-request error would fail the same way again.
         */
        public Boolean mayPass() {
            String category = category();
            return category == SAPErrorClassifier.getCategoryLabel(SAPErrorClassifier.ErrorCategory.TECHNICAL)
                || category == SAPErrorClassifier.getCategoryLabel(SAPErrorClassifier.ErrorCategory.RATE_LIMIT);
        }

        /** The failure log of this call, built through IntegrationLogUtility. Not inserted. */
        public Integration_Log__c failureLog(String integrationName, String className, String methodName,
                                             String message, Id recordId) {
            Integration_Log__c log = IntegrationLogUtility.buildLog(integrationName, className, methodName, DIRECTION, recordId);
            IntegrationLogUtility.populateFailure(log, statusCode, message, body);
            log.API_CalloutRequestBody__c = IntegrationLogUtility.fit(
                METHOD + ' ' + endpoint + (String.isBlank(requestBody) ? '' : ' ' + requestBody),
                Integration_Log__c.API_CalloutRequestBody__c);
            return log;
        }
    }

    /** The setting of one pull, e.g. "Inventory". Null when there is no such record. */
    public static SAP_Interface_Setting__mdt setting(String developerName) {
        if (Test.isRunningTest()) {
            return settingsInTest.get(developerName);
        }
        return SAP_Interface_Setting__mdt.getInstance(developerName);
    }

    /**
     * Calls the setting's path with the parameters as a JSON body. Never throws: a call that gets
     * no answer comes back with a null status code and the error as body.
     */
    public static Response send(SAP_Interface_Setting__mdt setting, Map<String, Object> parameters, Integer timeoutMs) {
        Response result = new Response();
        result.endpoint = 'callout:' + setting.Named_Credential__c + setting.Path__c;
        result.requestBody = JSON.serialize(parameters == null ? new Map<String, Object>() : parameters);

        HttpRequest request = new HttpRequest();
        request.setEndpoint(result.endpoint);
        request.setMethod(METHOD);
        request.setHeader('Content-Type', 'application/json');
        request.setHeader('Accept', 'application/json');
        request.setBody(result.requestBody);
        request.setTimeout(Math.max(1000, Math.min(120000, timeoutMs)));
        try {
            HttpResponse response = new Http().send(request);
            result.statusCode = response.getStatusCode();
            result.body = response.getBody();
        } catch (Exception ex) {
            result.body = ex.getTypeName() + ': ' + ex.getMessage();
        }
        return result;
    }

    /** A date as SAP takes it in a request (DATE_FORMAT). */
    public static String format(Date value) {
        return format(value, DATE_FORMAT);
    }

    /**
     * Up to count items from start on: the part of SAP's answer one transaction saves. A large
     * answer is saved part by part, each in its own queueable, so no transaction runs out of limits.
     */
    public static List<Object> slice(List<Object> items, Integer start, Integer count) {
        List<Object> part = new List<Object>();
        for (Integer i = start; i < items.size() && part.size() < count; i++) {
            part.add(items[i]);
        }
        return part;
    }

    /**
     * The wait before each retry, from the setting's Retry Delays (Minutes), e.g. "1,5,10": three
     * retries, after 1, 5 and 10 minutes. Blank means no retries. Each wait is kept within 1 to 10
     * minutes, and entries that are not whole numbers are skipped.
     */
    public static List<Integer> retryDelays(String setting) {
        List<Integer> delays = new List<Integer>();
        if (String.isBlank(setting)) {
            return delays;
        }
        for (String entry : setting.split(',')) {
            String value = entry.trim();
            if (value.isNumeric()) {
                delays.add(Math.min(MAX_DELAY_MINUTES, Math.max(1, Integer.valueOf(value))));
            }
        }
        return delays;
    }

    /**
     * The list in SAP's answer: a JSON array, or an object holding it in listKey, "value" (OData v4)
     * or "d.results" (OData v2). Throws a JSONException when there is no list.
     */
    public static List<Object> items(String body, String listKey) {
        Object root = JSON.deserializeUntyped(body);
        Object items = root;
        if (root instanceof Map<String, Object>) {
            Map<String, Object> wrapper = (Map<String, Object>) root;
            if (wrapper.containsKey(listKey)) {
                items = wrapper.get(listKey);
            } else if (wrapper.containsKey('value')) {
                items = wrapper.get('value');
            } else if (wrapper.get('d') instanceof Map<String, Object>) {
                items = ((Map<String, Object>) wrapper.get('d')).get('results');
            }
        }
        if (!(items instanceof List<Object>)) {
            throw new JSONException('no list of ' + listKey + ' found.');
        }
        return (List<Object>) items;
    }

    /** A date in the given pattern, e.g. "yyyy-MM-dd" or "dd.MM.yyyy". */
    public static String format(Date value, String pattern) {
        return Datetime.newInstance(value, Time.newInstance(0, 0, 0, 0)).format(pattern);
    }

    /**
     * A date as SAP sends it, pulled or pushed: dd.MM.yyyy (agreed with SAP), yyyy-MM-dd (a time after
     * it is ignored), yyyyMMdd (SAP's DATS) or OData's /Date(milliseconds)/. Blank is null. Anything
     * else, or a day that does not exist such as 31.02.2026, throws an IllegalArgumentException.
     */
    public static Date parseDate(Object value) {
        if (value == null || String.isBlank(String.valueOf(value))) {
            return null;
        }
        String raw = String.valueOf(value).trim();
        if (raw.startsWith('/Date(')) {
            return Datetime.newInstance(Long.valueOf(raw.substringBetween('(', ')').split('[+-]')[0])).dateGmt();
        }
        List<String> parts;
        if (Pattern.matches('\\d{1,2}\\.\\d{1,2}\\.\\d{4}', raw)) {
            List<String> dayFirst = raw.split('\\.');
            parts = new List<String>{ dayFirst[2], dayFirst[1], dayFirst[0] };
        } else if (Pattern.matches('\\d{8}', raw)) {
            parts = new List<String>{ raw.left(4), raw.mid(4, 2), raw.right(2) };
        } else if (Pattern.matches('\\d{4}-\\d{2}-\\d{2}.*', raw)) {
            parts = raw.left(10).split('-');
        } else {
            throw new IllegalArgumentException('Not a date: ' + raw + '. Use dd.MM.yyyy or yyyy-MM-dd.');
        }
        Integer year = Integer.valueOf(parts[0]);
        Integer month = Integer.valueOf(parts[1]);
        Integer day = Integer.valueOf(parts[2]);
        if (month < 1 || month > 12 || day < 1 || day > Date.daysInMonth(year, month)) {
            throw new IllegalArgumentException('Not a date: ' + raw + '.');
        }
        return Date.newInstance(year, month, day);
    }
}