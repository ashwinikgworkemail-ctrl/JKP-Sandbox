/**
 * The Defect Liability Period lane (BRD QC 13 - QC 18).
 *
 *   QC 13  the booking enters DLP-Active when the handover's "Sales Deed & Registration" task closes,
 *          on the DLP dates already stored on the unit (never recomputed). No dates: the activation
 *          is blocked and the QC Manager told; it then happens the moment the dates are entered.
 *   QC 14  a ticket can be raised only for a unit whose DLP is running - by the customer on the
 *          Customer App / portal, or by the QC team for a phone or email report. The rule sits here,
 *          in the trigger, so no screen or API can get round it (D-25, OP-19).
 *   QC 15  the DLP Manager triages: severity and team, both required.
 *   QC 16  the SLA clock starts at triage and stops at "Waiting for Customer's Acknowledgement";
 *          the escalations themselves are sent by runSlaWatch.
 *   QC 17  follow-ups are dated notes; the resolution must be recorded before the customer is asked
 *          to acknowledge.
 *   QC 18  closure only from the acknowledgement state: the customer's Resolved button (path A), or
 *          the DLP Manager with the confirmation reference (path B). A dispute returns the ticket to
 *          In-Progress and the clock resumes. When the last open ticket closes, the booking returns
 *          to DLP-Active.
 *
 * The ticket's status and its SLA fields move only through the three tasks below, never by typing.
 * DlpIssueController is the screen; DlpNotices sends the bells, emails and app notifications.
 */
