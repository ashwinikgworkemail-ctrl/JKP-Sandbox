/**
 * POST /api/v1/resolve_ticket   { "ticket_id": "<Case Id>" }
 *
 * The Customer App's "Resolved" button (BRD QC 18.1, path A): the signed-in customer confirms that the
 * defect on their own DLP ticket is fixed, and the ticket closes as "Issue Closed" with no internal
 * action. Offered only where GET /api/v1/get_tickets returns can_resolve = true.
 */
@RestResource(urlMapping='/api/v1/resolve_ticket')
global without sharing class API_ResolveSupportTicket {

    @HttpPost
    global static void resolveTicket() {
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');
        try {
            String body = RestContext.request.requestBody == null ? '' : RestContext.request.requestBody.toString();
            Map<String, Object> request;
            try {
                request = String.isBlank(body) ? null : (Map<String, Object>) JSON.deserializeUntyped(body);
            } catch (Exception notJson) {
                request = null;
            }
            String ticketId = request == null ? null : String.valueOf(request.get('ticket_id'));
            Id caseId;
            try {
                caseId = String.isBlank(ticketId) ? null : Id.valueOf(ticketId.trim());
            } catch (Exception notAnId) {
                caseId = null;
            }
            if (caseId == null || caseId.getSObjectType() != Case.SObjectType) {
                send(response, 400, new Result(false, 'ticket_id is required and must be a ticket id', null, null));
                return;
            }
            String problem = Case_DlpIssue.resolveByCustomer(caseId, UserInfo.getUserId());
            if (problem != null) {
                send(response, problem.contains('could not be found') ? 404 : 409, new Result(false, problem, null, null));
                return;
            }
            Case ticket = [SELECT CaseNumber, Status FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1];
            send(response, 200, new Result(true, 'Thank you - your ticket is closed.', ticket.CaseNumber, ticket.Status));
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'API_ResolveSupportTicket: ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_ResolveSupportTicket', 'resolveTicket', e, null, 'SFA - SFDC');
            send(response, 500, new Result(false, 'The ticket could not be closed. Please try again.', null, null));
        }
    }

    private static void send(RestResponse response, Integer statusCode, Result body) {
        response.statusCode = statusCode;
        response.responseBody = Blob.valueOf(JSON.serialize(body));
    }

    global class Result {
        public Boolean success;
        public String message;
        public String ticket_number;
        public String status;
        public Result(Boolean success, String message, String ticketNumber, String status) {
            this.success = success;
            this.message = message;
            this.ticket_number = ticketNumber;
            this.status = status;
        }
    }
}