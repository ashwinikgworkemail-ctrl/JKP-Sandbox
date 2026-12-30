@RestResource(urlMapping='/api/app-config')
global without sharing class API_AppConfig {

    @HttpGet
    global static void getAppConfig() {
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');

        try {
            Map<String, String> params = RestContext.request != null && RestContext.request.params != null ? RestContext.request.params : new Map<String, String>();
            String osType = params.get('os_type');
            if (String.isBlank(osType)) {
                send(response, 400, createResponse(false, 'os_type is required', null));
                return;
            }
            osType = osType.trim();

            SFA_Updates__c settingsRecord = findSettingsByOsType(osType);
            if (settingsRecord == null) {
                send(response, 404, createResponse(false, 'No app configuration found for the given os_type', null));
                return;
            }

            AppConfigData data = buildAppConfigData(osType.toLowerCase(), settingsRecord);
            send(response, 200, createResponse(true, 'success', data));
        } catch (Exception e) {
            System.debug('Error in API_AppConfig.getAppConfig ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_AppConfig', 'getAppConfig', e, null, 'SFA - SFDC');
            send(response, 500, createResponse(false, 'An unexpected error occurred while retrieving app configuration', null));
        }
    }

    private static SFA_Updates__c findSettingsByOsType(String osType) {
        for (SFA_Updates__c settingsRecord : SFA_Updates__c.getAll().values()) {
            if (settingsRecord.Name != null && settingsRecord.Name.equalsIgnoreCase(osType)) {
                return settingsRecord;
            }
        }
        return null;
    }

    private static AppConfigData buildAppConfigData(String osType, SFA_Updates__c settingsRecord) {
        AppConfigData data = new AppConfigData();
        data.os_type          = osType;
        data.force_update     = settingsRecord.Force_Update__c;
        data.optional_update  = settingsRecord.Optional_Update__c;
        data.maintenance      = settingsRecord.Maintenance__c;
        data.app_version      = settingsRecord.App_Version__c;
        data.current_version  = settingsRecord.Current_Version__c;
        data.latest_version   = settingsRecord.Latest_Version__c;
        data.app_url          = settingsRecord.App_Url__c;
        data.popup            = buildPopup(settingsRecord);
        return data;
    }

    private static PopupWrapper buildPopup(SFA_Updates__c settingsRecord) {
        if (settingsRecord.Maintenance__c) {
            return new PopupWrapper('Under Maintenance','We are currently performing scheduled maintenance. Please check back shortly.','','',false);
        }
        if (settingsRecord.Force_Update__c) {
            return new PopupWrapper('Update Required','A newer version of app is required to continue.','Update Now','',false);
        }
        if (settingsRecord.Optional_Update__c) {
            return new PopupWrapper('Update Available','Version ' + settingsRecord.Latest_Version__c + ' is now available with improvements and fixes.','Update','Later',true);
        }
        return null;
    }

    private static void send(RestResponse response, Integer statusCode, AppConfigResponse body) {
        response.statusCode   = statusCode;
        response.responseBody = Blob.valueOf(JSON.serialize(body));
    }

    private static AppConfigResponse createResponse(Boolean status, String message, AppConfigData data) {
        AppConfigResponse apiResponse = new AppConfigResponse();
        apiResponse.status  = status;
        apiResponse.message = message;
        apiResponse.data    = data;
        return apiResponse;
    }

    public class AppConfigResponse {
        public Boolean status;
        public String message;
        public AppConfigData data;
    }

    public class AppConfigData {
        public String os_type;
        public Boolean force_update;
        public Boolean optional_update;
        public Boolean maintenance;
        public String app_version;
        public String current_version;
        public String latest_version;
        public String app_url;
        public PopupWrapper popup;
    }

    public class PopupWrapper {
        public String title;
        public String message;
        public String primary_button;
        public String secondary_button;
        public Boolean dismissible;

        public PopupWrapper(String title, String message, String primaryButton, String secondaryButton, Boolean dismissible) {
            this.title            = title;
            this.message           = message;
            this.primary_button    = primaryButton;
            this.secondary_button  = secondaryButton;
            this.dismissible       = dismissible;
        }
    }
}