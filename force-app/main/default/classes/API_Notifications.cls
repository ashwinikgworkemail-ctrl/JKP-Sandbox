@RestResource(urlMapping='/api/notifications/*')
global without sharing class API_Notifications {

    static final String STATUS_READ = 'Read';
	static final Integer RECENT_WINDOW_DAYS = 30;

    global class NotificationItem {
        public String id;
        public String title;
        public String body;
        public String sentAt;
        public Boolean read;
    }

    global class Pagination {
        public Boolean hasMore;
        public Integer limitValue;
        public Integer offsetValue;
        public Integer totalCount;
    }

    global class NotificationData {
        public List<NotificationItem> items = new List<NotificationItem>();
        public Pagination pagination;
    }

    global class ApiResponse {
        public Boolean success;
        public Integer statusCode;
        public String message;
        public NotificationData data;
    }

    global class MarkReadData {
        public String id;
        public Boolean read;
    }

    global class MarkReadResponse {
        public Boolean success;
        public Integer statusCode;
        public String message;
        public MarkReadData data;
    }

    @HttpGet
    global static ApiResponse getNotifications() {
        RestRequest request = RestContext.request;
        Integer offsetValue = parseInteger(request.params.get('offsetValue'));
        Integer limitValue = parseInteger(request.params.get('limitValue'));

        if (offsetValue == null || offsetValue < 0 || limitValue == null || limitValue < 1 ) {
            return fail(400, 'offsetValue or limitValue is required and must be 0 or greater.');
        }

        try {
              Id currentUserId = UserInfo.getUserId();

            Datetime recentWindowStart = Datetime.now().addDays(-RECENT_WINDOW_DAYS);
 
            Integer totalCount = [SELECT COUNT() FROM Notification__c WHERE User__c = :currentUserId and Notification_For__c = 'Mobile App' AND (CreatedDate >= :recentWindowStart OR Status__c != :STATUS_READ) WITH SYSTEM_MODE];
 
            List<Notification__c> notificationRecords = [SELECT Id, Title__c, Body__c, Status__c, CreatedDate FROM Notification__c WHERE User__c = :currentUserId and Notification_For__c = 'Mobile App' AND (CreatedDate >= :recentWindowStart OR Status__c != :STATUS_READ) WITH SYSTEM_MODE ORDER BY CreatedDate DESC, Id DESC LIMIT :limitValue OFFSET :offsetValue];
 
            NotificationData notificationData = new NotificationData();
            for (Notification__c notificationRecord : notificationRecords) {
                NotificationItem notificationItem = new NotificationItem();
                notificationItem.id = notificationRecord.Id;
                notificationItem.title = notificationRecord.Title__c;
                notificationItem.body = notificationRecord.Body__c;
                notificationItem.sentAt = notificationRecord.CreatedDate.formatGmt('yyyy-MM-dd\'T\'HH:mm:ss.SSS\'Z\'');
                notificationItem.read = notificationRecord.Status__c == STATUS_READ;
                notificationData.items.add(notificationItem);
            }

            Integer nextOffset = offsetValue + notificationRecords.size();
            Pagination pagination = new Pagination();
            pagination.limitValue = limitValue;
            pagination.offsetValue = nextOffset;
            pagination.totalCount = totalCount;
            pagination.hasMore = nextOffset < totalCount;
            notificationData.pagination = pagination;

            ApiResponse apiResponse = new ApiResponse();
            apiResponse.success = true;
            apiResponse.statusCode = 200;
            apiResponse.message = 'Notifications fetched successfully';
            apiResponse.data = notificationData;
            RestContext.response.statusCode = 200;
            System.debug('apiResponse.data :: ' + apiResponse.data );
            return apiResponse;
        } catch (Exception caughtException) {
            System.debug(LoggingLevel.ERROR, 'API_Notifications failed: ' + caughtException.getMessage());
            return fail(500, 'Unable to fetch notifications.');
        }
    }

    @HttpPost
    global static MarkReadResponse markNotificationRead() {
        RestRequest request = RestContext.request;

        String notificationId = extractIdFromUri(request.requestURI);
        if (String.isBlank(notificationId)) {
            return failMarkRead(400, 'Notification id is required in the URL.');
        }
        if (!isValidSalesforceId(notificationId)) {
            return failMarkRead(400, 'Notification id is invalid.');
        }

        try {
            Id currentUserId = UserInfo.getUserId();

            List<Notification__c> matchedNotifications = [SELECT Id, Status__c, User__c FROM Notification__c WHERE Id = :notificationId WITH SYSTEM_MODE LIMIT 1];

            if (matchedNotifications.isEmpty()) {
                return failMarkRead(404, 'Notification not found.');
            }

            Notification__c notificationRecord = matchedNotifications[0];
            if (notificationRecord.User__c != currentUserId) {
                return failMarkRead(403, 'You do not have access to this notification.');
            }

            if (notificationRecord.Status__c != STATUS_READ) {
                notificationRecord.Status__c = STATUS_READ;
                update as system notificationRecord;
            }

            MarkReadData markReadData = new MarkReadData();
            markReadData.id = notificationRecord.Id;
            markReadData.read = true;

            MarkReadResponse markReadResponse = new MarkReadResponse();
            markReadResponse.success = true;
            markReadResponse.statusCode = 200;
            markReadResponse.message = 'Notification marked as read';
            markReadResponse.data = markReadData;
            RestContext.response.statusCode = 200;
            return markReadResponse;
        } catch (Exception caughtException) {
            System.debug(LoggingLevel.ERROR, 'API_Notifications.markNotificationRead failed: ' + caughtException.getMessage());
            return failMarkRead(500, 'Unable to update notification.');
        }
    }

    static Integer parseInteger(String text) {
        if (String.isBlank(text) || !text.trim().isNumeric()) { return null; }
        try { return Integer.valueOf(text.trim()); } catch (Exception caughtException) { return null; }
    }

    static String extractIdFromUri(String requestUri) {
        if (String.isBlank(requestUri)) { return null; }
        String trimmedUri = requestUri.endsWith('/') ? requestUri.substring(0, requestUri.length() - 1) : requestUri;
        List<String> segments = trimmedUri.split('/');
        String lastSegment = segments.isEmpty() ? null : segments[segments.size() - 1];
        return String.isBlank(lastSegment) || lastSegment == 'notifications' ? null : lastSegment;
    }

    static Boolean isValidSalesforceId(String recordId) {
        try {
            Id.valueOf(recordId);
            return true;
        } catch (Exception caughtException) {
            return false;
        }
    }

    static ApiResponse fail(Integer statusCode, String message) {
        ApiResponse apiResponse = new ApiResponse();
        apiResponse.success = false;
        apiResponse.statusCode = statusCode;
        apiResponse.message = message;
        RestContext.response.statusCode = statusCode;
        return apiResponse;
    }

    static MarkReadResponse failMarkRead(Integer statusCode, String message) {
        MarkReadResponse markReadResponse = new MarkReadResponse();
        markReadResponse.success = false;
        markReadResponse.statusCode = statusCode;
        markReadResponse.message = message;
        RestContext.response.statusCode = statusCode;
        return markReadResponse;
    }
}