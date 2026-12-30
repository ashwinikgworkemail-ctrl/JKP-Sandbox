@RestResource(urlMapping='/api/v1/project-categories/*')
global without sharing class API_ProjectCategories {

    @HttpGet
    global static void getProjectCategories() {
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');

        try {
            ResponseWrapper result = buildProjectCategoriesResponse();
            response.statusCode   = result.statusCode;
            response.responseBody = Blob.valueOf(JSON.serialize(result));
        } catch (Exception e) {
            System.debug('Error in API_ProjectCategories.getProjectCategories ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_ProjectCategories', 'getProjectCategories', e, null, 'SFA - SFDC');
            response.statusCode   = 500;
            response.responseBody = Blob.valueOf(JSON.serialize(createResponse(false, 500, 'An unexpected error occurred while retrieving project categories', null)));
        }
    }

    private static ResponseWrapper buildProjectCategoriesResponse() {
        try {
            Integer currentProjectCount  = [SELECT COUNT() FROM Project__c WHERE Project_Status__c != 'upcoming' and Project_Status__c != null WITH SYSTEM_MODE];
            Integer upcomingProjectCount = [SELECT COUNT() FROM Project__c WHERE Project_Status__c = 'upcoming' WITH SYSTEM_MODE];

            Map<String, String> imageUrlByCategory = getCategoryImageUrls();

            Map<String, Object> currentCategory = new Map<String, Object>{
                'title'        => 'Current Projects',
                'imageUrl'     => imageUrlByCategory.get('current'),
                'projectCount' => currentProjectCount,
                'sortOrder'    => 1
            };

            Map<String, Object> upcomingCategory = new Map<String, Object>{
                'title'        => 'Upcoming Projects',
                'imageUrl'     => imageUrlByCategory.get('upcoming'),
                'projectCount' => upcomingProjectCount,
                'sortOrder'    => 2
            };

            DataWrapper data = new DataWrapper();
            data.categories = new List<Map<String, Object>>{ currentCategory, upcomingCategory };

            return createResponse(true, 200, 'Project categories retrieved successfully', data);
        } catch (Exception e) {
            System.debug('Error in API_ProjectCategories.buildProjectCategoriesResponse ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_ProjectCategories', 'buildProjectCategoriesResponse', e, null, 'SFA - SFDC');
            return createResponse(false, 500, 'An unexpected error occurred while retrieving project categories', null);
        }
    }

    private static Map<String, String> getCategoryImageUrls() {
        Map<String, String> imageUrlByCategory = new Map<String, String>();

        // one image stands for each category, so only those two files are asked for
        Map<String, Sub_Document__c> coverByCategory = new Map<String, Sub_Document__c>();
        for (Sub_Document__c subDocument : [SELECT Id, Item_Id__c, Document__r.Project__r.Project_Status__c FROM Sub_Document__c WHERE Document__r.Name = 'Project Images' AND Item_Id__c != null AND Document__r.Project__c != null WITH SYSTEM_MODE ORDER BY CreatedDate ASC, Id ASC]) {
            String projectStatus = subDocument.Document__r.Project__r.Project_Status__c;
            String category = (projectStatus == 'upcoming') ? 'upcoming' : 'current';

            if (!coverByCategory.containsKey(category)) {
                coverByCategory.put(category, subDocument);
            }

            if (coverByCategory.containsKey('current') && coverByCategory.containsKey('upcoming')) {
                break;
            }
        }
        // The stored link opens only for somebody signed in to the client's Microsoft 365, which an app user is not,
        // so each cover gets its own short-lived address in a single ask.
        Map<Id, String> freshUrlById = SharePointLinks.urlsFor(coverByCategory.values());
        for (String category : coverByCategory.keySet()) {
            imageUrlByCategory.put(category, freshUrlById.get(coverByCategory.get(category).Id));
        }
        return imageUrlByCategory;
    }

    private static ResponseWrapper createResponse(Boolean isSuccess, Integer httpStatusCode, String message, DataWrapper data) {
        ResponseWrapper apiResponse = new ResponseWrapper();
        apiResponse.success    = isSuccess;
        apiResponse.statusCode = httpStatusCode;
        apiResponse.message    = message;
        apiResponse.data       = data;
        return apiResponse;
    }

    public class ResponseWrapper {
        public Boolean success;
        public Integer statusCode;
        public String message;
        public DataWrapper data;
    }

    public class DataWrapper {
        public List<Map<String, Object>> categories;
    }
}