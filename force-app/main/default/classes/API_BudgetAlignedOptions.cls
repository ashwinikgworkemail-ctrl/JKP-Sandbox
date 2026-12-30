@RestResource(urlMapping='/api/budget-aligned-options')
global without sharing class API_BudgetAlignedOptions {
    @HttpGet
    global static void getBudgetAlignedOptions() {
        RestRequest req = RestContext.request;
        RestResponse res = RestContext.response;
        Map<String, Object> responseMap = new Map<String, Object>();
        try {
            List<Utility.PicklistOption> budgetAlignedOptions =Utility.getPicklistValues('Lead','Budget_Aligned__c');
            if (budgetAlignedOptions.isEmpty()) {
                responseMap.put('status', 'error');
                responseMap.put('message','No Budget Aligned Options found.');
                responseMap.put('budgetAlignedOptions',new List<Utility.PicklistOption>());
                res.statusCode = 404;
            } else {
                responseMap.put('status', 'success');
                responseMap.put('message','Budget Aligned Options fetched successfully');
                responseMap.put('budgetAlignedOptions',budgetAlignedOptions);
                res.statusCode = 200;
            }
            res.responseBody = Blob.valueOf(JSON.serializePretty(responseMap));
        } catch (Exception ex) {
            IntegrationLogUtility.captureError('API_BudgetAlignedOptions','getBudgetAlignedOptions',ex,null,'SFA - SFDC');
            responseMap.put('status', 'error');
            responseMap.put('message','Internal Server Error');
            responseMap.put('budgetAlignedOptions',new List<Utility.PicklistOption>());
            res.statusCode = 500;
            res.responseBody = Blob.valueOf(JSON.serializePretty(responseMap));
        }
    }
}