@RestResource(urlMapping='/api/v1/create-website-lead')
global without sharing class API_CreateWebsiteLead {

    private static final String LEAD_SOURCE = 'Digital';
    private static final String LEAD_SUB_SOURCE = 'Website Forms';

    private static final Pattern EMAIL_PATTERN = Pattern.compile('^[\\w.+-]+@[\\w-]+\\.[a-zA-Z]{2,}$');
    private static final Pattern PHONE_PATTERN = Pattern.compile('^\\+?[0-9\\s\\-()]+$');
    private static final Pattern COUNTRY_CODE_PATTERN = Pattern.compile('^\\+?[0-9]{1,4}$');

    // Field limits - adjust Subject/Message to match your custom field definitions
    private static final Integer MIN_NAME_LENGTH = 3;
    private static final Integer MAX_NAME_LENGTH = 80;       // Lead.LastName
    private static final Integer MAX_EMAIL_LENGTH = 80;      // Lead.Email
    private static final Integer MAX_PHONE_LENGTH = 40;      // Lead.Phone

    @HttpPost
    global static void createWebsiteLead() {
        RestResponse response = RestContext.response;
        if (response == null) {
            return;
        }
        response.addHeader('Content-Type', 'application/json');
        try {
            WebsiteLeadResponse result = createLead(RestContext.request);
            response.statusCode = result.statusCode;
            response.responseBody = Blob.valueOf(JSON.serialize(result));
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'API_CreateWebsiteLead error: ' + e.getMessage() + ' | line ' + e.getLineNumber());
            logError('createWebsiteLead', e);
            response.statusCode = 500;
            response.responseBody = Blob.valueOf(JSON.serialize(buildResponse(
                false,
                500,
                'An unexpected error occurred while creating the Lead.',
                null,
                new List<String>{ e.getTypeName() + ': ' + e.getMessage() }
            )));
        }
    }

    private static WebsiteLeadResponse createLead(RestRequest request) {

        // 0. Parse request body
        if (request == null || request.requestBody == null || String.isBlank(request.requestBody.toString())) {
            return badRequest('Request body is required.');
        }

        WebsiteLeadRequest input;
        try {
            input = (WebsiteLeadRequest) JSON.deserialize(request.requestBody.toString(), WebsiteLeadRequest.class);
        } catch (Exception e) {
            return buildResponse(false, 400, 'Invalid request body.', null,
                new List<String>{ 'JSON parse error: ' + e.getMessage() });
        }
        if (input == null) {
            return badRequest('Request body is required.');
        }

        // Collect all validation errors so the caller sees everything in one response
        List<String> errors = new List<String>();

        // 1. Name
        String fullName = clean(input.fullName);
        if (String.isBlank(fullName)) {
            errors.add('fullName is required.');
        } else if (fullName.length() < MIN_NAME_LENGTH) {
            errors.add('Please enter a valid Lead Name (minimum ' + MIN_NAME_LENGTH + ' characters).');
        } else if (fullName.length() > MAX_NAME_LENGTH) {
            errors.add('fullName cannot exceed ' + MAX_NAME_LENGTH + ' characters.');
        }

        // 2. Phone + country code
        String phone = clean(input.phone);
        String countryCode = clean(input.countryCode);
        String fullPhone;
        if (String.isBlank(phone)) {
            errors.add('phone is required.');
        } else {
            Boolean phoneOk = true;
            if (!PHONE_PATTERN.matcher(phone).matches()) {
                errors.add('phone contains invalid characters.');
                phoneOk = false;
            }
            if (String.isNotBlank(countryCode) && !COUNTRY_CODE_PATTERN.matcher(countryCode).matches()) {
                errors.add('countryCode is invalid. Example: +91');
                phoneOk = false;
            }
            if (phoneOk) {
                // Don't double-prefix if the phone already carries its own '+' prefix
                fullPhone = (String.isBlank(countryCode) || phone.startsWith('+')) ? phone : countryCode + phone;
                if (fullPhone.length() > MAX_PHONE_LENGTH) {
                    errors.add('phone cannot exceed ' + MAX_PHONE_LENGTH + ' characters.');
                }
            }
        }

        // 3. Email (optional)
        String email = clean(input.email);
        if (String.isNotBlank(email)) {
            if (email.length() > MAX_EMAIL_LENGTH) {
                errors.add('email cannot exceed ' + MAX_EMAIL_LENGTH + ' characters.');
            } else if (!EMAIL_PATTERN.matcher(email).matches()) {
                errors.add('Please provide a valid email.');
            }
        }

        // 4. Subject / Message (optional)
        String subject = clean(input.subject);
        String message = clean(input.message);

        // 5. Project (required)
        String projectName = clean(input.project);
        if (String.isBlank(projectName)) {
            errors.add('project is required.');
        }

        if (!errors.isEmpty()) {
            return buildResponse(false, 400, errors[0], null, errors);
        }

        // 6. Project lookup (LIMIT 2 so duplicate names are detected)
        List<Project__c> matchedProjects = [
            SELECT Id, Name
            FROM Project__c
            WHERE Name = :projectName AND Active__c = true   WITH SYSTEM_MODE
            LIMIT 2
        ];
        if (matchedProjects.isEmpty()) {
            return buildResponse(false, 404, 'Project not found.', null,
                new List<String>{ 'No active project found with name: ' + projectName });
        }
        if (matchedProjects.size() > 1) {
            return buildResponse(false, 409, 'Multiple active projects found with this name.', null,
                new List<String>{ 'Project name is not unique: ' + projectName });
        }
        Project__c project = matchedProjects[0];

        // 7. Build Lead
        String company = fullName + ' - ' + project.Name;

        Lead newLead = new Lead();
        newLead.LastName = fullName;
        newLead.Company = company;
        newLead.Phone = fullPhone;
        newLead.Project__c = project.Id;
        newLead.LeadSource = LEAD_SOURCE;
        newLead.Lead_Sub_Source__c = LEAD_SUB_SOURCE;
        if (String.isNotBlank(email)) {
            newLead.Email = email;
        }
        if (String.isNotBlank(subject)) {
            newLead.Website_Subject__c = subject;
        }
        if (String.isNotBlank(message)) {
            newLead.Website_Message__c = message;
        }

        // 8. Insert
        try {
            Database.insert(newLead, AccessLevel.SYSTEM_MODE);
        } catch (DmlException dmlEx) {
            System.debug(LoggingLevel.ERROR, 'Lead insertion failed: ' + dmlEx.getMessage());
            logError('createLead', dmlEx);
            List<String> dmlErrors = new List<String>();
            for (Integer i = 0; i < dmlEx.getNumDml(); i++) {
                String fieldInfo = (dmlEx.getDmlFieldNames(i) != null && !dmlEx.getDmlFieldNames(i).isEmpty())
                    ? ' [' + String.join(dmlEx.getDmlFieldNames(i), ', ') + ']'
                    : '';
                dmlErrors.add(dmlEx.getDmlMessage(i) + fieldInfo);
            }
            if (dmlErrors.isEmpty()) {
                dmlErrors.add(dmlEx.getMessage());
            }
            return buildResponse(false, 400, 'Lead could not be created: ' + dmlErrors[0], null, dmlErrors);
        }

        // 9. Re-query for the response
        List<Lead> insertedLeads = [
            SELECT Id, Name, Company, Email, Phone, Status, LeadSource, Lead_Sub_Source__c,
                   Project__c, Website_Subject__c, Website_Message__c, CreatedDate
            FROM Lead
            WHERE Id = :newLead.Id
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (insertedLeads.isEmpty()) {
            // Insert succeeded, so don't report failure - return what we have
            WebsiteLeadData fallback = new WebsiteLeadData();
            fallback.leadId = String.valueOf(newLead.Id);
            fallback.projectId = String.valueOf(project.Id);
            fallback.projectName = project.Name;
            return buildResponse(true, 201, 'Website Lead created successfully.', fallback, null);
        }
        Lead insertedLead = insertedLeads[0];

        WebsiteLeadData data = new WebsiteLeadData();
        data.leadId = String.valueOf(insertedLead.Id);
        data.leadName = insertedLead.Name;
        data.company = insertedLead.Company;
        data.email = insertedLead.Email;
        data.phone = insertedLead.Phone;
        data.projectId = String.valueOf(project.Id);
        data.projectName = project.Name;
        data.leadSource = insertedLead.LeadSource;
        data.leadSubSource = insertedLead.Lead_Sub_Source__c;
        data.subject = insertedLead.Website_Subject__c;
        data.message = insertedLead.Website_Message__c;
        data.status = insertedLead.Status;
        return buildResponse(true, 201, 'Website Lead created successfully.', data, null);
    }

    // Trims a string; returns null when the input is null or blank
    private static String clean(String value) {
        return String.isBlank(value) ? null : value.trim();
    }

    // Error logging must never mask the original error
    private static void logError(String methodName, Exception e) {
        try {
            IntegrationLogUtility.captureError('API_CreateWebsiteLead', methodName, e, null, 'WEB - SFDC');
        } catch (Exception logEx) {
            System.debug(LoggingLevel.ERROR, 'Error logging failed: ' + logEx.getMessage());
        }
    }

    private static WebsiteLeadResponse badRequest(String message) {
        return buildResponse(false, 400, message, null, new List<String>{ message });
    }

    private static WebsiteLeadResponse buildResponse(Boolean success, Integer statusCode, String message,
                                                     WebsiteLeadData data, List<String> errors) {
        WebsiteLeadResponse result = new WebsiteLeadResponse();
        result.success = success;
        result.statusCode = statusCode;
        result.message = message;
        result.data = data;
        result.errors = errors;
        return result;
    }

    global class WebsiteLeadRequest {
        public String fullName;
        public String phone;
        public String countryCode;
        public String email;
        public String project;
        public String subject;
        public String message;
    }

    global class WebsiteLeadResponse {
        public Boolean success;
        public Integer statusCode;
        public String message;
        public List<String> errors;
        public WebsiteLeadData data;
    }

    global class WebsiteLeadData {
        public String leadId;
        public String leadName;
        public String company;
        public String email;
        public String phone;
        public String projectId;
        public String projectName;
        public String leadSource;
        public String leadSubSource;
        public String subject;
        public String message;
        public String status;
    }
}