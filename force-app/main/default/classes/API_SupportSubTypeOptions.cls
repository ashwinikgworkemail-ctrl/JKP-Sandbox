@RestResource(urlMapping='/api/support-sub-type-options')
global without sharing class API_SupportSubTypeOptions {
    @HttpGet
    global static void getSupportSubTypeOptions() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        Map<String, Object> responseMap = new Map<String, Object>();
        try {
            List<Utility.PicklistOption> supportSubTypeOptions =Utility.getPicklistValues('Case','Sub_Type__c');
            if (supportSubTypeOptions.isEmpty()) {
                responseMap.put('status', 'error');
                responseMap.put('message','No Sub Type Options found.');
                responseMap.put('supportSubTypeOptions',new List<Utility.PicklistOption>());
                res.statusCode = 404;
            } else {
                responseMap.put('status', 'success');
                responseMap.put('message','Sub Type Options fetched successfully');
                responseMap.put('supportSubTypeOptions',supportSubTypeOptions);
                res.statusCode = 200;
            }
            res.responseBody = Blob.valueOf(JSON.serializePretty(responseMap));
        } catch (Exception ex) {
            IntegrationLogUtility.captureError('API_SupportSubTypeOptions','getSupportSubTypeOptions',ex,null,'SFA - SFDC');
            responseMap.put('status', 'error');
            responseMap.put('message','Internal Server Error');
            responseMap.put('supportSubTypeOptions',new List<Utility.PicklistOption>());
            res.statusCode = 500;
            res.responseBody = Blob.valueOf(JSON.serializePretty(responseMap));
        }
    }
}