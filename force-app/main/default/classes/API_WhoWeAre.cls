@RestResource(urlMapping='/api/v1/who_we_are')
global without sharing class API_WhoWeAre {

    @HttpGet
    global static void getWhoWeAre() {
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');

        try {
            Portal_Info__c infoRecord = findCustomerInfo();
            if (infoRecord == null || String.isBlank(infoRecord.About_Us__c)) {
                send(response, 404, createResponse(false, 'About Us information not found', null));
                return;
            }

            send(response, 200, createResponse(true, 'success', buildWhoWeAreData(infoRecord)));
        } catch (Exception e) {
            System.debug('Error in API_WhoWeAre.getWhoWeAre ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_WhoWeAre', 'getWhoWeAre', e, null, 'SFA - SFDC');
            send(response, 500, createResponse(false, 'An unexpected error occurred while retrieving About Us information', null));
        }
    }

    private static Portal_Info__c findCustomerInfo() {
        List<Portal_Info__c> records = [
            SELECT About_Us__c
            FROM Portal_Info__c
            WHERE Type__c = 'Customer' WITH SYSTEM_MODE
            ORDER BY LastModifiedDate DESC 
            LIMIT 1
        ];
        return records.isEmpty() ? null : records[0];
    }

    private static WhoWeAreData buildWhoWeAreData(Portal_Info__c infoRecord) {
        WhoWeAreData data = new WhoWeAreData();
        data.about_us = infoRecord.About_Us__c;
        return data;
    }

    private static void send(RestResponse response, Integer statusCode, WhoWeAreResponse body) {
        response.statusCode   = statusCode;
        response.responseBody = Blob.valueOf(JSON.serialize(body));
    }

    private static WhoWeAreResponse createResponse(Boolean status, String message, WhoWeAreData data) {
        WhoWeAreResponse apiResponse = new WhoWeAreResponse();
        apiResponse.status  = status;
        apiResponse.message = message;
        apiResponse.data    = data;
        return apiResponse;
    }

    public class WhoWeAreResponse {
        public Boolean status;
        public String message;
        public WhoWeAreData data;
    }

    public class WhoWeAreData {
        public String about_us;
    }
}