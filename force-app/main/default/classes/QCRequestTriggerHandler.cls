public class QCRequestTriggerHandler {

    /** How long an inspection engineer has to pick up a new Internal QC Inspection. */
    private static final Integer INSPECTION_WINDOW_HOURS = 48;

    /** The status at which the VPL and External QC work falls due. */
    private static final String INTERNAL_QC_COMPLETED = 'Internal QC Completed';

    /** Subject of the task handed to the CS member once internal QC is signed off. */
    private static final String VPL_TASK_SUBJECT = 'VPL & Ext QC';

    /** The engineer's task; Next Action on it opens the internal checklist. */
    private static final String INSPECTION_TASK_SUBJECT = 'Internal QC Inspection';

    private static final String INTERNAL_QC_READY = 'Internal QC Ready for Inspection';
    private static final String INTERNAL_QC_RECTIFICATION = 'Internal QC Rectification In-Progress';

    /**
     * The one status change made by hand, by design: once the contractor has corrected the failed
     * points, the request is sent back for re-inspection (the path guidance tells the QC Manager
     * to do exactly this). It signs nothing off - the engineer still has to pass every point - so
     * the hand-edit guard lets it through for anyone who can edit the request.
     */
    private static Boolean isReinspectionReset(String fromStatus, String toStatus) {
        return fromStatus == INTERNAL_QC_RECTIFICATION && toStatus == INTERNAL_QC_READY;
    }

    private static final String EXTERNAL_QC_READY = 'External QC Ready for Inspection';
    private static final String EXTERNAL_QC_RECTIFICATION = 'External QC Rectification In-Progress';

    /** The CS member's task; Next Action on it opens the external checklist. */
    private static final String EXTERNAL_TASK_SUBJECT = 'External QC Inspection';

    /**
     * The external counterpart of isReinspectionReset: the contractor has fixed what failed the
     * External QC, and the QC Manager moves the request back to Ready for Inspection. That move -
     * not the rectification itself - is what raises the next External QC Inspection task.
     */
    private static Boolean isExternalReinspectionReset(String fromStatus, String toStatus) {
        return fromStatus == EXTERNAL_QC_RECTIFICATION && toStatus == EXTERNAL_QC_READY;
    }


    /**
     * Nothing may reach the external stage until every internal checklist line is ticked.
     *
     * The checklist screen already enforces this, but the status is an ordinary editable picklist,
     * so anyone could set "Internal QC Completed" by hand - which ticks Internal QC Done on the
     * unit and lets Start External QC run on its booking. This refuses that move.
     *
     * Runs system mode on purpose: the checklist answers are Private and shared with nobody, so a
     * user-mode count would read zero outstanding lines and wave everything through.
     *
     * The QC manager is let past: holding the override is what makes a stuck request fixable, and
     * a manager who could not sign off an inspection with a line still open would have only half
     * a way out. The engineers who run the inspections hold no override and are refused as before.
     */
    private static void blockExternalBeforeInternalIsDone(
        List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap
    ) {
        if (canSetStatusByHand()) {
            // The QC manager answers for the inspection, so the sign-off is theirs to make.
            return;
        }
        Set<Id> movingOn = new Set<Id>();
        for (QC_Request__c qc : newRecords) {
            QC_Request__c oldQC = oldMap.get(qc.Id);
            Boolean nowExternal = qc.QC_Request_Status__c == 'Internal QC Completed'
                || qc.QC_Request_Status__c == 'External QC Ready for Inspection';
            if (nowExternal && qc.QC_Request_Status__c != oldQC.QC_Request_Status__c) {
                movingOn.add(qc.Id);
            }
        }
        if (movingOn.isEmpty()) {
            return;
        }

        Map<Id, Integer> outstandingByRequest = new Map<Id, Integer>();
        for (AggregateResult row : [
            SELECT QC_Request__c reqId, COUNT(Id) outstanding
            FROM QC_Checklist_Responses__c
            WHERE QC_Request__c IN :movingOn
            AND completed__c = false
            WITH SYSTEM_MODE
            GROUP BY QC_Request__c
        ]) {
            outstandingByRequest.put(
                (Id) row.get('reqId'), Integer.valueOf(row.get('outstanding'))
            );
        }

        for (QC_Request__c qc : newRecords) {
            if (!movingOn.contains(qc.Id)) {
                continue;
            }
            Integer outstanding = outstandingByRequest.get(qc.Id);
            if (outstanding != null && outstanding > 0) {
                qc.addError(
                    'The Internal QC inspection is not finished: ' + outstanding
                    + ' checklist item(s) are still outstanding. Complete the internal checklist '
                    + 'before moving this request to External QC.'
                );
            }
        }
    }

    /**
     * The QC Request status is set by the inspection, never typed in.
     *
     * QC_Request_Status__c is an ordinary picklist, so anyone who could edit the record could sign
     * an inspection off by choosing "Internal QC Completed" - which ticks Internal QC Done on the
     * unit and releases the external stage. The checklist screen and this trigger set the status
     * between them; a hand edit is refused.
     *
     * `statusSetByAutomation` is how Apex says "this one is mine": the checklist controller and the
     * VPL letter controller raise it around their own saves. The custom permission is the way out
     * for an administrator fixing a request that has become stuck.
     */
    @TestVisible
    public static Boolean statusSetByAutomation = false;

    /** Cached so a 200-record save asks the platform once rather than once per record. */
    private static Boolean handEditsAllowed;

    /**
     * Whether the person saving may move the status themselves.
     *
     * The QC manager holds Manage_QC_Request_Status through the QC Status Override permission
     * set, which is assigned by role rather than to a named person. Inspection engineers do not
     * hold it, so for them the status still follows the checklist.
     */
    private static Boolean canSetStatusByHand() {
        if (handEditsAllowed == null) {
            handEditsAllowed = FeatureManagement.checkPermission('Manage_QC_Request_Status');
        }
        return handEditsAllowed;
    }

    private static void blockHandEditsOfStatus(
        List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap
    ) {
        if (statusSetByAutomation || canSetStatusByHand()) {
            return;
        }
        for (QC_Request__c qc : newRecords) {
            QC_Request__c oldQC = oldMap.get(qc.Id);
            if (oldQC == null || qc.QC_Request_Status__c == oldQC.QC_Request_Status__c
                    || isReinspectionReset(oldQC.QC_Request_Status__c, qc.QC_Request_Status__c)) {
                continue;
            }
            qc.addError(
                'The QC Request status follows the inspection and cannot be set by hand. '
                + 'Open the checklist from Next Action and complete it there, and the status moves '
                + 'on by itself.'
            );
        }
    }

    /**
     * The VPL and External QC tasks close through their Next Action screen, never by hand.
     *
     * Both carry work that has to happen as the task closes - the VPL letter goes out and the
     * External QC inspection is raised from one, the external checklist is signed off from the
     * other. Setting Status to Completed on the task record skips all of it and leaves the request
     * stranded, which is what QA reported. Closing them through the screen sets the flag below, so
     * only the hand edit is refused.
     */
    public static Boolean taskClosedByAutomation = false;

    private static final Set<String> CLOSED_ONLY_BY_THE_SCREEN = new Set<String>{
        'VPL & Ext QC', 'External QC Inspection'
    };

    public static void validateManualTaskClosure(List<Task> newTasks, Map<Id, Task> oldMap) {
        if (taskClosedByAutomation || oldMap == null) {
            return;
        }
        for (Task t : newTasks) {
            Task before = oldMap.get(t.Id);
            if (before == null || t.Subject == null
                    || !CLOSED_ONLY_BY_THE_SCREEN.contains(t.Subject)) {
                continue;
            }
            Boolean closingNow = (t.Status == 'Completed' || t.Status == 'Closed')
                && before.Status != 'Completed' && before.Status != 'Closed';
            if (closingNow) {
                // Nothing has gone wrong here - the person simply used the tick box instead of the
                // button. Salesforce puts "There was a problem updating this task." above whatever
                // we write, so the first words have to read as a direction, not as a failure.
                t.addError(
                    'Please use the Next Action button to complete this one. Open the task and '
                    + 'click Next Action to finish ' + t.Subject + ' - that sends the letter and '
                    + 'raises the next step, which ticking it off here would skip.'
                );
            }
        }
    }

    public static void handleBeforeUpdate(List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap) {
        // The hand-edit guard runs FIRST, so it compares what the user sent against what was
        // stored. Everything below this line is the trigger's own work and must not be judged
        // by it.
        blockHandEditsOfStatus(newRecords, oldMap);
        blockExternalBeforeInternalIsDone(newRecords, oldMap);

        for (QC_Request__c qc : newRecords) {
            QC_Request__c oldQC = oldMap.get(qc.Id);
            if (qc.Inspection_Engineer__c != null && oldQC.Inspection_Engineer__c == null) {
                qc.QC_Request_Status__c = 'Internal QC Ready for Inspection';
            }
           if (
                qc.QC_Request_Status__c == 'Internal QC Rectification In-Progress' &&
                oldQC.QC_Request_Status__c != 'Internal QC Rectification In-Progress'
            ) {
                qc.Rectification_Started_At__c = System.now();
                qc.Rectification_Reminder_Sent__c = false;
            }
        }
    }

    /** Guards the follow-up CS member write against re-entering on its own trigger pass. */
    private static Set<Id> csMemberAlreadyStamped = new Set<Id>();

    /**
     * Requests whose external stage the booking's Start External QC button is opening on this
     * save. ExternalQcStartController adds the request here around its own update, which tags the
     * booking onto the request; nothing else does.
     */
    public static Set<Id> externalQcStartRequested = new Set<Id>();

    /**
     * Whether the VPL work falls due on this save.
     *
     * Internal QC belongs to the unit and runs whether or not the unit is sold, so signing it off
     * never starts External QC by itself. External QC starts only from Start External QC on a
     * booking at Tranche Payment, which tags the booking onto this same request. Typing a booking
     * into the request's Opportunity field by hand only tags it - it starts nothing.
     */
    private static Boolean vplIsDue(QC_Request__c qc, QC_Request__c oldQC) {
        return qc.Opportunity__c != null
            && qc.QC_Request_Status__c == INTERNAL_QC_COMPLETED
            && externalQcStartRequested.contains(qc.Id);
    }

    /** Statuses at which the unit's Internal QC is finished. */
    private static final Set<String> INTERNAL_QC_DONE_STATUSES = new Set<String>{
        INTERNAL_QC_COMPLETED,
        'External QC Ready for Inspection',
        'External QC Rectification In-Progress',
        'External QC Completed'
    };

    /**
     * Tick Internal QC Done on the unit once its request's Internal QC is completed.
     *
     * The booking's Internal QC Done checkbox is a formula over this field, so every booking on
     * the unit - including one made later - shows it at once. Written in system mode: the engineer
     * who signs the inspection off does not own the unit.
     */
    private static void markUnitsInternalQcDone(
        List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap
    ) {
        Set<Id> unitIds = new Set<Id>();
        for (QC_Request__c qc : newRecords) {
            QC_Request__c oldQC = oldMap.get(qc.Id);
            if (qc.Unit__c != null
                    && INTERNAL_QC_DONE_STATUSES.contains(qc.QC_Request_Status__c)
                    && (qc.QC_Request_Status__c != oldQC.QC_Request_Status__c
                        || qc.Unit__c != oldQC.Unit__c)) {
                unitIds.add(qc.Unit__c);
            }
        }
        if (!unitIds.isEmpty()) {
            new Elevated().markUnitsInternalQcDone(unitIds);
        }
    }

    /**
     * Bell notification to the CS member of every active booking on the unit once its Internal QC
     * is completed - the cue that External QC can be started from the booking (Start External QC,
     * at Tranche Payment). One notification per CS member per booking, opening the booking.
     *
     * Never lets a notification failure undo the sign-off: being told matters less than the
     * inspection being recorded.
     */
    private static void notifyCsMembersInternalQcDone(
        List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap
    ) {
        Set<Id> unitIds = new Set<Id>();
        for (QC_Request__c qc : newRecords) {
            QC_Request__c oldQC = oldMap.get(qc.Id);
            if (qc.Unit__c != null && qc.QC_Request_Status__c == INTERNAL_QC_COMPLETED
                    && oldQC.QC_Request_Status__c != INTERNAL_QC_COMPLETED) {
                unitIds.add(qc.Unit__c);
            }
        }
        if (unitIds.isEmpty()) {
            return;
        }
        try {
            Elevated elevated = new Elevated();
            Id typeId = elevated.notificationTypeId('Internal_QC_Completed');
            if (typeId == null) {
                return;
            }
            for (Opportunity booking : elevated.bookingsWithCsMember(unitIds)) {
                Messaging.CustomNotification bell = new Messaging.CustomNotification();
                bell.setNotificationTypeId(typeId);
                bell.setTargetId(booking.Id);
                bell.setTitle('Internal QC completed - ' + booking.Unit__r.Name);
                bell.setBody('Internal QC is completed for ' + booking.Unit__r.Name + ' on booking '
                    + booking.Name + '. Once the booking is at Tranche Payment, use Start External QC.');
                bell.send(new Set<String>{ String.valueOf(booking.CS_Member__c) });
            }
        } catch (Exception notifyFailed) {
            System.debug(LoggingLevel.ERROR,
                'CS member Internal QC notification not sent: ' + notifyFailed.getMessage());
        }
    }

    public static void handleAfterUpdate(  List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap) {

        markUnitsInternalQcDone(newRecords, oldMap);
        notifyCsMembersInternalQcDone(newRecords, oldMap);

        List<Task> tasksToInsert = new List<Task>();
        Set<Id> sentBackForRecheck = new Set<Id>();
        // Set<Id> opportunityIds = new Set<Id>();

        for (QC_Request__c qc : newRecords) {
            QC_Request__c oldQC = oldMap.get(qc.Id);

            if (qc.Inspection_Engineer__c != null && oldQC.Inspection_Engineer__c == null) {
                Task t = new Task();
                t.OwnerId = qc.Inspection_Engineer__c;
                t.Subject = 'Internal QC Inspection';
                // ActivityDate is a Date, so the 48 hours shows as a due date two days out and the
                // reminder carries the exact hour - the escalation batch measures from CreatedDate.
                t.ActivityDate = Date.today().addDays(INSPECTION_WINDOW_HOURS / 24);
                t.ReminderDateTime = System.now().addHours(INSPECTION_WINDOW_HOURS);
                t.IsReminderSet = true;
                t.WhatId = qc.Id;
                t.Description = 'QC inspection is required for the assigned unit.' + '\n QC Request: ' + qc.Name;
                tasksToInsert.add(t);
            }
            // Sent back for re-inspection after rectification: the engineer needs a fresh
            // Internal QC Inspection task, because that task is where Next Action opens the
            // checklist. This used to wait for a status called 'Ready for Inspection', which is
            // not a value of the picklist, so the re-check task was never raised.
            if (qc.Inspection_Engineer__c != null
                    && isReinspectionReset(oldQC.QC_Request_Status__c, qc.QC_Request_Status__c)) {
                sentBackForRecheck.add(qc.Id);
            }
            // if (qc.QC_Request_Status__c == 'Internal QC Completed' && oldQC.QC_Request_Status__c != 'Internal QC Completed' &&  qc.Opportunity__c != null) {
            //     opportunityIds.add(qc.Opportunity__c);
            // }
        }

        if (!sentBackForRecheck.isEmpty()) {
            // One open inspection task per request is enough - a second save must not add another.
            Set<Id> alreadyOpen = new Elevated().requestsWithOpenInspection(sentBackForRecheck);
            for (QC_Request__c qc : newRecords) {
                if (!sentBackForRecheck.contains(qc.Id) || alreadyOpen.contains(qc.Id)) { continue; }
                Task t = new Task();
                t.OwnerId = qc.Inspection_Engineer__c;
                t.Subject = INSPECTION_TASK_SUBJECT;
                t.ActivityDate = Date.today().addDays(INSPECTION_WINDOW_HOURS / 24);
                t.ReminderDateTime = System.now().addHours(INSPECTION_WINDOW_HOURS);
                t.IsReminderSet = true;
                t.WhatId = qc.Id;
                t.Status = 'Not Started';
                t.Priority = 'Normal';
                t.Description = 'The failed points have been corrected - please re-inspect the unit.'
                    + '\nQC Request: ' + qc.Name;
                tasksToInsert.add(t);
            }
        }

        // CS Members
        // Map<Id, Opportunity> oppMap = new Map<Id, Opportunity>();

        // if (!opportunityIds.isEmpty()) {
        //     oppMap = new Map<Id, Opportunity>([
        //         SELECT Id, CS_Member__c
        //         FROM Opportunity WHERE Id IN :opportunityIds
        //     ]);
        // }

            
        // The VPL task, raised when Start External QC on the booking tags it onto this request
        // (see vplIsDue). No booking means no task at all. The owner is read from the booking in
        // system mode, because the person starting External QC may not see every field on it.
        Set<Id> dueAVplTask = new Set<Id>();
        Set<Id> bookingIds = new Set<Id>();
        for (QC_Request__c qc : newRecords) {
            if (vplIsDue(qc, oldMap.get(qc.Id))) {
                dueAVplTask.add(qc.Id);
                bookingIds.add(qc.Opportunity__c);
            }
        }

        Map<Id, Opportunity> bookings = bookingIds.isEmpty()
            ? new Map<Id, Opportunity>()
            : new Elevated().opportunitiesById(bookingIds);

        if (!dueAVplTask.isEmpty()) {
            // The CS member stamp below re-enters this trigger with the request still flagged, so
            // check what is already there rather than trusting the flag alone.
            Set<Id> alreadyRaised = new Elevated().requestsWithAVplTask(dueAVplTask);
            for (QC_Request__c qc : newRecords) {
                if (!dueAVplTask.contains(qc.Id) || alreadyRaised.contains(qc.Id)) { continue; }
                Opportunity booking = bookings.get(qc.Opportunity__c);
                Id csMember = (booking != null && booking.CS_Member__c != null)
                    ? booking.CS_Member__c
                    : qc.CS_Member__c;
                Task t = new Task();
                t.OwnerId = csMember != null ? csMember : qc.Inspection_Engineer__c;
                t.Subject = VPL_TASK_SUBJECT;
                t.WhatId = qc.Id;
                t.Status = 'Not Started';
                t.Priority = 'Normal';
                tasksToInsert.add(t);
            }
        }

        tasksToInsert.addAll(externalReinspectionTasks(newRecords, oldMap));

        if (!tasksToInsert.isEmpty()) {
            insert tasksToInsert;
        }

        stampCsMemberFromBooking(newRecords, oldMap, bookings);
    }

    /**
     * A fresh External QC Inspection task for each request the QC Manager has moved from External
     * QC Rectification In-Progress back to External QC Ready for Inspection.
     *
     * Sending a request for External rectification only closes the open External QC Inspection
     * task; the next one waits until the contractor's fixes are done and the QC Manager says so
     * here. The owner follows the same rule as everywhere else in the external stage: the
     * booking's CS member, then the request's, then the QC Manager - never the engineer.
     */
    private static List<Task> externalReinspectionTasks(
        List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap
    ) {
        List<Task> tasks = new List<Task>();
        Set<Id> resetIds = new Set<Id>();
        Set<Id> bookingIds = new Set<Id>();
        for (QC_Request__c qc : newRecords) {
            QC_Request__c oldQC = oldMap.get(qc.Id);
            if (isExternalReinspectionReset(oldQC.QC_Request_Status__c, qc.QC_Request_Status__c)) {
                resetIds.add(qc.Id);
                if (qc.Opportunity__c != null) {
                    bookingIds.add(qc.Opportunity__c);
                }
            }
        }
        if (resetIds.isEmpty()) {
            return tasks;
        }

        Elevated elevated = new Elevated();
        // One open External QC Inspection per request - a second save must not add another.
        Set<Id> alreadyOpen = elevated.requestsWithOpenTask(resetIds, EXTERNAL_TASK_SUBJECT);
        Map<Id, Opportunity> bookings = bookingIds.isEmpty()
            ? new Map<Id, Opportunity>()
            : elevated.opportunitiesById(bookingIds);
        Id qcManager = elevated.qcManagerId();

        for (QC_Request__c qc : newRecords) {
            if (!resetIds.contains(qc.Id) || alreadyOpen.contains(qc.Id)) { continue; }
            Opportunity booking = bookings.get(qc.Opportunity__c);
            Id owner = (booking != null && booking.CS_Member__c != null) ? booking.CS_Member__c
                : qc.CS_Member__c != null ? qc.CS_Member__c
                : qcManager != null ? qcManager
                : qc.OwnerId;
            Task t = new Task();
            t.OwnerId = owner;
            t.Subject = EXTERNAL_TASK_SUBJECT;
            t.WhatId = qc.Id;
            t.Status = 'Not Started';
            t.Priority = 'Normal';
            t.Description = 'The external QC points have been rectified - please re-inspect the unit '
                + 'with the inspection engineer and customer.\nQC Request: ' + qc.Name;
            tasks.add(t);
        }
        return tasks;
    }

    /**
     * Copy the booking's CS member onto the QC Request, without ever failing the user's save.
     *
     * CS_Member__c carries a required lookup filter - today it only accepts the Executive Customer
     * Service role. A booking whose CS member sits in any other role would throw
     * FIELD_FILTER_VALIDATION_EXCEPTION, and doing that in a before trigger would block the
     * engineer from finishing their inspection at all. A blank field is a far smaller problem than
     * that, so this runs as its own partial-success update once the save has already gone through,
     * and the VPL task owner is read from the booking rather than from this field.
     *
     * The write re-enters the trigger, which is wanted: that second pass is what shares the QC
     * Request with the CS member, through the existing shareRecords.
     */
    private static void stampCsMemberFromBooking(
        List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap, Map<Id, Opportunity> bookings
    ) {
        List<QC_Request__c> toStamp = new List<QC_Request__c>();
        for (QC_Request__c qc : newRecords) {
            if (csMemberAlreadyStamped.contains(qc.Id)) { continue; }
            if (!vplIsDue(qc, oldMap.get(qc.Id))) { continue; }
            Opportunity booking = bookings.get(qc.Opportunity__c);
            if (booking == null || booking.CS_Member__c == null) { continue; }
            if (qc.CS_Member__c == booking.CS_Member__c) { continue; }
            csMemberAlreadyStamped.add(qc.Id);
            toStamp.add(new QC_Request__c(Id = qc.Id, CS_Member__c = booking.CS_Member__c));
        }
        if (!toStamp.isEmpty()) {
            new Elevated().stampCsMember(toStamp);
        }
    }

    public static void UpdateDate(List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap ) {
        for (QC_Request__c qc : newRecords) {
            QC_Request__c oldRecord = oldMap.get(qc.Id);

            if (qc.QC_Request_Status__c == 'Internal QC Rectification In-Progress' && oldRecord.QC_Request_Status__c != 'Internal QC Rectification In-Progress') {
                qc.Rectification_Started_At__c = System.now();
                qc.Rectification_Reminder_Sent__c = false;
            }

            if (oldRecord.QC_Request_Status__c == 'Internal QC Rectification In-Progress' && qc.QC_Request_Status__c != 'Internal QC Rectification In-Progress') {
                qc.Rectification_Started_At__c = null;
                qc.Rectification_Reminder_Sent__c = false;
            }
        }
    }

    public static void shareRecords(List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap) {
        List<QC_Request__Share> sharesToInsert = new List<QC_Request__Share>();
        Set<String> newKeys = new Set<String>();     
        Map<Id, Set<Id>> staleUsers = new Map<Id, Set<Id>>(); 
        for (QC_Request__c qc : newRecords) {
            QC_Request__c oldQC = (oldMap == null) ? null : oldMap.get(qc.Id);
            Id oldEngineer = oldQC?.Inspection_Engineer__c;
            Id oldCsMember = oldQC?.CS_Member__c;
            if (qc.Inspection_Engineer__c != null && qc.Inspection_Engineer__c != oldEngineer) {
                addShare(sharesToInsert, newKeys, qc, qc.Inspection_Engineer__c);
            }
            if (qc.CS_Member__c != null && qc.CS_Member__c != oldCsMember) {
                addShare(sharesToInsert, newKeys, qc, qc.CS_Member__c);
            }
            for (Id oldUser : new List<Id>{ oldEngineer, oldCsMember }) {
                if (oldUser != null&& oldUser != qc.Inspection_Engineer__c&& oldUser != qc.CS_Member__c) {
                    if (!staleUsers.containsKey(qc.Id)) {
                        staleUsers.put(qc.Id, new Set<Id>());
                    }
                    staleUsers.get(qc.Id).add(oldUser);
                }
            }
        }
        if (!sharesToInsert.isEmpty()) {
            Database.insert(sharesToInsert, false);
        }
        if (!staleUsers.isEmpty()) {
            List<QC_Request__Share> toDelete = new List<QC_Request__Share>();
            for (QC_Request__Share s : [SELECT Id, ParentId, UserOrGroupId FROM QC_Request__Share WHERE ParentId IN :staleUsers.keySet() AND RowCause = 'Manual']) {
                if (staleUsers.get(s.ParentId).contains(s.UserOrGroupId)) {
                    toDelete.add(s);
                }
            }
            if (!toDelete.isEmpty()) {
                Database.delete(toDelete, false);
            }
        }
    }

    private static void addShare(List<QC_Request__Share> shares, Set<String> seen, QC_Request__c qc, Id userId) {
        if (userId == qc.OwnerId) return;
        if (!seen.add(qc.Id + '-' + userId)) return;
        shares.add(new QC_Request__Share(
            ParentId      = qc.Id,
            UserOrGroupId = userId,
            AccessLevel   = 'Edit',  
            RowCause      = 'Manual'
        ));
    }

    /** The template that tells an engineer an inspection is theirs. */
    private static final String ENGINEER_TEMPLATE = 'QC_Inspection_Engineer_Assigned';

    /**
     * Tells the inspection engineer, as soon as they are tagged on a request, that the work is
     * theirs - on first assignment and on a reassignment to someone else. Until this existed the
     * only signal was a task appearing silently in their list.
     *
     * A mail problem must never stop the save, so anything that goes wrong here is logged and
     * swallowed; the task and the sharing have already been written by this point.
     */
    public static void notifyInspectionEngineers(List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap) {
        Map<Id, Id> engineerByRequest = new Map<Id, Id>();
        for (QC_Request__c qc : newRecords) {
            Id was = oldMap == null ? null : oldMap.get(qc.Id).Inspection_Engineer__c;
            // tagged for the first time, or handed to a different engineer
            if (qc.Inspection_Engineer__c != null && qc.Inspection_Engineer__c != was) {
                engineerByRequest.put(qc.Id, qc.Inspection_Engineer__c);
            }
        }
        if (engineerByRequest.isEmpty()) {
            return;
        }
        try {
            List<EmailTemplate> templates = [
                SELECT Id, Subject, HtmlValue, Body FROM EmailTemplate
                WHERE DeveloperName = :ENGINEER_TEMPLATE LIMIT 1
            ];
            if (templates.isEmpty()) {
                System.debug(LoggingLevel.WARN, 'QC engineer template ' + ENGINEER_TEMPLATE + ' not found');
                return;
            }
            EmailTemplate template = templates[0];

            Map<Id, User> engineers = new Map<Id, User>([
                SELECT Id, Name, Email FROM User WHERE Id IN :engineerByRequest.values()
            ]);
            Map<Id, QC_Request__c> details = new Map<Id, QC_Request__c>([
                SELECT Id, Name, QC_Request_Status__c, Unit__r.Name, Unit__r.Unit_Name_Code__c,
                       Unit__r.Floor__r.Name, Unit__r.Floor__r.Block__r.Name,
                       Unit__r.Floor__r.Block__r.Project__r.Name
                FROM QC_Request__c WHERE Id IN :engineerByRequest.keySet()
            ]);

            String baseUrl = URL.getOrgDomainUrl().toExternalForm();
            List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();

            for (Id requestId : engineerByRequest.keySet()) {
                User engineer = engineers.get(engineerByRequest.get(requestId));
                QC_Request__c qc = details.get(requestId);
                if (engineer == null || String.isBlank(engineer.Email) || qc == null) {
                    continue;
                }
                String status = qc.QC_Request_Status__c == null ? '' : qc.QC_Request_Status__c;
                String stage = status.startsWithIgnoreCase('External') ? 'External QC' : 'Internal QC';

                String unitName = qc.Unit__r == null ? '' : qc.Unit__r.Name;
                String unitCode = qc.Unit__r == null ? null : qc.Unit__r.Unit_Name_Code__c;
                String floor = qc.Unit__r != null && qc.Unit__r.Floor__r != null ? qc.Unit__r.Floor__r.Name : '';
                String block = qc.Unit__r != null && qc.Unit__r.Floor__r != null
                    && qc.Unit__r.Floor__r.Block__r != null ? qc.Unit__r.Floor__r.Block__r.Name : '';
                String project = qc.Unit__r != null && qc.Unit__r.Floor__r != null
                    && qc.Unit__r.Floor__r.Block__r != null
                    && qc.Unit__r.Floor__r.Block__r.Project__r != null
                        ? qc.Unit__r.Floor__r.Block__r.Project__r.Name : '';

                Map<String, String> values = new Map<String, String>{
                    '[[Engineer]]'   => engineer.Name,
                    '[[QC Request]]' => qc.Name,
                    '[[Unit]]'       => String.isBlank(unitCode) ? unitName : unitName + ' (' + unitCode + ')',
                    '[[Project]]'    => project,
                    '[[Location]]'   => (String.isBlank(block) ? '' : block)
                                        + (String.isBlank(floor) ? '' : (String.isBlank(block) ? '' : ', ') + floor),
                    '[[Stage]]'      => stage
                };

                Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
                email.setToAddresses(new List<String>{ engineer.Email });
                email.setSubject(PartnerEmailSender.fill(template.Subject, values));
                email.setHtmlBody(PartnerEmailSender.fillHtml(template.HtmlValue, values));
                if (String.isNotBlank(template.Body)) {
                    email.setPlainTextBody(PartnerEmailSender.fill(template.Body, values));
                }
                email.setSaveAsActivity(false);
                emails.add(email);
            }
            if (!emails.isEmpty()) {
                PartnerEmailSender.send(emails);
            }
        } catch (Exception mailFailed) {
            System.debug(LoggingLevel.ERROR,
                'QC engineer notification failed: ' + mailFailed.getTypeName() + ' - ' + mailFailed.getMessage());
        }
    }

    /**
     * Give the inspection engineer read access to the booking behind the QC Request.
     *
     * Opportunity is Private in both orgs, so an engineer sent out to inspect a unit cannot see
     * the booking it belongs to. That is why the CS member could not be read when they completed
     * the checklist, and why the VPL task landed back on them instead.
     *
     * Read is all they need. They never edit the booking, and the DLP write the checklist screen
     * performs is already done in its own elevated context.
     *
     * Manual is the only row cause available: Apex sharing reasons exist for custom objects only.
     * Salesforce deletes manual shares when an Opportunity changes owner, and the CS round robin
     * at SPA Creation does change the owner, so a booking that moves stage later loses the share.
     * scripts/apex/qc_share_opportunities.apex re-asserts them all and can be re-run any time.
     */
    public static void shareOpportunityWithEngineer(
        List<QC_Request__c> newRecords, Map<Id, QC_Request__c> oldMap
    ) {
        Set<Id> opportunityIds = new Set<Id>();
        Set<Id> userIds = new Set<Id>();
        Map<String, ShareRequest> wanted = new Map<String, ShareRequest>();
        Map<Id, Set<Id>> maybeStale = new Map<Id, Set<Id>>();

        for (QC_Request__c qc : newRecords) {
            QC_Request__c oldQC = (oldMap == null) ? null : oldMap.get(qc.Id);
            Id oldEngineer = (oldQC == null) ? null : oldQC.Inspection_Engineer__c;
            Id oldBooking = (oldQC == null) ? null : oldQC.Opportunity__c;

            Boolean changed = qc.Inspection_Engineer__c != oldEngineer || qc.Opportunity__c != oldBooking;
            if (qc.Inspection_Engineer__c != null && qc.Opportunity__c != null && changed) {
                wanted.put(
                    shareKey(qc.Opportunity__c, qc.Inspection_Engineer__c),
                    new ShareRequest(qc.Opportunity__c, qc.Inspection_Engineer__c)
                );
                opportunityIds.add(qc.Opportunity__c);
                userIds.add(qc.Inspection_Engineer__c);
            }

            // Somebody was taken off this request, or it was pointed at a different booking.
            if (oldEngineer != null && oldBooking != null && changed) {
                if (!maybeStale.containsKey(oldBooking)) {
                    maybeStale.put(oldBooking, new Set<Id>());
                }
                maybeStale.get(oldBooking).add(oldEngineer);
                opportunityIds.add(oldBooking);
                userIds.add(oldEngineer);
            }
        }
        if (opportunityIds.isEmpty()) { return; }

        Elevated elevated = new Elevated();
        Map<Id, Opportunity> bookings = elevated.opportunitiesById(opportunityIds);
        Map<String, OpportunityShare> existing = new Map<String, OpportunityShare>();
        for (OpportunityShare s : elevated.manualShares(opportunityIds, userIds)) {
            existing.put(shareKey(s.OpportunityId, s.UserOrGroupId), s);
        }

        List<OpportunityShare> toGrant = new List<OpportunityShare>();
        for (String key : wanted.keySet()) {
            if (existing.containsKey(key)) { continue; }
            ShareRequest want = wanted.get(key);
            Opportunity booking = bookings.get(want.bookingId);
            // Sharing a record with its own owner is rejected, and would be pointless anyway.
            if (booking == null || booking.OwnerId == want.userId) { continue; }
            toGrant.add(new OpportunityShare(
                OpportunityId = want.bookingId,
                UserOrGroupId = want.userId,
                OpportunityAccessLevel = 'Read',
                RowCause = 'Manual'
            ));
        }
        if (!toGrant.isEmpty()) {
            elevated.grant(toGrant);
        }

        // Take access away only when that person no longer inspects anything on that booking.
        // Several QC Requests can point at one booking, so a blanket delete would cut off an
        // engineer who is still working on it.
        if (!maybeStale.isEmpty()) {
            Set<String> stillWorking = elevated.engineersStillOnBookings(maybeStale);
            List<OpportunityShare> toRevoke = new List<OpportunityShare>();
            for (Id bookingId : maybeStale.keySet()) {
                for (Id userId : maybeStale.get(bookingId)) {
                    String key = shareKey(bookingId, userId);
                    if (stillWorking.contains(key) || wanted.containsKey(key)) { continue; }
                    if (existing.containsKey(key)) {
                        toRevoke.add(existing.get(key));
                    }
                }
            }
            if (!toRevoke.isEmpty()) {
                elevated.revoke(toRevoke);
            }
        }
    }

    private static String shareKey(Id opportunityId, Id userId) {
        return String.valueOf(opportunityId) + '|' + String.valueOf(userId);
    }

    /** One booking-and-engineer pair waiting to be shared. */
    private class ShareRequest {
        Id bookingId;
        Id userId;
        ShareRequest(Id bookingId, Id userId) {
            this.bookingId = bookingId;
            this.userId = userId;
        }
    }

    /**
     * Reads and writes that must not be limited by the running user's record access.
     *
     * The handler itself declares no sharing, so it inherits whatever the caller has - normally
     * ChecklistFormController, which is `with sharing`. Everything in here is deliberately narrow:
     * the booking's owner and CS member, the share rows, and the VPL tasks already raised.
     */
    /**
     * This class is API 67, where SOQL and DML default to USER mode - and user mode re-applies
     * SHARING as well as CRUD/FLS, even inside a `without sharing` class. Every statement here
     * therefore states system mode explicitly.
     *
     * Without it the booking read below came back empty for anyone who could not already see the
     * booking (Opportunity is Private), so `bookings.get(...)` was null, the grant was skipped,
     * and the engineer never got access - which is why the Opportunity lookup on a QC Request
     * showed blank to the whole QC team. The same silence stopped the CS member being stamped.
     */
    private without sharing class Elevated {

        Map<Id, Opportunity> opportunitiesById(Set<Id> opportunityIds) {
            return new Map<Id, Opportunity>([
                SELECT Id, OwnerId, CS_Member__c
                FROM Opportunity
                WHERE Id IN :opportunityIds
                WITH SYSTEM_MODE
            ]);
        }

        /** Read in system mode: the engineer's task is not visible to everyone who can reset. */
        Set<Id> requestsWithOpenInspection(Set<Id> qcRequestIds) {
            return requestsWithOpenTask(qcRequestIds, INSPECTION_TASK_SUBJECT);
        }

        Set<Id> requestsWithOpenTask(Set<Id> qcRequestIds, String subject) {
            Set<Id> found = new Set<Id>();
            for (Task t : [
                SELECT WhatId FROM Task
                WHERE WhatId IN :qcRequestIds AND Subject = :subject
                AND IsClosed = false
                WITH SYSTEM_MODE
            ]) {
                found.add(t.WhatId);
            }
            return found;
        }

        /** The Senior Manager QA, the same person ChecklistFormController hands the step to. */
        Id qcManagerId() {
            List<User> managers = [
                SELECT Id FROM User
                WHERE UserRole.Name = 'Senior Manager QA' AND IsActive = true
                WITH SYSTEM_MODE ORDER BY CreatedDate ASC LIMIT 1
            ];
            return managers.isEmpty() ? null : managers[0].Id;
        }

        Id notificationTypeId(String developerName) {
            List<CustomNotificationType> types = [
                SELECT Id FROM CustomNotificationType
                WHERE DeveloperName = :developerName WITH SYSTEM_MODE LIMIT 1
            ];
            return types.isEmpty() ? null : types[0].Id;
        }

        /** Active bookings on these units that have a CS member to tell. */
        List<Opportunity> bookingsWithCsMember(Set<Id> unitIds) {
            return [
                SELECT Id, Name, CS_Member__c, Unit__r.Name
                FROM Opportunity
                WHERE Unit__c IN :unitIds AND CS_Member__c != null AND StageName != 'Cancelled'
                WITH SYSTEM_MODE
            ];
        }

        void markUnitsInternalQcDone(Set<Id> unitIds) {
            List<Unit__c> toTick = new List<Unit__c>();
            for (Unit__c u : [
                SELECT Id FROM Unit__c
                WHERE Id IN :unitIds AND Internal_QC_Done__c = false
                WITH SYSTEM_MODE
            ]) {
                toTick.add(new Unit__c(Id = u.Id, Internal_QC_Done__c = true));
            }
            if (!toTick.isEmpty()) {
                Database.update(toTick, AccessLevel.SYSTEM_MODE);
            }
        }

        Set<Id> requestsWithAVplTask(Set<Id> qcRequestIds) {
            Set<Id> found = new Set<Id>();
            for (Task t : [
                SELECT WhatId FROM Task
                WHERE WhatId IN :qcRequestIds AND Subject = :VPL_TASK_SUBJECT
                WITH SYSTEM_MODE
            ]) {
                found.add(t.WhatId);
            }
            return found;
        }

        List<OpportunityShare> manualShares(Set<Id> opportunityIds, Set<Id> userIds) {
            return [
                SELECT Id, OpportunityId, UserOrGroupId
                FROM OpportunityShare
                WHERE OpportunityId IN :opportunityIds
                AND UserOrGroupId IN :userIds
                AND RowCause = 'Manual'
                WITH SYSTEM_MODE
            ];
        }

        /**
         * Booking-and-user keys where that user is still the engineer on some request.
         *
         * This runs after the save, so the query already sees the new values - a request the
         * person was just taken off will not match.
         */
        Set<String> engineersStillOnBookings(Map<Id, Set<Id>> candidates) {
            Set<Id> bookingIds = candidates.keySet();
            Set<Id> userIds = new Set<Id>();
            for (Set<Id> users : candidates.values()) {
                userIds.addAll(users);
            }
            Set<String> stillWorking = new Set<String>();
            for (QC_Request__c qc : [
                SELECT Opportunity__c, Inspection_Engineer__c
                FROM QC_Request__c
                WHERE Opportunity__c IN :bookingIds
                AND Inspection_Engineer__c IN :userIds
                WITH SYSTEM_MODE
            ]) {
                stillWorking.add(shareKey(qc.Opportunity__c, qc.Inspection_Engineer__c));
            }
            return stillWorking;
        }

        void stampCsMember(List<QC_Request__c> records) {
            Database.SaveResult[] results = Database.update(records, false, AccessLevel.SYSTEM_MODE);
            for (Integer i = 0; i < results.size(); i++) {
                if (!results[i].isSuccess()) {
                    System.debug(LoggingLevel.WARN, 'QC Request ' + records[i].Id
                        + ' CS member not stamped: ' + results[i].getErrors()[0].getMessage());
                }
            }
        }

        void grant(List<OpportunityShare> shares) {
            Database.insert(shares, false, AccessLevel.SYSTEM_MODE);
        }

        void revoke(List<OpportunityShare> shares) {
            Database.delete(shares, false, AccessLevel.SYSTEM_MODE);
        }
    }
}