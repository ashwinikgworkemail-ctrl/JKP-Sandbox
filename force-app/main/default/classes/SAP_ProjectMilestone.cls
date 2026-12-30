/**
 * Inbound SAP API for project milestones: POST or PUT /services/apexrest/api/SAP?type=milestone.
 *
 * SAP sends {"requestId": "...", "projectMilestones": [ { ... }, ... ]}, each milestone with:
 *   projectMilestoneId    SAP milestone number (MLST_ZAEHL), the key   -> SAP_Milestone_No__c
 *   projectId             sales organization, e.g. 5015                -> Project__c (by Project_Code__c)
 *                                                                         and Sales_Organization__c
 *   companyId             company code                                 -> Company__c (by Company_Code__c)
 *   projectMilestoneName  milestone name (MLTX)                        -> Name
 *   installmentPercentage share of the price billed (FPROZ), 0 to 100  -> Installment_Percentage__c
 *   displaySequence       order of the milestone                       -> Installment_Sequence__c
 *   completionDate        dd.MM.yyyy or yyyy-MM-dd; null until the     -> Completion_Date__c
 *                         milestone is complete
 * This is the payload SAP accepted on 2026-12-15. It has no distribution channel: Distribution_Channel__c
 * is left as it is (blank = the milestone applies to every channel).
 * Keys are matched ignoring case. Every key is required and must have a value, except completionDate,
 * which must be sent but may be null.
 *
 * A milestone is created when its number is new and updated when it exists, whether SAP uses POST or
 * PUT: a message SAP sends twice, or a create after an update, does no harm. A completionDate that
 * changes (filled, moved or cleared) moves the due dates of the bookings' installments
 * (PaymentScheduleMasterTriggerHandler).
 *
 * The answer lists each milestone's outcome: 200 when all saved, 207 when some failed, 400 when the
 * request itself is wrong, 500 on an unexpected error. Failures are written to Integration_Log__c.
 */
