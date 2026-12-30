@RestResource(urlMapping='/api/v2/aml-search-result')
global without sharing class Webhook_AmlSearchResult {

    private static final String CLASS_NAME = 'Webhook_AmlSearchResult';
    private static final String INTEGRATION_NAME = 'Webhook Aml';
    private static final String DIRECTION = 'AML - SFDC';
    private static final String METHOD_NAME = 'AmlSearchResult';

    @HttpPost
    global static void AmlSearchResult() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        String requestBody;
        String responseBody;
        Integration_Log__c logRecord;
        Integer statusCode = 200;
        System.debug('Request ===> ' + req);
        try {
            requestBody = req.requestBody == null? null: req.requestBody.toString();
            System.debug('Solytics AML webhook received.');
            if (String.isNotBlank(requestBody)) {
                saveAMLResults(requestBody);
            }
            String recordId = null;
            if (String.isNotBlank(requestBody)) {
                Map<String, Object> payload =(Map<String, Object>) JSON.deserializeUntyped(requestBody);
                if (payload.containsKey('sfdc_lead_id')) {
                    recordId = String.valueOf(payload.get('sfdc_lead_id'));
                }
            }
            System.debug('requestBody ===> ' + requestBody);
            logRecord = IntegrationLogUtility.buildLog(INTEGRATION_NAME,CLASS_NAME,METHOD_NAME,DIRECTION,recordId);
            logRecord.API_JSON_body__c = requestBody;
            logRecord.API_CalloutRequestBody__c = truncateText(requestBody);


            responseBody = '{"success":true,"message":"Webhook received"}';
            statusCode = 200;

            IntegrationLogUtility.populateSuccess(logRecord,  statusCode,  requestBody,  responseBody);
           // saveLogSafely(logRecord);
            res.statusCode = statusCode;
            res.addHeader('Content-Type', 'application/json');
            res.responseBody = Blob.valueOf(responseBody);
        } catch (Exception e) {
            statusCode = 500;
            responseBody = '{"success":false,"message":"Webhook processing failed"}';
            System.debug('AML webhook error: ' + e.getMessage());
            System.debug('AML webhook stack trace: ' + e.getStackTraceString());
            try {
                if (logRecord == null) {
                    logRecord = IntegrationLogUtility.buildLog(INTEGRATION_NAME,CLASS_NAME,METHOD_NAME,DIRECTION, null);
                }

                logRecord.Status__c = 'Failed';
                logRecord.Status_Code__c = String.valueOf(statusCode);
                logRecord.API_JSON_body__c = truncateText(requestBody);
                logRecord.API_CalloutRequestBody__c =truncateText(requestBody);
                logRecord.API_CalloutResponseBody__c = truncateText(responseBody);
                logRecord.Error_Message__c = e.getMessage();
                logRecord.Error_Stack_Trace__c =e.getStackTraceString();
                logRecord.Error_Line_No__c = e.getLineNumber();
                logRecord.Error_Type__c = e.getTypeName();
                saveLogSafely(logRecord);

            } catch (Exception loggingException) {
                System.debug('Unable to create AML failure log: ' + loggingException.getMessage());
            }

            res.statusCode = statusCode;
            res.addHeader('Content-Type', 'application/json');
            res.responseBody = Blob.valueOf(responseBody);
        }
    }

    private static void saveLogSafely(Integration_Log__c logRecord) {
        try {
            System.debug(LoggingLevel.INFO, 'Saving AML Integration Log. Record: ' +JSON.serialize(logRecord));
            Database.SaveResult result;
            if (logRecord.Id == null) {
                result = Database.insert(logRecord,  AccessLevel.SYSTEM_MODE);
            } else {
                Database.SaveResult[] results = Database.update(new List<Integration_Log__c>{ logRecord }, false);
                if (!results.isEmpty()) {
                    result = results[0];
                }
            }
            if (result != null && result.isSuccess()) {
                System.debug('AML Integration Log saved successfully. ID: ' + result.getId());
            } else if (result != null) {
                for (Database.Error err : result.getErrors()) {
                    System.debug( 'AML Integration Log DML failure: ' +err.getStatusCode() + ' - ' +  err.getMessage());
                    System.debug('Fields causing error: ' + err.getFields());
                }
            }
        } catch (Exception e) {
            System.debug('Unexpected error saving AML Integration Log: ' + e.getMessage());

            System.debug('Stack trace: ' + e.getStackTraceString());
        }
    }
    private static String truncateText(String value) {
        if (value == null) {
            return null;
        }
       // Integer maxLength = 131071;
         Integer maxLength = 32000;
        return value.length() > maxLength ? value.substring(0, maxLength) : value;
    }

    public static void saveAMLResults(String responseBody) {

        System.debug( 'AML WEBHOOK BODY: ' + responseBody);
        Map<String, Object> wrapper = (Map<String, Object>) JSON.deserializeUntyped(responseBody);
        Map<String, Object> responseData = (Map<String, Object>) wrapper.get('data');
        System.debug( 'AML RESPONSE DATA: ' + responseData);
        if (responseData == null) {
            System.debug('DATA OBJECT IS NULL');
            return;
        }

        String matchValue = String.valueOf(responseData.get('Match'));
        String searchId = String.valueOf(responseData.get('Search_ID'));

        System.debug('MATCH VALUE: ' + matchValue);
        System.debug('SEARCH ID: ' + searchId);

        if (matchValue != 'YES') {
            System.debug('MATCH IS NOT YES');
            return;
        }

        List<Lead> leadList = [
            SELECT Id, Name, Lead_Search_Id__c, AML_Match__c,
                PEP_Result__c, AMS_Result__c,Risk_Rating__c,Risk_Type__c,MNRL_Result__c
            FROM Lead
            WHERE Lead_Search_Id__c = :searchId
            WITH SYSTEM_MODE   LIMIT 1
        ];

        System.debug('LEAD FOUND: ' + leadList);

        if (leadList.isEmpty()) {
            System.debug('NO LEAD FOUND FOR SEARCH ID: ' + searchId);
            return;
        }

        Lead leadRecord = leadList[0];

        leadRecord.AML_Match__c = matchValue;
        if (responseData.get('Risk_Rating') != null) {
            leadRecord.Risk_Rating__c =
                Decimal.valueOf(String.valueOf(responseData.get('Risk_Rating')));
        }
        if (responseData.get('Risk_Type') != null) {
            leadRecord.Risk_Type__c =String.valueOf(responseData.get('Risk_Type'));
        }
        saveCategory(responseData, 'Sanctions_Result',leadRecord, 'Sanctions_Result__c');
        saveCategory(responseData, 'Sanctions_Country_Result',leadRecord, 'Sanctions_Country_Result__c');
        saveCategory(responseData, 'PEP_Result',leadRecord, 'PEP_Result__c');
        saveCategory(responseData, 'AMS_Result', leadRecord, 'AMS_Result__c');
        saveCategory(responseData, 'Legal_Result', leadRecord, 'Legal_Result__c');
        saveCategory(responseData, 'Corporate_Result',leadRecord, 'Corporate_Result__c');
        saveCategory(responseData, 'MNRL_Result',leadRecord, 'MNRL_Result__c');

        System.debug(LoggingLevel.ERROR,  'LEAD BEFORE UPDATE: ' + JSON.serialize(leadRecord));

        System.debug('MATCH VALUE: ' + matchValue);
        System.debug('SEARCH ID: ' + searchId);
        System.debug('LEAD RECORD: ' + leadRecord);
        System.debug('PEP DATA: ' + responseData.get('PEP_Result'));
        System.debug('AMS DATA: ' + responseData.get('AMS_Result'));

       Database.SaveResult saveResult = Database.update( leadRecord,AccessLevel.SYSTEM_MODE);

        if (saveResult.isSuccess()) {
            System.debug('LEAD UPDATED SUCCESSFULLY: ' + leadRecord.Id);
        } else {
            for (Database.Error err : saveResult.getErrors()) {
                System.debug('LEAD UPDATE ERROR: ' + err.getMessage());
            }
            throw new DmlException('Unable to update Lead AML results.');
        }

        System.debug('LEAD UPDATED SUCCESSFULLY: ' + leadRecord.Id);
    }

    
    private static void saveCategory(Map<String, Object> responseData, String responseKey, Lead leadRecord, String fieldName) {
        Object rawData = responseData.get(responseKey);
        if (rawData == null) {
            return;
        }
        List<Object> results = (List<Object>) rawData;
        if (results.isEmpty()) {
            leadRecord.put(fieldName, null);
            return;
        }

        Map<String, Object> result =(Map<String, Object>) results[0];
        String name = (String) result.get('name');
        Object overallScore;
        Object samsScore = result.get('sams_score');
        if (samsScore != null) {
            Map<String, Object> scoreMap =(Map<String, Object>) samsScore;

            overallScore = scoreMap.get('overall_score');
        }

        if (overallScore == null) {
            overallScore = result.get('overall_score');
        }

        if (overallScore != null) {
        leadRecord.put(
            fieldName,
            String.valueOf(overallScore)
        );
    }
    }

}