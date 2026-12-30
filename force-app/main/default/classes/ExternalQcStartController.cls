/**
 * Start External QC on a booking - the button on the Opportunity at Tranche Payment.
 *
 * Internal QC belongs to the unit and runs whether or not the unit is sold (Internal QC tab ->
 * Mark Internal QC -> QC Request -> checklist). Once a booking on that unit reaches Tranche
 * Payment, this button carries the SAME QC Request on into External QC:
 *   - it refuses with "Internal QC is pending for this unit." until the unit's request has
 *     reached Internal QC Completed;
 *   - it tags the booking onto that request and copies the unit's DLP dates onto the booking.
 *     DLP dates are entered when Internal QC is completed and live on the UNIT; this screen only
 *     shows them;
 *   - it moves the booking to External QC, and the request's trigger raises the VPL & Ext QC task
 *     for the booking's CS member. From there the existing VPL -> External QC Inspection route
 *     runs unchanged.
 *
 * Without sharing, and every query and write states system mode: QC Requests and their tasks are
 * private to the QC team, and the person starting External QC (usually Customer Service) need not
 * see them. Access to the booking itself is checked explicitly instead - only someone who can edit
 * the booking may start External QC on it.
 */
public without sharing class ExternalQcStartController {

    @TestVisible private static final String STAGE_TRANCHE = 'Tranche Payment';
    @TestVisible private static final String STAGE_EXTERNAL_QC = 'External QC';
    @TestVisible private static final String STAGE_CANCELLED = 'Cancelled';
    @TestVisible private static final String INTERNAL_QC_COMPLETED = 'Internal QC Completed';
    @TestVisible private static final String VPL_TASK_SUBJECT = 'VPL & Ext QC';
    @TestVisible private static final String INTERNAL_QC_PENDING = 'Internal QC is pending for this unit.';

    private static final Set<String> EXTERNAL_STATUSES = new Set<String>{
        'External QC Ready for Inspection',
        'External QC Rectification In-Progress',
        'External QC Completed'
    };

    /** What the button's screen shows before anything is written. */
    public class StartInfo {
        @AuraEnabled public Boolean canStart = false;
        @AuraEnabled public String message;
        @AuraEnabled public String detail;
        @AuraEnabled public String bookingName;
        @AuraEnabled public String unitName;
        @AuraEnabled public Id qcRequestId;
        @AuraEnabled public String qcRequestName;
        @AuraEnabled public String csMemberName;
        @AuraEnabled public Date dlpStartDate;
        @AuraEnabled public Date dlpEndDate;
    }

    /** The outcome of the checks, shared by the preview and the start so they never disagree. */
    private class Plan {
        Opportunity booking;
        QC_Request__c request;
        String error;
        String detail;
    }

    @AuraEnabled
    public static StartInfo getStartInfo(Id opportunityId) {
        Plan plan = evaluate(opportunityId);
        StartInfo info = new StartInfo();
        if (plan.booking != null) {
            info.bookingName = plan.booking.Name;
            info.unitName = plan.booking.Unit__r?.Name;
            info.csMemberName = plan.booking.CS_Member__r?.Name;
        }
        if (plan.error != null) {
            info.message = plan.error;
            info.detail = plan.detail;
            return info;
        }
        info.canStart = true;
        info.qcRequestId = plan.request.Id;
        info.qcRequestName = plan.request.Name;
        info.dlpStartDate = plan.booking.Unit__r.DLP_Start_Date__c;
        info.dlpEndDate = plan.booking.Unit__r.DLP_End_Date__c;
        return info;
    }

    /**
     * Start External QC. Every check is run again here: the screen may have sat open while the
     * booking or the request moved on.
     *
     * @return the message for the success toast
     */
    @AuraEnabled
    public static String startExternalQc(Id opportunityId) {
        Plan plan = evaluate(opportunityId);
        if (plan.error != null) {
            throw fail(plan.error);
        }

        // Tag the booking onto the unit's request. The flag tells the request's trigger that this
        // is the start of External QC, so it raises the VPL & Ext QC task for the CS member and
        // stamps the CS member onto the request. Tagging the booking by hand does neither.
        QCRequestTriggerHandler.externalQcStartRequested.add(plan.request.Id);
        try {
            Database.update(
                new QC_Request__c(Id = plan.request.Id, Opportunity__c = plan.booking.Id),
                AccessLevel.SYSTEM_MODE
            );
        } finally {
            QCRequestTriggerHandler.externalQcStartRequested.remove(plan.request.Id);
        }

        Database.update(
            new Opportunity(
                Id = plan.booking.Id,
                StageName = STAGE_EXTERNAL_QC,
                // The unit is the source; the booking carries a copy for the portal and tickets.
                DLP_Start_Date__c = plan.booking.Unit__r.DLP_Start_Date__c,
                DLP_End_Date__c = plan.booking.Unit__r.DLP_End_Date__c
            ),
            AccessLevel.SYSTEM_MODE
        );

        return 'External QC started on ' + plan.request.Name + '. The VPL & Ext QC task is with '
            + plan.booking.CS_Member__r.Name + '.';
    }

    private static Plan evaluate(Id opportunityId) {
        Plan plan = new Plan();
        if (opportunityId == null) {
            plan.error = 'Open a booking to start External QC.';
            return plan;
        }
        List<Opportunity> found = [
            SELECT Id, Name, StageName, Unit__c, Unit__r.Name,
                   Unit__r.DLP_Start_Date__c, Unit__r.DLP_End_Date__c,
                   CS_Member__c, CS_Member__r.Name
            FROM Opportunity
            WHERE Id = :opportunityId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (found.isEmpty() || !canEdit(opportunityId)) {
            plan.error = 'You do not have access to edit this booking, so you cannot start External QC on it.';
            return plan;
        }
        Opportunity booking = found[0];
        plan.booking = booking;

        if (booking.StageName != STAGE_TRANCHE) {
            plan.error = 'External QC can be started only when the booking is at ' + STAGE_TRANCHE
                + '. This booking is at ' + booking.StageName + '.';
            return plan;
        }
        if (booking.Unit__c == null) {
            plan.error = 'This booking has no unit, so there is no QC Request to continue.';
            return plan;
        }

        // By unit, and by booking for requests raised before the unit was stamped on them.
        List<QC_Request__c> requests = [
            SELECT Id, Name, QC_Request_Status__c, Opportunity__c,
                   Opportunity__r.Name, Opportunity__r.StageName
            FROM QC_Request__c
            WHERE Unit__c = :booking.Unit__c OR Opportunity__c = :booking.Id
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
        ];
        Set<Id> withVplTask = requestsWithVplTask(requests);

        // Already under way for this booking: nothing to start.
        for (QC_Request__c r : requests) {
            if (r.Opportunity__c == booking.Id
                    && (EXTERNAL_STATUSES.contains(r.QC_Request_Status__c) || withVplTask.contains(r.Id))) {
                plan.error = 'External QC has already been started for this booking on ' + r.Name + '.';
                plan.detail = EXTERNAL_STATUSES.contains(r.QC_Request_Status__c)
                    ? statusLine(r)
                    : 'Its VPL & Ext QC task is already raised - continue from that task.';
                return plan;
            }
        }

        // The unit's request whose Internal QC is done and whose external stage has not begun. A
        // request still tagged to a cancelled booking is free to carry on with the new one.
        for (QC_Request__c r : requests) {
            Boolean free = r.Opportunity__c == null
                || r.Opportunity__c == booking.Id
                || r.Opportunity__r?.StageName == STAGE_CANCELLED;
            if (r.QC_Request_Status__c == INTERNAL_QC_COMPLETED && free && !withVplTask.contains(r.Id)) {
                plan.request = r;
                break;
            }
        }

        if (plan.request == null) {
            for (QC_Request__c r : requests) {
                Boolean done = r.QC_Request_Status__c == INTERNAL_QC_COMPLETED
                    || EXTERNAL_STATUSES.contains(r.QC_Request_Status__c);
                if (done && r.Opportunity__c != null && r.Opportunity__c != booking.Id) {
                    plan.error = r.Name + ' for this unit is already tagged to booking '
                        + r.Opportunity__r?.Name + '.';
                    plan.detail = statusLine(r);
                    return plan;
                }
            }
            plan.error = INTERNAL_QC_PENDING;
            plan.detail = requests.isEmpty()
                ? 'No QC Request has been raised for ' + booking.Unit__r.Name
                    + ' yet. Mark it for Internal QC from the Internal QC tab.'
                : statusLine(requests[0]) + ' External QC can start once Internal QC is completed.';
            return plan;
        }

        if (booking.CS_Member__c == null) {
            plan.error = 'Add a CS Member to this booking first. The VPL & Ext QC task goes to them.';
            return plan;
        }

        // Entered when Internal QC is completed. A unit completed before DLP dates moved onto the
        // unit has none: they are entered on the unit itself (QC Manager or an administrator).
        if (booking.Unit__r.DLP_Start_Date__c == null || booking.Unit__r.DLP_End_Date__c == null) {
            plan.error = 'DLP dates are not set on ' + booking.Unit__r.Name + '.';
            plan.detail = 'They are entered when Internal QC is completed. Enter the DLP Start Date '
                + 'and DLP End Date on the unit, then try again.';
            return plan;
        }
        return plan;
    }

    private static String statusLine(QC_Request__c r) {
        return String.isBlank(r.QC_Request_Status__c)
            ? r.Name + ' has not been started yet.'
            : r.Name + ' is at ' + r.QC_Request_Status__c + '.';
    }

    /** An AuraHandledException whose getMessage() is the text itself, not "Script-thrown exception". */
    private static AuraHandledException fail(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    private static Boolean canEdit(Id recordId) {
        List<UserRecordAccess> access = [
            SELECT RecordId, HasEditAccess
            FROM UserRecordAccess
            WHERE UserId = :UserInfo.getUserId() AND RecordId = :recordId
            WITH SYSTEM_MODE
        ];
        return !access.isEmpty() && access[0].HasEditAccess;
    }

    private static Set<Id> requestsWithVplTask(List<QC_Request__c> requests) {
        Set<Id> found = new Set<Id>();
        if (requests.isEmpty()) {
            return found;
        }
        Set<Id> ids = new Map<Id, QC_Request__c>(requests).keySet();
        for (Task t : [
            SELECT WhatId FROM Task
            WHERE WhatId IN :ids AND Subject = :VPL_TASK_SUBJECT
            WITH SYSTEM_MODE
        ]) {
            found.add(t.WhatId);
        }
        return found;
    }
}