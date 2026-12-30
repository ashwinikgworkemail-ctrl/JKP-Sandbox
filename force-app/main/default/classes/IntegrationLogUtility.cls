public class IntegrationLogUtility {
    
    public static void captureError(String className, String methodName, Exception ex, string JSONbody , String direction){
        //string JSONbody = '';
        if(Label.Integration_Log == 'True'){
        Integration_Log__c newException = createError(className, methodName, ex, JSONbody , direction); 
        try{
            System.debug('newException-->'+newException);
            insert newException;
        }catch(Exception e){
            System.debug('error' + e.getMessage());
    }
        }
        
    }
    
    private static Integration_Log__c createError(String className, String methodName, Exception ex, String JSONbody , String direction){
        
            // Every value is cut to its field's size. One over-long value - a large SAP payload,
            // say - made the insert fail, and the failure was only debug-logged, so the error
            // that most needed a log was the one that lost it.
            Integration_Log__c result 		= new Integration_Log__c();
            result.Class_Name__c 		= fit(className, Integration_Log__c.Class_Name__c);
            result.Method_Name__c 		= fit(methodName, Integration_Log__c.Method_Name__c);
            result.Error_Message__c 	= fit(ex.getMessage(), Integration_Log__c.Error_Message__c);
            result.Error_Stack_Trace__c	= fit(ex.getStackTraceString(), Integration_Log__c.Error_Stack_Trace__c);
            result.Error_Line_No__c		= ex.getLineNumber();
            result.Error_Type__c		= fit(ex.getTypeName(), Integration_Log__c.Error_Type__c);
            result.Integration_Direction__c = direction;
            if (JSONbody != null) {
                result.API_JSON_body__c = fit(JSONbody, Integration_Log__c.API_JSON_body__c);
            }
            return result;
        }

    /** The value, cut to the field's length if it is longer. */
    public static String fit(String value, Schema.SObjectField field) {
        if (value == null) {
            return null;
        }
        Integer maxLength = field.getDescribe().getLength();
        return maxLength > 0 && value.length() > maxLength ? value.left(maxLength) : value;
    }

    public static Integration_Log__c startLog(String integrationName,String className,String methodName,String direction) {
        Integration_Log__c log = new Integration_Log__c();
        log.Integration_Name__c = integrationName;
        log.Class_Name__c = className;
        log.Method_Name__c = methodName;
        log.Integration_Direction__c = direction;
        log.Status__c = 'In Progress';
        
        insert log;
        return log;
    }

    public static void logSuccess(Integration_Log__c log,Integer statusCode,String requestBody,String responseBody) {
        log.Status__c = 'Success';
     
        log.Status_Code__c = String.valueOf(statusCode);
        log.API_CalloutRequestBody__c = requestBody;
        if(responseBody != null && responseBody.length() > 131071){
            responseBody = responseBody.substring(0,131071);
        }
        
        log.API_CalloutResponseBody__c = responseBody;
        update log;
    }

    public static void logFailure(Integration_Log__c log,Integer statusCode,Exception ex,String requestBody,String responseBody) {
        log.Status__c = 'Failed';
        
        log.Status_Code__c = String.valueOf(statusCode);
        log.API_CalloutRequestBody__c = requestBody;

        

        if(responseBody != null && responseBody.length() > 131071){
            responseBody = responseBody.substring(0,131071);
        }

        log.API_CalloutResponseBody__c = responseBody;
       
        update log;

        // Integration_Exception__c ie = new Integration_Exception__c();
        // ie.Integration_Log__c = log.Id;
        // ie.Error_Message__c = ex.getMessage();
        // ie.Stack_Trace__c = ex.getStackTraceString();
        // ie.Error_Line_No__c = ex.getLineNumber();
        // ie.Error_Type__c = ex.getTypeName();
        // insert ie;
    }

    public static Integration_Log__c buildLog(
        String integrationName,
        String className,
        String methodName,
        String direction,
        String recordId
    ) {
        Integration_Log__c log = new Integration_Log__c();
        log.Integration_Name__c = integrationName;
        log.Class_Name__c = className;
        log.Method_Name__c = methodName;
        log.Integration_Direction__c = direction;
        log.Status__c = 'In Progress';
        log.RecordId__c = recordId;
        return log;
    }

    public static void populateSuccess(Integration_Log__c log,Integer statusCode,String requestBody,String responseBody) {
      if(statusCode == 200 || statusCode == 201){
         log.Status__c = 'Success';
        }
        log.Status_Code__c = String.valueOf(statusCode);
        if(responseBody != null){
            Integer maxLength = 131071;
            log.API_CalloutResponseBody__c = responseBody.length() > maxLength ? responseBody.substring(0, maxLength) : responseBody;
        }
        
    }

    public static void populateFailure(Integration_Log__c log,Integer statusCode,String error,String responseBody) {
        System.debug('log-->'+log);
        System.debug('statusCode-->'+statusCode);
        System.debug('error-->'+error);
        System.debug('responseBody-->'+responseBody);
        if(statusCode != 200 && statusCode != 201){
            log.Status__c = 'Failed';
        }
        else{
            log.Status__c = 'Success'; 
        }
        // No status code at all (timeout, no connection) is a technical failure; the classifier
        // needs a number to compare.
        log.Status_Code__c = statusCode == null ? null : String.valueOf(statusCode);
        String category = statusCode == null
            ? SAPErrorClassifier.getCategoryLabel(SAPErrorClassifier.ErrorCategory.TECHNICAL)
            : SAPErrorClassifier.classify(statusCode, responseBody);
        log.Error_Category__c = category;
        if(responseBody != null){
            Integer maxLength = 131071;
            log.API_CalloutResponseBody__c = responseBody.length() > maxLength ? responseBody.substring(0, maxLength) : responseBody;
        }

        
        String finalError = error;
        if (String.isNotBlank(responseBody)) {
            try {
            Map<String, Object> parsed =
                (Map<String, Object>) JSON.deserializeUntyped(responseBody);

            if (parsed.containsKey('error')) {
                Map<String, Object> err =
                    (Map<String, Object>) parsed.get('error');

                if (err.containsKey('message')) {
                    Map<String, Object> msg =
                        (Map<String, Object>) err.get('message');

                    finalError = String.valueOf(msg.get('value'));
                }
            }
        } catch (Exception e) {
            // Ignore parsing issues, fallback to raw error
        }
        }
        log.Error_Message__c = fit(finalError, Integration_Log__c.Error_Message__c);
    }

    /**
     * A failure that is not an HTTP error: a record SAP sent that could not be saved, or an answer
     * that could not be read. Marks the log Failed, with the category, the message and the payload.
     */
    public static void populateError(Integration_Log__c log, String category, String message, String payload) {
        log.Status__c = 'Failed';
        log.Error_Category__c = category;
        log.Error_Message__c = fit(message, Integration_Log__c.Error_Message__c);
        log.API_JSON_body__c = fit(payload, Integration_Log__c.API_JSON_body__c);
    }

    /**
     * Inserts logs made with buildLog in a single statement, so a job that saves records in bulk can
     * log many failures without running into the DML limit. Like captureError, it follows the
     * Integration_Log label and never throws: a log that cannot be saved must not undo the work it
     * describes.
     */
    public static void insertLogs(List<Integration_Log__c> logs) {
        if (logs == null || logs.isEmpty() || Label.Integration_Log != 'True') {
            return;
        }
        try {
            Database.insert(logs, false, AccessLevel.SYSTEM_MODE);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'IntegrationLogUtility.insertLogs failed: ' + e.getMessage());
        }
    }

}