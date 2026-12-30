/**
 * Inbound SAP API, real time:
 *   /services/apexrest/api/SAP?type=pricing    prices (SAP_Pricing)
 *   /services/apexrest/api/SAP?type=milestone  project milestones (SAP_ProjectMilestone)
 * POST and PUT behave the same: a record SAP sends is created when new and updated when it exists.
 * Material masters (SAPInventorySync) and payment lines (SAPReceiptSync) are pulled from SAP on a
 * schedule instead, so they do not come in here.
 */
@RestResource(urlMapping='/api/SAP')
global with sharing class SAPRestService {

    /**
     * Nothing is read back from Salesforce yet. Before this answered GET with an empty 200, which
     * a caller could take for "found nothing" - it now says plainly that GET is not offered.
     */
    @HttpGet
    global static void doGet() {
        RestResponse response = RestContext.response;
        if (response != null) {
            response.addHeader('Allow', 'POST, PUT');
        }
        writeError(405, 'GET is not supported. Use POST or PUT to send records.');
    }

  @HttpPost
    global static void doPost() {
        String requestBody;
        try {
            RestRequest request = RestContext.request;
            String requestType = getRequestType(request);
            requestBody = getRequestBody(request);

            switch on requestType {
                when 'pricing' {
                    SAP_Pricing.Result result = SAP_Pricing.processPricings(requestBody);
                    writeResponse(result.statusCode, result.body);
                }
                when 'milestone' {
                    SAP_ProjectMilestone.Result result = SAP_ProjectMilestone.process(requestBody);
                    writeResponse(result.statusCode, result.body);
                }
                when else {
                    throw new IllegalArgumentException('Unsupported type: ' + requestType + '.');
                }
            }
        } catch (IllegalArgumentException argEx) {
            logError('doPost', argEx, requestBody);
            writeError(400, argEx.getMessage());
        } catch (Exception ex) {
            logError('doPost', ex, requestBody);
            writeError(500, 'Internal server error.');
        }
    }

    @HttpPut
    global static void doPut() {
        String requestBody;
        try {
            RestRequest request = RestContext.request;
            String requestType = getRequestType(request);
            requestBody = getRequestBody(request);

            switch on requestType {
                when 'pricing' {
                    SAP_Pricing.Result result = SAP_Pricing.processPricings(requestBody);
                    writeResponse(result.statusCode, result.body);
                }
                when 'milestone' {
                    SAP_ProjectMilestone.Result result = SAP_ProjectMilestone.process(requestBody);
                    writeResponse(result.statusCode, result.body);
                }
                when else {
                    throw new IllegalArgumentException('Unsupported type: ' + requestType + '.');
                }
            }
        } catch (IllegalArgumentException argEx) {
            logError('doPut', argEx, requestBody);
            writeError(400, argEx.getMessage());
        } catch (Exception ex) {
            logError('doPut', ex, requestBody);
            writeError(500, 'Internal server error.');
        }
    }


    private static String getRequestType(RestRequest request) {
        String requestType = request == null || request.params == null ? null : request.params.get('type');
        if (String.isBlank(requestType)) {
            throw new IllegalArgumentException('type query parameter is required.');
        }

        return requestType.trim().toLowerCase();
    }

    private static String getRequestBody(RestRequest request) {
        String requestBody = request.requestBody == null ? null : request.requestBody.toString();
        if (String.isBlank(requestBody)) {
            throw new IllegalArgumentException('Request body is required.');
        }

        return requestBody;
    }

    private static void writeError(Integer statusCode, String message) {
        writeResponse(statusCode, new Map<String, Object>{
            'success' => false,
            'message' => String.isBlank(message) ? 'Request failed.' : message
        });
    }

    private static void writeResponse(Integer statusCode, Object body) {
        RestResponse response = RestContext.response;
        if (response == null) {
            return;
        }

        response.statusCode = statusCode;
        response.addHeader('Content-Type', 'application/json');
        response.responseBody = Blob.valueOf(JSON.serialize(body == null ? new Map<String, Object>() : body));
    }

    private static void logError(String apexMethodName, Exception ex, String requestBody) {
        try {
            IntegrationLogUtility.captureError('SAPRestService', apexMethodName, ex, requestBody, 'SAP - SFDC');
        } catch (Exception loggingEx) {
            System.debug(LoggingLevel.ERROR, 'SAPRestService.' + apexMethodName + ' failed to write integration log: ' + loggingEx.getMessage());
        }
    }
}