public without sharing class SAP_ProjectMilestone {

    public static final String LIST_KEY = 'projectMilestones';
    /** Keys that must carry a value, in the order they are checked. */
    private static final List<String> REQUIRED_VALUES = new List<String>{
        'projectMilestoneId', 'projectId', 'companyId', 'projectMilestoneName', 'installmentPercentage',
        'displaySequence'
    };

    public class MilestoneException extends Exception {}

    public class ResultItem {
        public String projectMilestoneId;
        public Boolean success = false;
        public Boolean created;
        public String message;
        public String recordId;

        ResultItem(String projectMilestoneId) {
            this.projectMilestoneId = projectMilestoneId;
        }

        void fail(String message) {
            this.success = false;
            this.message = message;
        }
    }

    public class ResponseBody {
        public Boolean success;
        public String message;
        public String requestId;
        public Integer totalRecords;
        public Integer successCount;
        public Integer failureCount;
        public List<ResultItem> results;
    }

    public class Result {
        public Integer statusCode;
        public ResponseBody body;

        Result(Integer statusCode, ResponseBody body) {
            this.statusCode = statusCode;
            this.body = body;
        }
    }

    /** One milestone as read from the request, before it is saved. */
    private class Pending {
        Integer index;
        Map<String, Object> values;
        String milestoneNo;
        String salesOrganization;
        String companyCode;
        Payment_Schedule_Master__c record = new Payment_Schedule_Master__c();
    }

    public static Result process(String requestBody) {
        String requestId;
        try {
            if (String.isBlank(requestBody)) {
                throw new IllegalArgumentException('Request body is required.');
            }
            Object root = JSON.deserializeUntyped(requestBody);
            if (!(root instanceof Map<String, Object>)) {
                throw new IllegalArgumentException('Request body must be a JSON object.');
            }
            Map<String, Object> request = lowerKeys((Map<String, Object>) root);
            requestId = text(request.get('requestid'));
            if (requestId == null) {
                throw new IllegalArgumentException('requestId is required.');
            }
            Object milestones = request.get(LIST_KEY.toLowerCase());
            if (!(milestones instanceof List<Object>) || ((List<Object>) milestones).isEmpty()) {
                throw new IllegalArgumentException(LIST_KEY + ' is required and must not be empty.');
            }
            return save(requestId, (List<Object>) milestones, requestBody);
        } catch (JSONException jsonEx) {
            logError('process', jsonEx, requestBody);
            return failure(400, requestId, 'Request body is not valid JSON.');
        } catch (IllegalArgumentException argEx) {
            logError('process', argEx, requestBody);
            return failure(400, requestId, argEx.getMessage());
        } catch (Exception ex) {
            logError('process', ex, requestBody);
            return failure(500, requestId, 'Internal server error.');
        }
    }

    private static Result save(String requestId, List<Object> items, String requestBody) {
        List<ResultItem> results = new List<ResultItem>();
        List<Pending> pending = new List<Pending>();
        Set<String> seen = new Set<String>();

        for (Integer i = 0; i < items.size(); i++) {
            Map<String, Object> values = items[i] instanceof Map<String, Object>
                ? lowerKeys((Map<String, Object>) items[i]) : null;
            ResultItem result = new ResultItem(values == null ? null : text(values.get('projectmilestoneid')));
            results.add(result);

            if (values == null) {
                result.fail('Milestone must be a JSON object.');
                continue;
            }
            Pending milestone = new Pending();
            milestone.index = i;
            milestone.values = values;
            String error = read(milestone);
            if (error != null) {
                result.fail(error);
                continue;
            }
            if (!seen.add(milestone.milestoneNo.toLowerCase())) {
                result.fail('projectMilestoneId appears more than once in this request.');
                continue;
            }
            pending.add(milestone);
        }

        link(pending, results);
        upsertMilestones(pending, results);
        return result(requestId, results, requestBody);
    }

    /** Reads one milestone's values into its record; returns what is wrong with it, or null. */
    private static String read(Pending milestone) {
        Map<String, Object> values = milestone.values;
        Payment_Schedule_Master__c record = milestone.record;

        // Every field is required. completionDate must be sent, but as null until the milestone is complete.
        for (String key : REQUIRED_VALUES) {
            if (text(values.get(key.toLowerCase())) == null) {
                return key + ' is required.';
            }
        }
        if (!values.containsKey('completiondate')) {
            return 'completionDate is required (null until the milestone is complete).';
        }

        milestone.milestoneNo = text(values.get('projectmilestoneid'));
        milestone.salesOrganization = text(values.get('projectid'));
        milestone.companyCode = text(values.get('companyid'));

        record.SAP_Milestone_No__c = milestone.milestoneNo;
        record.Sales_Organization__c = milestone.salesOrganization;
        record.Name = text(values.get('projectmilestonename')).abbreviate(80);

        try {
            Decimal percentage = toDecimal(values.get('installmentpercentage'), 'installmentPercentage');
            if (percentage < 0 || percentage > 100) {
                return 'installmentPercentage must be between 0 and 100.';
            }
            record.Installment_Percentage__c = percentage;
            record.Installment_Sequence__c = toDecimal(values.get('displaysequence'), 'displaySequence');
            record.Completion_Date__c = toDate(values.get('completiondate'));
        } catch (IllegalArgumentException argEx) {
            return argEx.getMessage();
        }
        return null;
    }

    /**
     * Points each milestone at its project (by sales organization) and company. A milestone whose
     * project or company is not in Salesforce fails here.
     */
    private static void link(List<Pending> pending, List<ResultItem> results) {
        Set<String> projectCodes = new Set<String>();
        Set<String> companyCodes = new Set<String>();
        for (Pending milestone : pending) {
            projectCodes.add(milestone.salesOrganization);
            companyCodes.add(milestone.companyCode);
        }

        Map<String, Id> projects = new Map<String, Id>();
        for (Project__c project : [SELECT Id, Project_Code__c FROM Project__c
                                   WHERE Project_Code__c IN :projectCodes WITH SYSTEM_MODE]) {
            projects.put(project.Project_Code__c.toLowerCase(), project.Id);
        }
        Map<String, Id> companies = new Map<String, Id>();
        for (Company__c company : [SELECT Id, Company_Code__c FROM Company__c
                                   WHERE Company_Code__c IN :companyCodes WITH SYSTEM_MODE]) {
            companies.put(company.Company_Code__c.toLowerCase(), company.Id);
        }

        for (Integer i = pending.size() - 1; i >= 0; i--) {
            Pending milestone = pending[i];
            ResultItem result = results[milestone.index];

            Id projectId = projects.get(milestone.salesOrganization.toLowerCase());
            if (projectId == null) {
                result.fail('No Project found with Project Code (sales organization) ' + milestone.salesOrganization + '.');
                pending.remove(i);
                continue;
            }
            Id companyId = companies.get(milestone.companyCode.toLowerCase());
            if (companyId == null) {
                result.fail('No Company found with Company Code ' + milestone.companyCode + '.');
                pending.remove(i);
                continue;
            }
            milestone.record.Project__c = projectId;
            milestone.record.Company__c = companyId;
        }
    }

    private static void upsertMilestones(List<Pending> pending, List<ResultItem> results) {
        if (pending.isEmpty()) {
            return;
        }
        List<Payment_Schedule_Master__c> records = new List<Payment_Schedule_Master__c>();
        for (Pending milestone : pending) {
            records.add(milestone.record);
        }
        List<Database.UpsertResult> saved = Database.upsert(records, Payment_Schedule_Master__c.SAP_Milestone_No__c,
            false, AccessLevel.SYSTEM_MODE);

        for (Integer i = 0; i < saved.size(); i++) {
            ResultItem result = results[pending[i].index];
            if (saved[i].isSuccess()) {
                result.success = true;
                result.created = saved[i].isCreated();
                result.recordId = saved[i].getId();
                result.message = saved[i].isCreated() ? 'Milestone created.' : 'Milestone updated.';
                continue;
            }
            List<String> messages = new List<String>();
            for (Database.Error error : saved[i].getErrors()) {
                messages.add(error.getMessage());
            }
            result.fail(messages.isEmpty() ? 'Save failed.' : String.join(messages, '; '));
        }
    }

    private static Result result(String requestId, List<ResultItem> results, String requestBody) {
        List<String> failures = new List<String>();
        for (ResultItem item : results) {
            if (!item.success) {
                failures.add(item.projectMilestoneId + ': ' + item.message);
            }
        }

        ResponseBody body = new ResponseBody();
        body.requestId = requestId;
        body.results = results;
        body.totalRecords = results.size();
        body.failureCount = failures.size();
        body.successCount = results.size() - failures.size();
        body.success = failures.isEmpty();

        if (failures.isEmpty()) {
            body.message = 'Milestones saved successfully.';
            return new Result(200, body);
        }
        body.message = 'Milestones saved with some failures.';
        String summary = 'Milestones failed for ' + failures.size() + ' of ' + results.size() + ' record(s): '
            + String.join(failures, ' | ');
        logError('process', new MilestoneException(summary.abbreviate(255)), requestBody);
        return new Result(207, body);
    }

    private static Result failure(Integer statusCode, String requestId, String message) {
        ResponseBody body = new ResponseBody();
        body.success = false;
        body.requestId = requestId;
        body.message = message;
        return new Result(statusCode, body);
    }

    private static Map<String, Object> lowerKeys(Map<String, Object> values) {
        Map<String, Object> lowered = new Map<String, Object>();
        for (String key : values.keySet()) {
            lowered.put(key.toLowerCase(), values.get(key));
        }
        return lowered;
    }

    private static String text(Object value) {
        return value == null || String.isBlank(String.valueOf(value)) ? null : String.valueOf(value).trim();
    }

    private static Decimal toDecimal(Object value, String key) {
        String raw = text(value);
        if (raw == null) {
            return null;
        }
        try {
            return Decimal.valueOf(raw.removeEnd('%').trim());
        } catch (Exception ex) {
            throw new IllegalArgumentException(key + ' must be a number.');
        }
    }

    private static Date toDate(Object value) {
        try {
            return SAPCallout.parseDate(value);
        } catch (Exception ex) {
            throw new IllegalArgumentException('completionDate must be a valid date in dd.MM.yyyy or yyyy-MM-dd format.');
        }
    }

    private static void logError(String apexMethodName, Exception ex, String requestBody) {
        try {
            IntegrationLogUtility.captureError('SAP_ProjectMilestone', apexMethodName, ex, requestBody, 'SAP - SFDC');
        } catch (Exception loggingEx) {
            System.debug(LoggingLevel.ERROR, 'SAP_ProjectMilestone.' + apexMethodName + ' failed to write integration log: ' + loggingEx.getMessage());
        }
    }
}