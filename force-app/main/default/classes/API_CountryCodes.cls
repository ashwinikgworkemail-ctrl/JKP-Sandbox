@RestResource(urlMapping='/api/country-codes')
global without sharing class API_CountryCodes {

    @HttpGet
    global static void getCountryCodes() {
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');

        try {
            List<CountryCodeWrapper> countryCodes = buildCountryCodes();
            send(response, 200, createResponse(true, 'success', countryCodes));
        } catch (Exception e) {
            System.debug('Error in API_CountryCodes.getCountryCodes ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_CountryCodes', 'getCountryCodes', e, null, 'SFA - SFDC');
            send(response, 500, createResponse(false, 'An unexpected error occurred while retrieving country codes', new List<CountryCodeWrapper>()));
        }
    }

    private static List<CountryCodeWrapper> buildCountryCodes() {
        List<CountryCodeWrapper> countryCodes = new List<CountryCodeWrapper>();

        for (Country_Code__mdt countryCode : [SELECT MasterLabel, DeveloperName, Active__c, Dial_Code__c,Flag_Image_Url__c, ISO_Code__c, Max_Phone_Number_Length__c FROM Country_Code__mdt WHERE Active__c = true WITH SYSTEM_MODE ORDER BY Order__c ASC NULLS LAST, MasterLabel ASC]) {
            CountryCodeWrapper wrapper = new CountryCodeWrapper();
            wrapper.name                   = countryCode.MasterLabel;
            wrapper.dialCode               = countryCode.Dial_Code__c;
            wrapper.flagImageUrl           = countryCode.Flag_Image_Url__c;
            wrapper.isoCode                = countryCode.ISO_Code__c;
            wrapper.maxPhoneNumberLength   = countryCode.Max_Phone_Number_Length__c != null ? Integer.valueOf(countryCode.Max_Phone_Number_Length__c) : null;
            countryCodes.add(wrapper);
        }
        return countryCodes;
    }

    private static void send(RestResponse response, Integer statusCode, CountryCodesResponse body) {
        response.statusCode   = statusCode;
        response.responseBody = Blob.valueOf(JSON.serialize(body));
    }

    private static CountryCodesResponse createResponse(Boolean status, String message, List<CountryCodeWrapper> data) {
        CountryCodesResponse apiResponse = new CountryCodesResponse();
        apiResponse.status  = status;
        apiResponse.message = message;
        apiResponse.data    = data;
        return apiResponse;
    }

    public class CountryCodesResponse {
        public Boolean status;
        public String message;
        public List<CountryCodeWrapper> data;
    }

    public class CountryCodeWrapper {
        public String name;
        public String dialCode;
        public String flagImageUrl;
        public String isoCode;
        public Integer maxPhoneNumberLength;
    }
}