public without sharing class Case_DlpIssue {

    public static final String CASE_TYPE = 'DLP Issue';

    public static final String STATUS_NEW         = 'New';
    public static final String STATUS_IN_PROGRESS = 'In-Progress';
    public static final String STATUS_WAITING     = 'Waiting for Customer\'s Acknowledgement';
    public static final String STATUS_CLOSED      = 'Issue Closed';

    public static final String STAGE_HANDOVER    = 'Handover';
    public static final String STAGE_ACTIVE      = 'DLP-Active';
    public static final String STAGE_IN_PROGRESS = 'DLP-In-Progress';
    public static final String STAGE_CANCELLED   = 'Cancelled';

    // The three steps of a ticket, each a task the Next Action screen opens on
    public static final String TASK_TRIAGE     = 'DLP Ticket Triage';
    public static final String TASK_RESOLUTION = 'DLP Issue Resolution';
    public static final String TASK_ACK        = 'DLP Customer Acknowledgement';
    // Completed tasks that only record something on the ticket's timeline
    public static final String LOG_FOLLOW_UP  = 'DLP Follow-up';
    public static final String LOG_REGRADE    = 'DLP Severity Re-graded';
    public static final String LOG_REASSIGN   = 'DLP Team Re-assigned';
    public static final String LOG_ESCALATION = 'DLP SLA Escalation';
    public static final String LOG_DISPUTE    = 'DLP Fix Disputed';

    public static final String SALES_DEED_TASK = 'Sales Deed & Registration';

    public static final String ROLE_DLP_MANAGER = 'Assistant Manager QA Ops';
    public static final String ROLE_QC_MANAGER  = 'Senior Manager QA';
    // OP-1: the team list is still open, so a team is a public group with this prefix
    public static final String TEAM_GROUP_PREFIX = 'DLP Team - ';

    public static final String ORIGIN_APP = 'Web';

    public static final String CLOSE_APP   = 'Customer App - Resolved';
    public static final String CLOSE_EMAIL = 'Confirmed by Email';
    public static final String CLOSE_CALL  = 'Confirmed by Call';

    // On the acknowledgement task: Approved = closed on the customer's confirmation, Rejected = disputed
    public static final String DECISION_CLOSE   = 'Approved';
    public static final String DECISION_DISPUTE = 'Rejected';

    // QC 16: the resolution target, which is also the first escalation point, in calendar hours (D-7)
    public static final Map<String, Integer> TARGET_HOURS = new Map<String, Integer>{
        'P1' => 4, 'P2' => 48, 'P3' => 168
    };
    // D-8: after the first escalation, one every second day until the status moves
    public static final Integer REPEAT_HOURS = 48;

    public static final String TASK_OPEN = 'Not Started';

    /** Set while this lane saves a ticket itself, so the "move only through the steps" rule lets it through. */
    @TestVisible
    private static Boolean systemIsSaving = false;
    /** Tickets being settled after the insert (settleAfterInsert), with the owner each must keep. */
    private static Map<Id, Id> settling = new Map<Id, Id>();

    /** What only the lane may change on a ticket once it is raised. */
    private static final List<Schema.SObjectField> LANE_FIELDS = new List<Schema.SObjectField>{
        Case.Status, Case.Unit__c, Case.Opportunity__c,
        Case.DLP_Severity__c, Case.DLP_Team__c, Case.DLP_SLA_Start__c, Case.DLP_Target_By__c,
        Case.DLP_Next_Escalation__c, Case.DLP_Escalation_Count__c, Case.DLP_Last_Escalated_On__c,
        Case.DLP_SLA_Stopped_On__c, Case.DLP_SLA_Outcome__c, Case.DLP_Resolution_Details__c,
        Case.DLP_Resolved_By__c, Case.DLP_Resolved_On__c, Case.DLP_Closure_Method__c,
        Case.DLP_Confirmation_Reference__c, Case.DLP_Confirmation_Date__c, Case.DLP_Closed_By__c
    };

    public static Boolean isDLP(String caseType) {
        return String.isNotBlank(caseType) && caseType.trim().equalsIgnoreCase(CASE_TYPE);
    }

    public static Boolean isDLP(Case record) {
        return record != null && isDLP(record.Type);
    }

    public static Boolean isClosed(Task t) {
        return t.Status == 'Completed' || t.Status == 'Closed';
    }

    // ====================================================================================
    // 1. BEFORE SAVE - INTAKE (QC 14) AND THE TICKET'S OWN RULES
    // ====================================================================================
    /**
     * Runs last in the before-save chain, after Case_DeedOfAssignment.tagBeforeSave has tagged the
     * customer, booking and owner - this lane then sets its own owner, the DLP Manager.
     */
    public static void beforeSave(List<Case> records, Map<Id, Case> oldMap) {
        List<Case> intake = new List<Case>();
        for (Case record : records) {
            Case before = oldMap == null ? null : oldMap.get(record.Id);
            if (!isDLP(record)) {
                if (before != null && isDLP(before) && before.Status != STATUS_NEW && !systemIsSaving) {
                    record.Type.addError('This DLP ticket is already being worked on, so it cannot become '
                        + 'another type of ticket. Raise a separate ticket for anything else.');
                }
                continue;
            }
            if (before != null && settling.containsKey(record.Id)) {
                // Linking the booking must not hand the ticket to the booking's CS member, which is what
                // tagBeforeSave does to any case whose booking is new to it. The DLP Manager gets it.
                record.OwnerId = settling.get(record.Id);
                continue;
            }
            if (before == null || !isDLP(before)) {
                intake.add(record);
            } else if (!systemIsSaving) {
                guardUpdate(record, before);
            }
        }
        if (!intake.isEmpty()) {
            checkIntake(intake);
        }
    }

    /** QC 17.7 / QC 18.5 / 18.8: the status and SLA move only through the steps; a closed ticket is read-only. */
    private static void guardUpdate(Case record, Case before) {
        if (before.Status == STATUS_CLOSED) {
            record.addError('This DLP ticket is closed and can no longer be changed. If the defect has come '
                + 'back, raise a new ticket while the Defect Liability Period is running.');
            return;
        }
        for (Schema.SObjectField field : LANE_FIELDS) {
            if (record.get(field) != before.get(field)) {
                if (field == Case.Status) {
                    record.Status.addError('The status of a DLP ticket moves only through its steps. Use '
                        + 'Next Action on the open task.');
                } else if (field == Case.Unit__c || field == Case.Opportunity__c) {
                    record.addError(field, 'A DLP ticket stays on the unit it was raised for. If it was raised '
                        + 'on the wrong unit, raise a new ticket on the right one.');
                } else {
                    record.addError(field, 'This is set through Next Action on the open task, so the reason and '
                        + 'the time are recorded with it.');
                }
                return;
            }
        }
        if (record.Location__c != before.Location__c || record.Master_Category__c != before.Master_Category__c
                || record.Sub_category__c != before.Sub_category__c) {
            defectIsPlaced(record);
        }
    }

    /** Location -> category -> sub category, as the Customer App and the portal offer them. */
    private static Map<String, Map<String, Set<String>>> defectTree;

    /**
     * QC 14.2: where the defect is - the location, the category and the sub category, all three, and the sub
     * category one of those offered for that location and category (Case Sub Category Option, the same list
     * the Customer App and the portal show). The internal form cannot filter the sub category by two fields,
     * so this is where a mismatched pick is caught.
     */
    private static Boolean defectIsPlaced(Case record) {
        if (String.isBlank(record.Location__c) || String.isBlank(record.Master_Category__c)
                || String.isBlank(record.Sub_category__c)) {
            Schema.SObjectField missing = String.isBlank(record.Location__c) ? Case.Location__c
                : String.isBlank(record.Master_Category__c) ? Case.Master_Category__c : Case.Sub_category__c;
            record.addError(missing, 'Say where the defect is: pick the location, the category and the sub category.');
            return false;
        }
        if (defectTree == null) {
            defectTree = new Map<String, Map<String, Set<String>>>();
            for (API_PicklistValues.LocationOptionWrapper location : API_PicklistValues.caseLocationOptions()) {
                Map<String, Set<String>> categories = new Map<String, Set<String>>();
                for (API_PicklistValues.MasterCategoryOptionWrapper category : location.masterCategories) {
                    Set<String> subs = new Set<String>();
                    for (API_PicklistValues.SubCategoryOptionWrapper sub : category.subCategories) {
                        subs.add(sub.value.normalizeSpace());
                    }
                    categories.put(category.value, subs);
                }
                defectTree.put(location.value, categories);
            }
        }
        Map<String, Set<String>> categories = defectTree.get(record.Location__c);
        Set<String> subs = categories == null ? null : categories.get(record.Master_Category__c);
        if (subs == null) {
            record.addError(Case.Master_Category__c, record.Master_Category__c + ' is not a category for the '
                + record.Location__c + '. Pick the category again.');
            return false;
        }
        if (!subs.contains(record.Sub_category__c.normalizeSpace())) {
            List<String> offered = new List<String>(subs);
            offered.sort();
            record.addError(Case.Sub_category__c, record.Sub_category__c + ' is not a sub category of '
                + record.Master_Category__c + ' in the ' + record.Location__c + '. Pick one of: '
                + String.join(offered, ', ') + '.');
            return false;
        }
        return true;
    }

    /** QC 14: who may raise the ticket, for which unit, and when. */
    private static void checkIntake(List<Case> records) {
        Boolean isCustomer = isCommunityUser();
        Id customerAccountId = isCustomer ? myAccountId() : null;

        // A ticket raised from the booking carries the unit through it
        Set<Id> bookingIds = new Set<Id>();
        for (Case record : records) {
            if (record.Unit__c == null && record.Opportunity__c != null) {
                bookingIds.add(record.Opportunity__c);
            }
        }
        Map<Id, Opportunity> unitOfBooking = bookingIds.isEmpty() ? new Map<Id, Opportunity>()
            : new Map<Id, Opportunity>([SELECT Id, Unit__c FROM Opportunity WHERE Id IN :bookingIds WITH SYSTEM_MODE]);
        Set<Id> unitIds = new Set<Id>();
        for (Case record : records) {
            if (record.Unit__c == null && unitOfBooking.containsKey(record.Opportunity__c)) {
                record.Unit__c = unitOfBooking.get(record.Opportunity__c).Unit__c;
            }
            if (record.Unit__c != null) {
                unitIds.add(record.Unit__c);
            }
        }
        Map<Id, Unit__c> units = unitsWithLiveBooking(unitIds);
        Id dlpManager = dlpManagerId();

        for (Case record : records) {
            if (record.Unit__c == null) {
                record.Unit__c.addError('Pick the unit the defect is in. A DLP ticket is always raised against a unit.');
                continue;
            }
            Unit__c unit = units.get(record.Unit__c);
            Opportunity booking = unit == null ? null : liveBooking(unit);
            String problem = windowProblem(unit, booking, Date.today());
            if (problem != null) {
                record.addError(problem);
                continue;
            }
            if (isCustomer && booking.AccountId != customerAccountId) {
                record.addError('You can only raise a ticket for your own unit.');
                continue;
            }
            if (String.isBlank(record.Description)) {
                record.Description.addError('Describe the defect: what it is and where it is.');
                continue;
            }
            if (String.isNotBlank(record.DLP_Severity__c) || String.isNotBlank(record.DLP_Team__c)) {
                record.addError('The severity and the team are set at triage by the DLP Manager, after the ticket '
                    + 'is raised. Leave them blank.');
                continue;
            }
            if (!defectIsPlaced(record)) {
                continue;
            }
            if (isCustomer) {
                // QC 14.1: raised by the customer themselves on the app or the portal
                record.Origin = ORIGIN_APP;
                if (record.ContactId == null) {
                    record.ContactId = myContactId();
                }
            } else if (String.isBlank(record.Origin)) {
                // D-13: the QC team raises a phone or email report on the customer's behalf
                record.Origin.addError('Choose how the customer reported this: Phone or Email.');
                continue;
            }
            record.Status = STATUS_NEW;
            record.Opportunity__c = booking.Id;
            if (record.AccountId == null) {
                record.AccountId = booking.AccountId;
            }
            if (record.Project__c == null) {
                record.Project__c = projectOf(unit, booking);
            }
            if (String.isBlank(record.Subject)) {
                record.Subject = 'DLP Issue - ' + unit.Unit_Name_Code__c;
            }
            if (dlpManager != null) {
                // A QC officer may not create a case owned by someone else ("insufficient access rights on
                // cross-reference id"), so their ticket is saved as theirs and handed to the DLP Manager
                // straight after the insert (settleAfterInsert). The customer's ticket is saved by the portal
                // or the app in system mode and goes to the DLP Manager at once.
                record.OwnerId = (record.Id == null && !isCustomer) ? UserInfo.getUserId() : dlpManager;
            }
        }
        leaveOffWhatTheRaiserCannotRead(records);
    }

    private static Id projectOf(Unit__c unit, Opportunity booking) {
        if (unit != null && unit.Floor__r != null && unit.Floor__r.Block__r != null
                && unit.Floor__r.Block__r.Project__c != null) {
            return unit.Floor__r.Block__r.Project__c;
        }
        return booking == null ? null : booking.Project__c;
    }

    /**
     * Salesforce refuses to save a record whose lookups point at records the person saving cannot read
     * ("insufficient access rights on cross-reference id"). The QC team raising a phone or email report
     * (D-13) cannot read bookings or projects - and, where accounts are private (QA), not the customer's
     * account or contact either - and is not given that access for this: those links are left off here and
     * put on straight after the insert, in system mode, from the unit's live booking (settleAfterInsert).
     */
    private static void leaveOffWhatTheRaiserCannotRead(List<Case> records) {
        Set<Id> pointedAt = new Set<Id>();
        for (Case record : records) {
            if (record.Opportunity__c != null) {
                pointedAt.add(record.Opportunity__c);
            }
            if (record.Project__c != null) {
                pointedAt.add(record.Project__c);
            }
            if (record.AccountId != null) {
                pointedAt.add(record.AccountId);
            }
            if (record.ContactId != null) {
                pointedAt.add(record.ContactId);
            }
        }
        if (pointedAt.isEmpty()) {
            return;
        }
        Set<Id> readable = new Set<Id>();
        List<Id> ids = new List<Id>(pointedAt);
        // UserRecordAccess takes at most 200 records a query
        for (Integer start = 0; start < ids.size(); start += 200) {
            List<Id> chunk = new List<Id>();
            for (Integer i = start; i < Math.min(start + 200, ids.size()); i++) {
                chunk.add(ids[i]);
            }
            for (UserRecordAccess access : [
                SELECT RecordId, HasReadAccess FROM UserRecordAccess
                WHERE UserId = :UserInfo.getUserId() AND RecordId IN :chunk
            ]) {
                if (access.HasReadAccess) {
                    readable.add(access.RecordId);
                }
            }
        }
        for (Case record : records) {
            if (record.Opportunity__c != null && !readable.contains(record.Opportunity__c)) {
                record.Opportunity__c = null;
            }
            if (record.Project__c != null && !readable.contains(record.Project__c)) {
                record.Project__c = null;
            }
            if (record.AccountId != null && !readable.contains(record.AccountId)) {
                record.AccountId = null;
            }
            if (record.ContactId != null && !readable.contains(record.ContactId)) {
                record.ContactId = null;
            }
        }
    }

    /**
     * The after-insert half of what the raiser could not do: hands the ticket to the DLP Manager and puts the
     * booking and project on (see checkIntake and leaveOffWhatTheRaiserCannotRead). Returns each ticket's owner.
     */
    private static Map<Id, Id> settleAfterInsert(List<Case> started, Set<Id> bookingIds) {
        Map<Id, Id> ownerOf = new Map<Id, Id>();
        Id manager = dlpManagerId();
        Set<Id> unitIds = new Set<Id>();
        for (Case record : started) {
            ownerOf.put(record.Id, record.OwnerId);
            if (record.Unit__c != null && (record.Opportunity__c == null || record.Project__c == null
                    || record.AccountId == null || record.ContactId == null)) {
                unitIds.add(record.Unit__c);
            }
        }
        Map<Id, Unit__c> units = unitIds.isEmpty() ? new Map<Id, Unit__c>() : unitsWithLiveBooking(unitIds);
        // The customer's contact, when the booking names none: the first contact of the booking's account
        Map<Id, Id> firstContactOf = new Map<Id, Id>();
        Set<Id> accountsWithoutContact = new Set<Id>();
        for (Case record : started) {
            Opportunity booking = liveBooking(units.get(record.Unit__c));
            if (record.ContactId == null && booking != null && booking.ContactId == null && booking.AccountId != null) {
                accountsWithoutContact.add(booking.AccountId);
            }
        }
        if (!accountsWithoutContact.isEmpty()) {
            for (Contact person : [
                SELECT Id, AccountId FROM Contact WHERE AccountId IN :accountsWithoutContact
                WITH SYSTEM_MODE ORDER BY CreatedDate
            ]) {
                if (!firstContactOf.containsKey(person.AccountId)) {
                    firstContactOf.put(person.AccountId, person.Id);
                }
            }
        }
        List<Case> changes = new List<Case>();
        for (Case record : started) {
            Case change = new Case(Id = record.Id);
            Boolean changed = false;
            if (manager != null && record.OwnerId != manager) {
                change.OwnerId = manager;
                ownerOf.put(record.Id, manager);
                changed = true;
            }
            Unit__c unit = units.get(record.Unit__c);
            if (unit != null) {
                Opportunity booking = liveBooking(unit);
                if (record.Opportunity__c == null && booking != null) {
                    change.Opportunity__c = booking.Id;
                    bookingIds.add(booking.Id);
                    changed = true;
                }
                Id projectId = projectOf(unit, booking);
                if (record.Project__c == null && projectId != null) {
                    change.Project__c = projectId;
                    changed = true;
                }
                if (record.AccountId == null && booking != null && booking.AccountId != null) {
                    change.AccountId = booking.AccountId;
                    changed = true;
                }
                if (record.ContactId == null && booking != null) {
                    Id contactId = booking.ContactId != null ? booking.ContactId : firstContactOf.get(booking.AccountId);
                    if (contactId != null) {
                        change.ContactId = contactId;
                        changed = true;
                    }
                }
            }
            if (changed) {
                changes.add(change);
                settling.put(record.Id, ownerOf.get(record.Id));
            }
        }
        try {
            saveTickets(changes);
        } finally {
            settling.clear();
        }
        return ownerOf;
    }

    /**
     * Why a ticket cannot be raised on this unit today, or null when it can. The one window rule -
     * the portal, the mobile API and the trigger all ask here (QC 13 activation, D-25).
     */
    public static String windowProblem(Unit__c unit, Opportunity booking, Date onDay) {
        if (unit == null) {
            return 'That unit could not be found.';
        }
        String name = String.isBlank(unit.Unit_Name_Code__c) ? 'This unit' : unit.Unit_Name_Code__c;
        if (booking == null) {
            return name + ' has no live booking, so it has no Defect Liability Period.';
        }
        if (booking.StageName != STAGE_ACTIVE && booking.StageName != STAGE_IN_PROGRESS) {
            return 'The Defect Liability Period of ' + name + ' has not started: it starts when the handover is '
                + 'completed.';
        }
        if (unit.DLP_Start_Date__c == null || unit.DLP_End_Date__c == null) {
            return name + ' has no DLP dates, so a defect ticket cannot be raised yet. The QC team must enter them.';
        }
        if (onDay < unit.DLP_Start_Date__c) {
            return 'The Defect Liability Period of ' + name + ' starts on ' + fmt(unit.DLP_Start_Date__c) + '.';
        }
        if (onDay > unit.DLP_End_Date__c) {
            return 'The Defect Liability Period of ' + name + ' ended on ' + fmt(unit.DLP_End_Date__c)
                + '. Once the window has closed, a defect ticket can no longer be raised.';
        }
        return null;
    }

    /** The units with their DLP dates and every booking on them, newest first. */
    public static Map<Id, Unit__c> unitsWithLiveBooking(Set<Id> unitIds) {
        if (unitIds == null || unitIds.isEmpty()) {
            return new Map<Id, Unit__c>();
        }
        return new Map<Id, Unit__c>([
            SELECT Id, Name, Unit_Name_Code__c, DLP_Start_Date__c, DLP_End_Date__c,
                   Floor__r.Block__r.Name, Floor__r.Block__r.Project__c, Floor__r.Block__r.Project__r.Name,
                   (SELECT Id, Name, StageName, AccountId, Account.Name, ContactId, Project__c, CS_Member__c
                    FROM Opportunities__r WHERE StageName != :STAGE_CANCELLED ORDER BY CreatedDate DESC LIMIT 1)
            FROM Unit__c WHERE Id IN :unitIds WITH SYSTEM_MODE
        ]);
    }

    public static Opportunity liveBooking(Unit__c unit) {
        return unit == null || unit.Opportunities__r == null || unit.Opportunities__r.isEmpty()
            ? null : unit.Opportunities__r[0];
    }

    // ====================================================================================
    // 2. AFTER THE TICKET IS RAISED (QC 14.3 - 14.5)
    // ====================================================================================
    /** On insert (oldMap null), or when a case is re-typed as a DLP Issue. */
    public static void handleCaseTyped(List<Case> records, Map<Id, Case> oldMap) {
        List<Case> started = new List<Case>();
        for (Case record : records) {
            Case before = oldMap == null ? null : oldMap.get(record.Id);
            if (isDLP(record) && (before == null || !isDLP(before)) && record.Status == STATUS_NEW) {
                started.add(record);
            }
        }
        if (started.isEmpty()) {
            return;
        }
        Set<Id> caseIds = new Map<Id, Case>(started).keySet();
        Set<Id> alreadyTriaging = new Set<Id>();
        for (Task t : [SELECT WhatId FROM Task WHERE WhatId IN :caseIds AND Subject = :TASK_TRIAGE WITH SYSTEM_MODE]) {
            alreadyTriaging.add(t.WhatId);
        }
        List<Task> toRaise = new List<Task>();
        Set<Id> bookingIds = new Set<Id>();
        List<Id> folders = new List<Id>();
        Map<Id, Id> ownerOf = settleAfterInsert(started, bookingIds);
        for (Case record : started) {
            if (record.Opportunity__c != null) {
                bookingIds.add(record.Opportunity__c);
            }
            if (String.isBlank(record.Document_Id__c)) {
                folders.add(record.Id);
            }
            if (alreadyTriaging.contains(record.Id)) {
                continue;
            }
            toRaise.add(newTask(record.Id, ownerOf.get(record.Id), TASK_TRIAGE, 'High',
                'A defect has been reported on this unit during its Defect Liability Period.\n\n'
                + 'Use Next Action to set the severity (P1, P2 or P3) and the concerned team - both are '
                + 'required. The SLA clock starts when you save.'));
        }
        if (!toRaise.isEmpty()) {
            Database.insert(toRaise, AccessLevel.SYSTEM_MODE);
        }
        syncStages(bookingIds);
        DlpNotices.newTickets(caseIds);
        createDocumentFolders(folders);
    }

    private static void createDocumentFolders(List<Id> caseIds) {
        if (caseIds.isEmpty() || Test.isRunningTest()) {
            return;
        }
        try {
            System.enqueueJob(new CreateSharePointFoldersQueueable(caseIds));
        } catch (Exception couldNotQueue) {
            System.debug(LoggingLevel.ERROR, 'DLP ticket folders were not queued: ' + couldNotQueue.getMessage());
        }
    }

    // ====================================================================================
    // 3. BEFORE A TASK CLOSES - WHAT EACH STEP NEEDS
    // ====================================================================================
    public static void validateTaskClosure(List<Task> records, Map<Id, Task> oldMap) {
        Map<Id, List<Task>> closingByCase = new Map<Id, List<Task>>();
        for (Task t : records) {
            Task before = oldMap.get(t.Id);
            if (!isStep(t.Subject) || t.WhatId == null || t.WhatId.getSObjectType() != Case.SObjectType) {
                continue;
            }
            if (isClosed(before) && !isClosed(t)) {
                t.Status.addError('A completed DLP step cannot be reopened. The ticket moves on through its '
                    + 'open task.');
                continue;
            }
            if (isClosed(t) && !isClosed(before)) {
                if (!closingByCase.containsKey(t.WhatId)) {
                    closingByCase.put(t.WhatId, new List<Task>());
                }
                closingByCase.get(t.WhatId).add(t);
            }
        }
        if (closingByCase.isEmpty()) {
            return;
        }
        Map<Id, Case> tickets = ticketsById(closingByCase.keySet());
        for (Id caseId : closingByCase.keySet()) {
            Case ticket = tickets.get(caseId);
            for (Task t : closingByCase.get(caseId)) {
                if (ticket == null || !isDLP(ticket)) {
                    continue;
                }
                String problem = stepProblem(t, ticket);
                if (problem != null) {
                    t.addError(problem);
                }
            }
        }
    }

    private static String stepProblem(Task t, Case ticket) {
        if (t.Subject == TASK_TRIAGE) {
            if (ticket.Status != STATUS_NEW) {
                return 'This ticket has already been triaged.';
            }
            if (String.isBlank(ticket.DLP_Severity__c) || String.isBlank(ticket.DLP_Team__c)) {
                return 'Set the severity and the concerned team first - both are required at triage. Use Next Action.';
            }
        } else if (t.Subject == TASK_RESOLUTION) {
            if (ticket.Status != STATUS_IN_PROGRESS) {
                return 'Only a ticket that is In-Progress can be sent to the customer for acknowledgement.';
            }
            if (String.isBlank(ticket.DLP_Resolution_Details__c) || String.isBlank(ticket.DLP_Resolved_By__c)
                    || ticket.DLP_Resolved_On__c == null) {
                return 'Record the resolution first - what was done, by whom and when. Use Next Action.';
            }
        } else if (t.Subject == TASK_ACK) {
            if (ticket.Status != STATUS_WAITING) {
                return 'A ticket can be closed only from "Waiting for Customer\'s Acknowledgement".';
            }
            if (t.Decision__c == DECISION_DISPUTE) {
                if (String.isBlank(t.Decision_Reason__c)) {
                    return 'Write what the customer says is still wrong, so the team knows what to fix.';
                }
            } else if (t.Decision__c == DECISION_CLOSE) {
                if (String.isBlank(ticket.DLP_Closure_Method__c)) {
                    return 'Record how the customer confirmed the fix. Use Next Action.';
                }
                if (ticket.DLP_Closure_Method__c != CLOSE_APP
                        && (String.isBlank(ticket.DLP_Confirmation_Reference__c) || ticket.DLP_Confirmation_Date__c == null)) {
                    return 'The confirmation reference (the email reference or a note of the call) and its date '
                        + 'are required to close the ticket.';
                }
            } else {
                return 'Use Next Action: close the ticket on the customer\'s confirmation, or return it to '
                    + 'In-Progress if they say it is not fixed.';
            }
        }
        return null;
    }

    private static Boolean isStep(String subject) {
        return subject == TASK_TRIAGE || subject == TASK_RESOLUTION || subject == TASK_ACK;
    }

    // ====================================================================================
    // 4. AFTER A TASK CLOSES - THE NEXT STEP
    // ====================================================================================
    public static void handleTaskCompletion(List<Task> records, Map<Id, Task> oldMap) {
        Map<Id, Task> doneByCase = new Map<Id, Task>();
        List<Task> salesDeeds = new List<Task>();
        for (Task t : records) {
            Task before = oldMap == null ? null : oldMap.get(t.Id);
            Boolean closedNow = isClosed(t) && (before == null || !isClosed(before));
            if (!closedNow || t.WhatId == null) {
                continue;
            }
            if (t.Subject == SALES_DEED_TASK && t.WhatId.getSObjectType() == Opportunity.SObjectType) {
                salesDeeds.add(t);
            } else if (isStep(t.Subject) && t.WhatId.getSObjectType() == Case.SObjectType && before != null) {
                doneByCase.put(t.WhatId, t);
            }
        }
        if (!salesDeeds.isEmpty()) {
            activateOnHandover(salesDeeds);
        }
        if (doneByCase.isEmpty()) {
            return;
        }
        Map<Id, Case> tickets = ticketsById(doneByCase.keySet());
        List<Case> changes = new List<Case>();
        List<Task> toRaise = new List<Task>();
        Set<Id> bookingIds = new Set<Id>();
        List<Case> triaged = new List<Case>();
        List<Case> resolved = new List<Case>();
        Map<Id, String> disputed = new Map<Id, String>();
        Datetime now = System.now();

        for (Id caseId : doneByCase.keySet()) {
            Case ticket = tickets.get(caseId);
            Task done = doneByCase.get(caseId);
            if (ticket == null || !isDLP(ticket)) {
                continue;
            }
            Case change = new Case(Id = ticket.Id);
            if (done.Subject == TASK_TRIAGE && ticket.Status == STATUS_NEW) {
                // QC 15.3 / QC 16.1 / QC 17.1
                startClock(change, ticket.DLP_Severity__c, now);
                change.DLP_Escalation_Count__c = 0;
                change.Status = STATUS_IN_PROGRESS;
                toRaise.add(resolutionTask(ticket, done.OwnerId, null));
                triaged.add(ticket);
            } else if (done.Subject == TASK_RESOLUTION && ticket.Status == STATUS_IN_PROGRESS) {
                // QC 17.4 / 17.5, D-10
                change.Status = STATUS_WAITING;
                change.DLP_SLA_Stopped_On__c = now;
                change.DLP_SLA_Outcome__c = ticket.DLP_Target_By__c == null || now <= ticket.DLP_Target_By__c
                    ? 'Met' : 'Missed';
                toRaise.add(newTask(ticket.Id, done.OwnerId, TASK_ACK, 'Normal',
                    'The customer has been told the defect is fixed (Customer App and email) and asked to '
                    + 'confirm.\n\nIf they press Resolved on the Customer App, this task completes and the ticket '
                    + 'closes by itself. If they confirm by email or on a call, use Next Action to close it with '
                    + 'the confirmation reference. If they say it is not fixed, use Next Action to return it to '
                    + 'In-Progress.'));
                resolved.add(ticket);
            } else if (done.Subject == TASK_ACK && ticket.Status == STATUS_WAITING) {
                if (done.Decision__c == DECISION_DISPUTE) {
                    // QC 18.7 (OP-4): back to In-Progress, the clock resumes where it stopped
                    change.Status = STATUS_IN_PROGRESS;
                    resumeClock(change, ticket, now);
                    change.DLP_SLA_Outcome__c = null;
                    change.DLP_Resolution_Details__c = null;
                    change.DLP_Resolved_By__c = null;
                    change.DLP_Resolved_On__c = null;
                    toRaise.add(resolutionTask(ticket, done.OwnerId, done.Decision_Reason__c));
                    disputed.put(ticket.Id, done.Decision_Reason__c);
                } else {
                    // QC 18.1 - 18.3
                    change.Status = STATUS_CLOSED;
                    if (ticket.DLP_Closed_By__c == null) {
                        change.DLP_Closed_By__c = UserInfo.getUserId();
                    }
                    if (ticket.Opportunity__c != null) {
                        bookingIds.add(ticket.Opportunity__c);
                    }
                }
            } else {
                continue;
            }
            changes.add(change);
        }
        saveTickets(changes);
        if (!toRaise.isEmpty()) {
            Database.insert(toRaise, AccessLevel.SYSTEM_MODE);
            for (Task raised : toRaise) {
                DlpNotices.taskBell(raised);
            }
        }
        syncStages(bookingIds);
        if (!triaged.isEmpty()) {
            DlpNotices.teamAssigned(new Map<Id, Case>(triaged).keySet(), false);
        }
        if (!resolved.isEmpty()) {
            DlpNotices.issueResolved(new Map<Id, Case>(resolved).keySet());
        }
        if (!disputed.isEmpty()) {
            DlpNotices.disputed(disputed);
        }
    }

    private static Task resolutionTask(Case ticket, Id ownerId, String disputeReason) {
        String body = disputeReason == null
            ? 'Follow the fix up with the concerned team (the ticket shows the current one - it can be re-assigned).\n\n'
              + 'Record each follow-up as a dated note, and re-grade or re-assign if needed - all from Next Action. '
              + 'When the fix is done, record what was done, by whom and when, and send it to the customer for '
              + 'acknowledgement. That stops the SLA clock.'
            : 'The customer says the defect is NOT fixed:\n' + disputeReason + '\n\n'
              + 'The ticket is back In-Progress and the SLA clock has resumed. Follow the fix up with the team, '
              + 'then record the new resolution and send it to the customer again.';
        return newTask(ticket.Id, ownerId, TASK_RESOLUTION, 'High', body);
    }

    /** QC 16.1: the clock, the target and the first escalation point of a severity, from a moment. */
    public static void startClock(Case change, String severity, Datetime fromMoment) {
        Integer hours = TARGET_HOURS.get(severity);
        change.DLP_SLA_Start__c = fromMoment;
        change.DLP_Target_By__c = hours == null ? null : fromMoment.addHours(hours);
        change.DLP_Next_Escalation__c = change.DLP_Target_By__c;
        change.DLP_SLA_Stopped_On__c = null;
    }

    /** D-10: the time spent waiting on the customer does not count, so every deadline moves on by it. */
    private static void resumeClock(Case change, Case ticket, Datetime now) {
        change.DLP_SLA_Stopped_On__c = null;
        if (ticket.DLP_SLA_Stopped_On__c == null) {
            return;
        }
        Long paused = Math.max(0L, now.getTime() - ticket.DLP_SLA_Stopped_On__c.getTime());
        if (ticket.DLP_Target_By__c != null) {
            change.DLP_Target_By__c = Datetime.newInstance(ticket.DLP_Target_By__c.getTime() + paused);
        }
        if (ticket.DLP_Next_Escalation__c != null) {
            change.DLP_Next_Escalation__c = Datetime.newInstance(ticket.DLP_Next_Escalation__c.getTime() + paused);
        }
    }

    // ====================================================================================
    // 5. PATH A - THE CUSTOMER PRESSES RESOLVED (QC 18.1)
    // ====================================================================================
    /**
     * Closes the customer's own ticket on their Resolved click - from the portal or the app API. The
     * open acknowledgement task completes as the system (Automation Stamp), and the ticket closes
     * through the same step as path B. Returns the problem, or null when it closed.
     */
    public static String resolveByCustomer(Id caseId, Id customerUserId) {
        List<User> people = [
            SELECT Id, ContactId, Contact.AccountId FROM User WHERE Id = :customerUserId WITH SYSTEM_MODE LIMIT 1
        ];
        Id accountId = people.isEmpty() || people[0].Contact == null ? null : people[0].Contact.AccountId;
        if (accountId == null) {
            return 'Only the customer can confirm the fix here.';
        }
        Map<Id, Case> found = ticketsById(new Set<Id>{ caseId });
        Case ticket = found.get(caseId);
        if (ticket == null || ticket.AccountId != accountId) {
            return 'That ticket could not be found.';
        }
        if (!isDLP(ticket)) {
            return 'Only a DLP ticket is confirmed this way.';
        }
        if (ticket.Status == STATUS_CLOSED) {
            return 'This ticket is already closed.';
        }
        if (ticket.Status != STATUS_WAITING) {
            return 'This ticket is still being worked on. You can confirm the fix once we have told you it is done.';
        }
        List<Task> open = [
            SELECT Id, Status FROM Task
            WHERE WhatId = :caseId AND Subject = :TASK_ACK AND Status != 'Completed' AND Status != 'Closed'
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 1
        ];
        saveTickets(new List<Case>{ new Case(
            Id = caseId,
            DLP_Closure_Method__c = CLOSE_APP,
            DLP_Confirmation_Reference__c = 'Resolved pressed by the customer on the Customer App',
            DLP_Confirmation_Date__c = Date.today(),
            DLP_Closed_By__c = customerUserId
        ) });
        if (open.isEmpty()) {
            // No task to complete (raised before this lane existed): close the ticket directly
            saveTickets(new List<Case>{ new Case(Id = caseId, Status = STATUS_CLOSED) });
            syncStages(new Set<Id>{ ticket.Opportunity__c });
            return null;
        }
        Task ack = open[0];
        ack.Status = 'Completed';
        ack.Decision__c = DECISION_CLOSE;
        ack.Decision_Reason__c = 'The customer pressed Resolved on the Customer App.';
        // The task belongs to the DLP Manager; the stamp is what lets the system complete it for the customer
        ack.Automation_Stamp__c = System.now();
        Database.update(ack, AccessLevel.SYSTEM_MODE);
        return null;
    }

    /** Whether the customer can press Resolved on this ticket now. */
    public static Boolean canCustomerResolve(Case ticket) {
        return ticket != null && isDLP(ticket) && ticket.Status == STATUS_WAITING;
    }

    // ====================================================================================
    // 6. THE BOOKING'S STAGE (QC 14.3, QC 18.4)
    // ====================================================================================
    /** DLP-In-Progress while any DLP ticket on the booking is open, DLP-Active when none is. */
    public static void syncStages(Set<Id> bookingIds) {
        bookingIds.remove(null);
        if (bookingIds.isEmpty()) {
            return;
        }
        Set<Id> withOpenTickets = new Set<Id>();
        for (Case open : [
            SELECT Opportunity__c FROM Case
            WHERE Opportunity__c IN :bookingIds AND Type = :CASE_TYPE AND IsClosed = false
            WITH SYSTEM_MODE
        ]) {
            withOpenTickets.add(open.Opportunity__c);
        }
        List<Opportunity> moves = new List<Opportunity>();
        for (Opportunity booking : [
            SELECT Id, StageName FROM Opportunity WHERE Id IN :bookingIds WITH SYSTEM_MODE
        ]) {
            if (withOpenTickets.contains(booking.Id) && booking.StageName == STAGE_ACTIVE) {
                moves.add(new Opportunity(Id = booking.Id, StageName = STAGE_IN_PROGRESS));
            } else if (!withOpenTickets.contains(booking.Id) && booking.StageName == STAGE_IN_PROGRESS) {
                moves.add(new Opportunity(Id = booking.Id, StageName = STAGE_ACTIVE));
            }
        }
        if (!moves.isEmpty()) {
            Database.update(moves, AccessLevel.SYSTEM_MODE);
        }
    }

    // ====================================================================================
    // 7. ACTIVATION AT HANDOVER (QC 13)
    // ====================================================================================
    /** The handover's "Sales Deed & Registration" task closed on these bookings. */
    public static void activateOnHandover(List<Task> salesDeeds) {
        Set<Id> bookingIds = new Set<Id>();
        for (Task t : salesDeeds) {
            bookingIds.add(t.WhatId);
        }
        activate(bookingIds, true);
    }

    /**
     * QC 13.3: a unit that reached handover without DLP dates starts its DLP the moment they are
     * entered. Called from UnitTrigger after update.
     */
    public static void afterUnitUpdate(List<Unit__c> units, Map<Id, Unit__c> oldMap) {
        Set<Id> nowDated = new Set<Id>();
        for (Unit__c unit : units) {
            Unit__c before = oldMap.get(unit.Id);
            Boolean hadBoth = before.DLP_Start_Date__c != null && before.DLP_End_Date__c != null;
            Boolean hasBoth = unit.DLP_Start_Date__c != null && unit.DLP_End_Date__c != null;
            if (hasBoth && !hadBoth) {
                nowDated.add(unit.Id);
            }
        }
        if (nowDated.isEmpty()) {
            return;
        }
        Set<Id> handedOver = new Set<Id>();
        Set<Id> atHandover = new Set<Id>();
        for (Opportunity booking : [
            SELECT Id FROM Opportunity WHERE Unit__c IN :nowDated AND StageName = :STAGE_HANDOVER WITH SYSTEM_MODE
        ]) {
            atHandover.add(booking.Id);
        }
        if (atHandover.isEmpty()) {
            return;
        }
        for (Task deed : [
            SELECT WhatId FROM Task
            WHERE WhatId IN :atHandover AND Subject = :SALES_DEED_TASK AND Status IN ('Completed', 'Closed')
            WITH SYSTEM_MODE
        ]) {
            handedOver.add(deed.WhatId);
        }
        activate(handedOver, false);
    }

    private static void activate(Set<Id> bookingIds, Boolean atHandoverClose) {
        if (bookingIds.isEmpty()) {
            return;
        }
        List<Opportunity> moves = new List<Opportunity>();
        List<DlpNotices.ActivationNotice> notices = new List<DlpNotices.ActivationNotice>();
        for (Opportunity booking : [
            SELECT Id, Name, StageName, Unit__c, Unit__r.Name, Unit__r.Unit_Name_Code__c,
                   Unit__r.DLP_Start_Date__c, Unit__r.DLP_End_Date__c
            FROM Opportunity WHERE Id IN :bookingIds WITH SYSTEM_MODE
        ]) {
            if (booking.Unit__c == null) {
                continue;
            }
            if (booking.StageName != STAGE_HANDOVER) {
                if (atHandoverClose && booking.StageName != STAGE_ACTIVE && booking.StageName != STAGE_IN_PROGRESS
                        && booking.StageName != STAGE_CANCELLED) {
                    notices.add(new DlpNotices.ActivationNotice(booking, DlpNotices.NOT_AT_HANDOVER));
                }
                continue;
            }
            if (booking.Unit__r.DLP_Start_Date__c == null || booking.Unit__r.DLP_End_Date__c == null) {
                // QC 13.3: blocked, never a default
                notices.add(new DlpNotices.ActivationNotice(booking, DlpNotices.NO_DATES));
                continue;
            }
            moves.add(new Opportunity(Id = booking.Id, StageName = STAGE_ACTIVE));
            if (booking.Unit__r.DLP_Start_Date__c < Date.today()) {
                // QC 13.6: for information - never back-dated or re-based
                notices.add(new DlpNotices.ActivationNotice(booking, DlpNotices.STARTED_EARLIER));
            }
        }
        if (!moves.isEmpty()) {
            Database.update(moves, AccessLevel.SYSTEM_MODE);
        }
        DlpNotices.activation(notices);
    }

    // ====================================================================================
    // 8. SLA ESCALATIONS (QC 16.2 - 16.6) - run by DlpJobs every 15 minutes
    // ====================================================================================
    public static Integer runSlaWatch() {
        Datetime now = System.now();
        List<Case> due = [
            SELECT Id, CaseNumber, Status, DLP_Severity__c, DLP_Team__c, DLP_SLA_Start__c, DLP_Target_By__c,
                   DLP_Next_Escalation__c, DLP_Escalation_Count__c, OwnerId, Unit__r.Unit_Name_Code__c
            FROM Case
            WHERE Type = :CASE_TYPE AND Status = :STATUS_IN_PROGRESS AND DLP_Next_Escalation__c < :now
            WITH SYSTEM_MODE ORDER BY DLP_Next_Escalation__c LIMIT 100
        ];
        if (due.isEmpty()) {
            return 0;
        }
        Id manager = escalationManagerId();
        List<Case> changes = new List<Case>();
        List<Task> log = new List<Task>();
        for (Case ticket : due) {
            Integer escalationNo = (ticket.DLP_Escalation_Count__c == null ? 0 : ticket.DLP_Escalation_Count__c.intValue()) + 1;
            changes.add(new Case(
                Id = ticket.Id,
                DLP_Escalation_Count__c = escalationNo,
                DLP_Last_Escalated_On__c = now,
                DLP_Next_Escalation__c = now.addHours(REPEAT_HOURS)
            ));
            Task entry = newTask(ticket.Id, manager != null ? manager : ticket.OwnerId, LOG_ESCALATION, 'High',
                'Escalation ' + escalationNo + ': ' + ticket.DLP_Severity__c + ' ticket still In-Progress after '
                + elapsed(ticket.DLP_SLA_Start__c, now) + ' (target was ' + fmt(ticket.DLP_Target_By__c) + '). '
                + 'Assigned team: ' + ticket.DLP_Team__c + '.');
            entry.Status = 'Completed';
            log.add(entry);
            ticket.DLP_Escalation_Count__c = escalationNo;
        }
        saveTickets(changes);
        Database.insert(log, AccessLevel.SYSTEM_MODE);
        DlpNotices.escalated(due, manager, now);
        return due.size();
    }

    /** D-11: the DLP Manager's manager - whoever holds the role above the DLP Manager's. */
    public static Id escalationManagerId() {
        List<UserRole> roles = [
            SELECT ParentRoleId FROM UserRole
            WHERE Name = :ROLE_DLP_MANAGER OR DeveloperName = :ROLE_DLP_MANAGER WITH SYSTEM_MODE LIMIT 1
        ];
        if (!roles.isEmpty() && roles[0].ParentRoleId != null) {
            List<User> holders = [
                SELECT Id FROM User WHERE UserRoleId = :roles[0].ParentRoleId AND IsActive = true
                WITH SYSTEM_MODE ORDER BY CreatedDate ASC LIMIT 1
            ];
            if (!holders.isEmpty()) {
                return holders[0].Id;
            }
        }
        return Case_DeedOfAssignment.getUserByRole(ROLE_QC_MANAGER);
    }

    public static Id dlpManagerId() {
        Id manager = Case_DeedOfAssignment.getUserByRole(ROLE_DLP_MANAGER);
        return manager != null ? manager : Case_DeedOfAssignment.getUserByRole(ROLE_QC_MANAGER);
    }

    // ====================================================================================
    // SHARED
    // ====================================================================================
    public static Map<Id, Case> ticketsById(Set<Id> caseIds) {
        return new Map<Id, Case>([
            SELECT Id, CaseNumber, Type, Status, OwnerId, AccountId, ContactId, Opportunity__c, Unit__c,
                   DLP_Severity__c, DLP_Team__c, DLP_SLA_Start__c, DLP_Target_By__c, DLP_Next_Escalation__c,
                   DLP_SLA_Stopped_On__c, DLP_Resolution_Details__c, DLP_Resolved_By__c, DLP_Resolved_On__c,
                   DLP_Closure_Method__c, DLP_Confirmation_Reference__c, DLP_Confirmation_Date__c, DLP_Closed_By__c
            FROM Case WHERE Id IN :caseIds WITH SYSTEM_MODE
        ]);
    }

    /** Saves the lane's own changes to tickets: the only way their status and SLA fields move. */
    public static void saveTickets(List<Case> changes) {
        if (changes.isEmpty()) {
            return;
        }
        Boolean was = systemIsSaving;
        systemIsSaving = true;
        try {
            Database.update(changes, AccessLevel.SYSTEM_MODE);
        } finally {
            systemIsSaving = was;
        }
    }

    public static Task newTask(Id caseId, Id ownerId, String subject, String priority, String description) {
        return new Task(
            WhatId = caseId,
            OwnerId = ownerId,
            Subject = subject,
            Status = TASK_OPEN,
            Priority = priority,
            ActivityDate = Date.today(),
            Description = description
        );
    }

    public static Boolean isCommunityUser() {
        String kind = UserInfo.getUserType();
        return kind != 'Standard' && kind != 'AutomatedProcess' && kind != 'Guest';
    }

    private static Id myAccountId() {
        for (User me : [SELECT Contact.AccountId FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1]) {
            return me.Contact == null ? null : me.Contact.AccountId;
        }
        return null;
    }

    private static Id myContactId() {
        for (User me : [SELECT ContactId FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1]) {
            return me.ContactId;
        }
        return null;
    }

    public static String fmt(Date d) {
        return d == null ? '-' : Datetime.newInstance(d, Time.newInstance(0, 0, 0, 0)).format('dd/MM/yyyy');
    }

    public static String fmt(Datetime moment) {
        return moment == null ? '-' : moment.format('dd/MM/yyyy HH:mm', timeZone());
    }

    private static String zone;

    /** The org's time zone, so a scheduled job and a person read the same clock. */
    public static String timeZone() {
        if (zone == null) {
            zone = [SELECT TimeZoneSidKey FROM Organization WITH SYSTEM_MODE LIMIT 1].TimeZoneSidKey;
        }
        return zone;
    }

    /** "2 days 5 hours", "3 hours 10 minutes". */
    public static String elapsed(Datetime fromMoment, Datetime toMoment) {
        if (fromMoment == null || toMoment == null) {
            return '-';
        }
        Long minutes = Math.max(0L, (toMoment.getTime() - fromMoment.getTime()) / 60000L);
        Long days = minutes / 1440L;
        Long hours = Math.mod(minutes, 1440L) / 60L;
        Long mins = Math.mod(minutes, 60L);
        if (days > 0) {
            return days + (days == 1 ? ' day ' : ' days ') + hours + (hours == 1 ? ' hour' : ' hours');
        }
        return hours + (hours == 1 ? ' hour ' : ' hours ') + mins + (mins == 1 ? ' minute' : ' minutes');
    }
}