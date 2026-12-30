/**
 * The Deed of Transfer lane (BRD QC 21 - QC 24): an INDEPENDENT process on a unit. It never moves
 * the booking's stage and never holds up QC, Handover or DLP (QC 21.10).
 *
 * A customer or their lawyer asks for the deed OFFLINE - by letter, email or in person - and
 * Customer Service raises the ticket against the unit. From there everything is a task, and each
 * task closing is what starts the next one:
 *
 *   1. DOT Document Confirmation          (CS)       the request and the DOT draft, both on file
 *   2. Confirm / amend DOT                 (Legal)    Approved = "Closed & send"; Rejected = amend,
 *        2a. Revise DOT Draft              (CS)       with a comment, back to CS, who uploads a new
 *                                                      draft - and a FRESH Legal task follows. No limit.
 *   3. DOT Outstanding Payment Confirmation (Finance)  raised in the same breath as the deed is emailed
 *   4. DOT Signing                         (CS)       the executed deed on file; closing it closes the ticket
 *
 * The status follows the tasks and is never typed: Open, Legal Review, Payment Check, Signing,
 * Closed. A closed ticket is read-only, and a new request on the same unit is a new ticket.
 *
 * Why the subjects carry "DOT": a task's Next Action screen is found by matching Task Master on the
 * SUBJECT ALONE, and "Signing" already opens the Deed of Assignment's screen. Every subject here is
 * unique to this lane, so each opens deedOfTransferNextAction and nothing else.
 *
 * Legal's two routes use the task's own Decision / Decision Reason fields - the same pair the sales
 * flow uses for a review task - so the outcome and the comment of every round stay on that round's
 * task, read-only once it is closed (QC 22.7).
 */
public without sharing class Case_DeedOfTransfer {

    public static final String CASE_TYPE = 'Deed of Transfer';

    public static final String TASK_DOCUMENTS = 'DOT Document Confirmation';
    public static final String TASK_LEGAL     = 'Confirm / amend DOT';
    public static final String TASK_REVISE    = 'Revise DOT Draft';
    public static final String TASK_PAYMENT   = 'DOT Outstanding Payment Confirmation';
    public static final String TASK_SIGNING   = 'DOT Signing';
    public static final Set<String> ALL_TASKS = new Set<String>{
        TASK_DOCUMENTS, TASK_LEGAL, TASK_REVISE, TASK_PAYMENT, TASK_SIGNING
    };

    // The ticket's SharePoint folders, from the Document Master "Deed of Transfer"
    public static final String DOC_REQUEST  = 'DOT Request';
    public static final String DOC_DRAFT    = 'DOT Draft';
    public static final String DOC_EXECUTED = 'Executed DOT';

    public static final String ST_OPEN    = 'Open';
    public static final String ST_LEGAL   = 'Legal Review';
    public static final String ST_PAYMENT = 'Payment Check';
    public static final String ST_SIGNING = 'Signing';
    public static final String ST_CLOSED  = 'Closed';

    public static final String DECISION_CONFIRM = 'Approved';
    public static final String DECISION_AMEND   = 'Rejected';

    public static final String SEND_SENDING = 'Sending';
    public static final String SEND_SENT    = 'Sent';
    public static final String SEND_FAILED  = 'Failed';

    private static final String ROLE_CS      = 'Executive Customer Service';
    private static final String ROLE_LEGAL   = 'Head - Legal';
    private static final String ROLE_FINANCE = 'Senior_Accountant_Financial_Accounting';

    // D-22: an image or a PDF. CS judges legibility; the system only refuses what is neither.
    private static final Set<String> ACCEPTED_EXTENSIONS = new Set<String>{
        'pdf', 'png', 'jpg', 'jpeg', 'gif', 'bmp', 'tif', 'tiff', 'heic', 'heif', 'webp'
    };

    /**
     * Set while this lane saves a case or a task itself - here and in DeedOfTransferSender - so the
     * rules meant for people let it through. Never set it anywhere else.
     */
    public static Boolean systemIsSaving = false;

    private static Set<Id> startedCaseIds = new Set<Id>();

    // ====================================================================================
    // WHICH CASES THIS LANE OWNS
    // ====================================================================================
    public static Boolean isDOT(String caseType) {
        return String.isNotBlank(caseType) && caseType.trim().equalsIgnoreCase(CASE_TYPE);
    }

    public static Boolean isDOT(Case record) {
        return record != null && isDOT(record.Type);
    }

    // ====================================================================================
    // 1. BEFORE SAVE - THE TICKET'S OWN RULES
    // ====================================================================================
    /**
     * Runs after the case has been tagged with its customer and booking (CaseTrigger), so the unit
     * can be read off the booking when CS picked the booking rather than the unit.
     *
     *   QC 21.2   raised against the unit; opens as Open
     *   QC 21.11  one open DOT ticket per unit
     *   QC 24.5   the ticket closes only through the Signing task
     *   QC 24.8   a closed ticket is read-only
     *   the status is the system's: each move is made when a task closes
     */
    public static void beforeSave(List<Case> newCases, Map<Id, Case> oldMap) {
        List<Case> mine = new List<Case>();
        for (Case record : newCases) {
            Case before = oldMap == null ? null : oldMap.get(record.Id);
            if (isDOT(record) || (before != null && isDOT(before))) {
                mine.add(record);
            }
        }
        if (mine.isEmpty()) {
            return;
        }
        fillTheUnit(mine, oldMap);

        List<Case> arriving = new List<Case>();
        for (Case record : mine) {
            Case before = oldMap == null ? null : oldMap.get(record.Id);
            Boolean becomingDot = isDOT(record) && (before == null || !isDOT(before));

            if (becomingDot) {
                if (record.Unit__c == null) {
                    record.addError('A Deed of Transfer ticket is raised against a unit. Choose the '
                        + 'Unit (or the booking it belongs to) before saving.');
                    continue;
                }
                // Whatever was picked on the form, a new ticket starts at the beginning.
                record.Status = ST_OPEN;
                arriving.add(record);
                continue;
            }
            if (before == null || systemIsSaving || isBackgroundJob()) {
                continue;
            }
            if (before.Status == ST_CLOSED) {
                List<String> changed = changedFields(record, before);
                if (!changed.isEmpty()) {
                    record.addError('This Deed of Transfer ticket is closed and can no longer be '
                        + 'changed. A new transfer request on this unit needs a new ticket.');
                }
                continue;
            }
            if (isDOT(before) && !isDOT(record)) {
                record.addError('A Deed of Transfer ticket cannot be turned into another type of '
                    + 'ticket once it is raised. Raise a new ticket of the type you need.');
                continue;
            }
            if (record.Status != before.Status) {
                record.addError(record.Status == ST_CLOSED
                    ? 'A Deed of Transfer ticket closes by itself when Customer Service completes '
                        + 'the DOT Signing task. It cannot be closed by hand.'
                    : 'The status of a Deed of Transfer ticket moves by itself as each task is '
                        + 'completed. Use Next Action on the open task instead.');
            }
        }
        refuseASecondOpenTicket(arriving);
    }

    /** The unit and project, read off the booking when only the booking was chosen. */
    private static void fillTheUnit(List<Case> cases, Map<Id, Case> oldMap) {
        Set<Id> bookingIds = new Set<Id>();
        for (Case record : cases) {
            if (isDOT(record) && record.Opportunity__c != null
                    && (record.Unit__c == null || record.Project__c == null)) {
                bookingIds.add(record.Opportunity__c);
            }
        }
        if (!bookingIds.isEmpty()) {
            Map<Id, Opportunity> bookings = new Map<Id, Opportunity>([
                SELECT Id, Unit__c, Project__c FROM Opportunity WHERE Id IN :bookingIds WITH SYSTEM_MODE
            ]);
            for (Case record : cases) {
                Opportunity booking = record.Opportunity__c == null ? null : bookings.get(record.Opportunity__c);
                if (booking == null) {
                    continue;
                }
                if (record.Unit__c == null) {
                    record.Unit__c = booking.Unit__c;
                }
                if (record.Project__c == null) {
                    record.Project__c = booking.Project__c;
                }
            }
        }
        // A ticket raised on the unit alone (no booking picked) still belongs to the unit's project
        Set<Id> unitIds = new Set<Id>();
        for (Case record : cases) {
            if (isDOT(record) && record.Unit__c != null && record.Project__c == null) {
                unitIds.add(record.Unit__c);
            }
        }
        if (unitIds.isEmpty()) {
            return;
        }
        Map<Id, Unit__c> units = new Map<Id, Unit__c>([
            SELECT Id, Floor__r.Project__c FROM Unit__c WHERE Id IN :unitIds WITH SYSTEM_MODE
        ]);
        for (Case record : cases) {
            Unit__c home = record.Unit__c == null ? null : units.get(record.Unit__c);
            if (home != null && record.Project__c == null && home.Floor__r != null) {
                record.Project__c = home.Floor__r.Project__c;
            }
        }
    }

    /** QC 21.11: a further request while one is open belongs on the open ticket. */
    private static void refuseASecondOpenTicket(List<Case> arriving) {
        if (arriving.isEmpty()) {
            return;
        }
        Set<Id> unitIds = new Set<Id>();
        Set<Id> selfIds = new Set<Id>();
        for (Case record : arriving) {
            unitIds.add(record.Unit__c);
            if (record.Id != null) {
                selfIds.add(record.Id);
            }
        }
        Map<Id, Case> openByUnit = new Map<Id, Case>();
        for (Case open : [
            SELECT Id, CaseNumber, Unit__c, Unit__r.Unit_Name_Code__c FROM Case
            WHERE Type = :CASE_TYPE AND Unit__c IN :unitIds AND Status != :ST_CLOSED
              AND Id NOT IN :selfIds
            WITH SYSTEM_MODE
        ]) {
            openByUnit.put(open.Unit__c, open);
        }
        Set<Id> seenInThisSave = new Set<Id>();
        for (Case record : arriving) {
            Case open = openByUnit.get(record.Unit__c);
            if (open != null) {
                String unitName = open.Unit__r == null ? 'This unit' : 'Unit ' + open.Unit__r.Unit_Name_Code__c;
                record.addError(unitName + ' already has an open Deed of Transfer ticket ('
                    + open.CaseNumber + '). Add this request to that ticket instead of raising a '
                    + 'second one.');
            } else if (!seenInThisSave.add(record.Unit__c)) {
                record.addError('Only one Deed of Transfer ticket can be open for a unit at a time.');
            }
        }
    }

    // ====================================================================================
    // 2. AFTER SAVE - THE FIRST TASK AND THE FOLDERS (QC 21.3)
    // ====================================================================================
    public static void handleCaseTyped(List<Case> newCases, Map<Id, Case> oldMap) {
        List<Case> starting = new List<Case>();
        for (Case record : newCases) {
            if (!isDOT(record) || record.Id == null || startedCaseIds.contains(record.Id)) {
                continue;
            }
            Case before = oldMap == null ? null : oldMap.get(record.Id);
            if (before == null || !isDOT(before)) {
                starting.add(record);
            }
        }
        if (starting.isEmpty()) {
            return;
        }
        Set<Id> caseIds = new Map<Id, Case>(starting).keySet();
        Set<Id> alreadyStarted = new Set<Id>();
        for (Task existing : [
            SELECT WhatId FROM Task WHERE WhatId IN :caseIds AND Subject = :TASK_DOCUMENTS
            WITH SYSTEM_MODE
        ]) {
            alreadyStarted.add(existing.WhatId);
        }

        Map<Id, Opportunity> bookings = bookingsOf(starting);
        Id fallbackCs = Case_DeedOfAssignment.getUserByRole(ROLE_CS);
        Set<Id> csOwners = csUsersAmong(starting);
        List<Task> toRaise = new List<Task>();
        List<Id> folders = new List<Id>();
        for (Case record : starting) {
            startedCaseIds.add(record.Id);
            if (alreadyStarted.contains(record.Id)) {
                continue;
            }
            toRaise.add(new Task(
                Subject      = TASK_DOCUMENTS,
                Status       = 'Not Started',
                Priority     = 'Medium',
                ActivityDate = Date.today().addDays(3),
                WhatId       = record.Id,
                OwnerId      = csOfficerFor(record, bookings, csOwners, fallbackCs),
                Description  = 'Upload clear scanned copies of:\n'
                    + '(a) the request received from the Customer (or their Lawyer) - into the '
                    + DOC_REQUEST + ' folder\n'
                    + '(b) the DOT draft - into the ' + DOC_DRAFT + ' folder\n\n'
                    + 'An image or a PDF. Judge the legibility yourself: if a scan is not clear '
                    + 'enough, ask the customer or their lawyer for a fresh copy and keep this task '
                    + 'open until you have it. Both documents are needed before this task can be '
                    + 'closed. Use Next Action on this task.'
            ));
            if (String.isBlank(record.Document_Id__c)) {
                folders.add(record.Id);
            }
        }
        if (!toRaise.isEmpty()) {
            Database.insert(toRaise, AccessLevel.SYSTEM_MODE);
            for (Task raised : toRaise) {
                Case_DeedOfAssignment.sendBellNotification('New Task Assigned',
                    'You have been assigned: ' + raised.Subject, raised.WhatId, raised.OwnerId);
            }
        }
        createDocumentFolders(folders);
    }

    /** The ticket's SharePoint folder, with one folder in it per Document Master category. */
    private static void createDocumentFolders(List<Id> caseIds) {
        if (caseIds.isEmpty() || Test.isRunningTest()) {
            return;
        }
        try {
            System.enqueueJob(new CreateSharePointFoldersQueueable(caseIds));
        } catch (Exception couldNotQueue) {
            // The ticket and its task still stand; the folders are made again by re-saving it.
            System.debug(LoggingLevel.ERROR,
                'Deed of Transfer folders were not queued: ' + couldNotQueue.getMessage());
        }
    }

    // ====================================================================================
    // 3. BEFORE A TASK CLOSES - WHAT EACH STEP NEEDS
    // ====================================================================================
    /**
     * Closing a task from the Status picklist goes around every screen, so each rule is enforced
     * on the save itself - Next Action and the picklist are held to exactly the same standard.
     *
     *   QC 21.7   both documents before the Document Confirmation task closes
     *   QC 21.8   an image or a PDF
     *   QC 22.5   an amendment needs its comment
     *   QC 22.6   only Legal closes the Legal task
     *   QC 22.7   a closed round is read-only
     *   QC 23.10  only Finance closes the payment task
     *   QC 24.5   no closing the Signing task while another DOT task is open
     *   QC 24.6   only CS closes the Signing task
     *   QC 24.7   the executed deed on file before the Signing task closes (OP-16, built mandatory)
     */
    public static void validateTaskClosure(List<Task> newTasks, Map<Id, Task> oldMap) {
        if (oldMap == null || systemIsSaving) {
            return;
        }
        Map<Id, List<Task>> closingByCase = new Map<Id, List<Task>>();
        List<Task> editsToClosed = new List<Task>();
        Set<Id> caseIds = new Set<Id>();
        for (Task now : newTasks) {
            Task before = oldMap.get(now.Id);
            if (before == null || now.WhatId == null || now.WhatId.getSObjectType() != Case.SObjectType) {
                continue;
            }
            if (!ALL_TASKS.contains(now.Subject) && !ALL_TASKS.contains(before.Subject)) {
                continue;
            }
            if (isClosed(before)) {
                editsToClosed.add(now);
                caseIds.add(now.WhatId);
            } else if (isClosed(now)) {
                if (!closingByCase.containsKey(now.WhatId)) {
                    closingByCase.put(now.WhatId, new List<Task>());
                }
                closingByCase.get(now.WhatId).add(now);
                caseIds.add(now.WhatId);
            }
        }
        if (caseIds.isEmpty()) {
            return;
        }
        Map<Id, Case> cases = new Map<Id, Case>([
            SELECT Id, Type, Status, Signing_Date__c, DOT_Draft_Version__c, DOT_Send_Status__c
            FROM Case WHERE Id IN :caseIds WITH SYSTEM_MODE
        ]);

        // A closed round is history: its outcome, comment and dates stay as they were (QC 22.7).
        for (Task now : editsToClosed) {
            Case parent = cases.get(now.WhatId);
            if (parent == null || !isDOT(parent)) {
                continue;
            }
            Task before = oldMap.get(now.Id);
            if (now.Status != before.Status || now.Subject != before.Subject
                    || now.Description != before.Description || now.Decision__c != before.Decision__c
                    || now.Decision_Reason__c != before.Decision_Reason__c
                    || now.ActivityDate != before.ActivityDate || now.OwnerId != before.OwnerId) {
                now.addError('This Deed of Transfer task is closed and is kept exactly as it was, '
                    + 'as part of the ticket\'s record. It cannot be changed or re-opened.');
            }
        }
        if (closingByCase.isEmpty()) {
            return;
        }

        Map<Id, List<Sub_Document__c>> files = filesOf(closingByCase.keySet());
        Map<Id, List<Task>> openTasks = openTasksOf(closingByCase.keySet());
        Closer me = new Closer();

        for (Id caseId : closingByCase.keySet()) {
            Case parent = cases.get(caseId);
            if (parent == null || !isDOT(parent)) {
                continue;
            }
            List<Sub_Document__c> onFile = files.get(caseId);
            for (Task closing : closingByCase.get(caseId)) {
                List<String> problems = new List<String>();
                String who = null;

                if (closing.Subject == TASK_DOCUMENTS) {
                    problems.addAll(missingOrUnreadable(onFile, DOC_REQUEST,
                        'the request received from the customer'));
                    problems.addAll(missingOrUnreadable(onFile, DOC_DRAFT, 'the DOT draft'));

                } else if (closing.Subject == TASK_LEGAL) {
                    if (!me.isLegal && closing.OwnerId != UserInfo.getUserId()) {
                        who = 'Only Legal can close the "' + TASK_LEGAL + '" task.';
                    } else if (String.isBlank(closing.Decision__c)) {
                        problems.add('choose a Decision: Approved confirms the deed and emails it to '
                            + 'the customer ("Closed & send"); Rejected returns it to Customer Service '
                            + 'for amendment');
                    } else if (closing.Decision__c == DECISION_AMEND
                            && String.isBlank(closing.Decision_Reason__c)) {
                        problems.add('write the amendment comment in Decision Reason - Customer '
                            + 'Service has nothing to act on without one');
                    } else if (closing.Decision__c == DECISION_CONFIRM && parent.DOT_Draft_Version__c == null) {
                        problems.add('the draft under review is no longer on the ticket, so there is '
                            + 'nothing to confirm. Reject it so Customer Service can upload the draft again');
                    }

                } else if (closing.Subject == TASK_REVISE) {
                    Sub_Document__c newest = newestIn(onFile, DOC_DRAFT);
                    if (newest == null || newest.CreatedDate < closing.CreatedDate
                            || newest.Id == parent.DOT_Draft_Version__c) {
                        problems.add('upload the revised draft into the ' + DOC_DRAFT + ' folder. '
                            + 'The draft Legal returned cannot go back to Legal unchanged');
                    } else if (!isImageOrPdf(newest.Name)) {
                        problems.add('the revised draft "' + newest.Name + '" is not an image or a '
                            + 'PDF. Upload it as a PDF or an image');
                    }

                } else if (closing.Subject == TASK_PAYMENT) {
                    if (!me.isFinance && closing.OwnerId != UserInfo.getUserId()) {
                        who = 'Only Finance can close the "' + TASK_PAYMENT + '" task. Where a '
                            + 'balance is outstanding the task stays open until it is cleared.';
                    }

                } else if (closing.Subject == TASK_SIGNING) {
                    if (!me.isCs && closing.OwnerId != UserInfo.getUserId()) {
                        who = 'Only Customer Service can close the "' + TASK_SIGNING + '" task. If '
                            + 'you are standing in for CS, have the task reassigned to you first.';
                    } else {
                        for (Task other : orEmpty(openTasks.get(caseId))) {
                            if (other.Id != closing.Id) {
                                problems.add('close the open "' + other.Subject + '" task first - the '
                                    + 'ticket cannot close while any of its tasks is open');
                            }
                        }
                        if (parent.DOT_Send_Status__c != SEND_SENT) {
                            problems.add('the confirmed deed has not reached the customer yet (send '
                                + 'status: ' + (parent.DOT_Send_Status__c == null ? 'not sent'
                                    : parent.DOT_Send_Status__c) + '). Retry the send from the '
                                + 'Despatch panel on the ticket');
                        }
                        problems.addAll(missingOrUnreadable(onFile, DOC_EXECUTED, 'the executed deed'));
                        if (parent.Signing_Date__c == null) {
                            problems.add('set the Signing Date');
                        } else if (parent.Signing_Date__c > Date.today()) {
                            problems.add('the Signing Date cannot be in the future');
                        }
                    }
                }

                if (who != null) {
                    closing.addError(who);
                } else if (!problems.isEmpty()) {
                    closing.addError('Before closing this task, ' + String.join(problems, '; ') + '.');
                }
            }
        }
    }

    // ====================================================================================
    // 4. AFTER A TASK CLOSES - THE NEXT STEP
    // ====================================================================================
    public static void handleTaskCompletion(List<Task> updatedTasks, Map<Id, Task> oldMap) {
        if (oldMap == null) {
            return;
        }
        List<Task> closedNow = new List<Task>();
        Set<Id> caseIds = new Set<Id>();
        for (Task now : updatedTasks) {
            Task before = oldMap.get(now.Id);
            if (before != null && !isClosed(before) && isClosed(now) && ALL_TASKS.contains(now.Subject)
                    && now.WhatId != null && now.WhatId.getSObjectType() == Case.SObjectType) {
                closedNow.add(now);
                caseIds.add(now.WhatId);
            }
        }
        if (closedNow.isEmpty()) {
            return;
        }
        Map<Id, Case> cases = new Map<Id, Case>([
            SELECT Id, CaseNumber, Type, Status, OwnerId, Opportunity__c, Opportunity__r.CS_Member__c,
                   Unit__c, Unit__r.Unit_Name_Code__c, Signing_Date__c, DOT_Draft_Version__c
            FROM Case WHERE Id IN :caseIds WITH SYSTEM_MODE
        ]);
        Map<Id, List<Sub_Document__c>> files = filesOf(caseIds);
        Map<Id, Integer> legalRounds = new Map<Id, Integer>();
        for (AggregateResult row : [
            SELECT WhatId caseId, COUNT(Id) howMany FROM Task
            WHERE WhatId IN :caseIds AND Subject = :TASK_LEGAL WITH SYSTEM_MODE GROUP BY WhatId
        ]) {
            legalRounds.put((Id) row.get('caseId'), (Integer) row.get('howMany'));
        }

        Id fallbackCs = Case_DeedOfAssignment.getUserByRole(ROLE_CS);
        Set<Id> csOwners = csUsersAmong(cases.values());
        Id legalUser = null;
        Id financeUser = null;
        Boolean rolesResolved = false;

        List<Task> nextTasks = new List<Task>();
        Map<Id, Case> caseChanges = new Map<Id, Case>();
        Map<Id, Unit__c> unitChanges = new Map<Id, Unit__c>();
        List<Id> toSend = new List<Id>();

        for (Task done : closedNow) {
            Case parent = cases.get(done.WhatId);
            if (parent == null || !isDOT(parent)) {
                continue;
            }
            if (!rolesResolved) {
                legalUser = Case_DeedOfAssignment.getUserByRole(ROLE_LEGAL);
                financeUser = Case_DeedOfAssignment.getUserByRole(ROLE_FINANCE);
                rolesResolved = true;
            }
            Id csOfficer = pickCs(parent.Opportunity__r == null ? null : parent.Opportunity__r.CS_Member__c,
                parent.OwnerId, csOwners, fallbackCs);
            String unitName = unitLabel(parent);

            // ------------------------------------------------ QC 21.6 / QC 22.4 -> to Legal
            if (done.Subject == TASK_DOCUMENTS || done.Subject == TASK_REVISE) {
                Sub_Document__c draft = newestIn(files.get(parent.Id), DOC_DRAFT);
                Integer round = (legalRounds.containsKey(parent.Id) ? legalRounds.get(parent.Id) : 0) + 1;
                legalRounds.put(parent.Id, round);
                caseFor(caseChanges, parent.Id).DOT_Draft_Version__c = draft == null ? null : draft.Id;
                caseFor(caseChanges, parent.Id).Status = ST_LEGAL;
                nextTasks.add(new Task(
                    Subject      = TASK_LEGAL,
                    Status       = 'Not Started',
                    Priority     = 'High',
                    WhatId       = parent.Id,
                    OwnerId      = legalUser != null ? legalUser : ownerOrMe(parent.OwnerId),
                    // QC 22.9: no SLA and no escalation, so no due date - the task's age shows instead.
                    Description  = 'Review round ' + round + ' of the Deed of Transfer for ' + unitName
                        + '.\n\nDraft under review: ' + describe(draft) + '\n\n'
                        + 'Use Next Action on this task and take one of the two routes:\n'
                        + '• CONFIRM ("Closed & send") - the system emails THIS draft to the customer '
                        + 'and asks Finance to confirm the outstanding payment position.\n'
                        + '• AMEND - write what has to change; the draft goes back to Customer Service, '
                        + 'who revise it and send it back to you.'
                ));
            }
            // ------------------------------------------------ QC 22.3 + QC 23 : confirmed
            else if (done.Subject == TASK_LEGAL && done.Decision__c == DECISION_CONFIRM) {
                Case change = caseFor(caseChanges, parent.Id);
                change.DOT_Confirmed_On__c = System.now();
                change.DOT_Send_Status__c = SEND_SENDING;
                change.DOT_Send_Problem__c = null;
                change.Status = ST_PAYMENT;
                toSend.add(parent.Id);
                // QC 23.3: in the same transaction as the send
                nextTasks.add(new Task(
                    Subject      = TASK_PAYMENT,
                    Status       = 'Not Started',
                    Priority     = 'High',
                    ActivityDate = Date.today().addDays(2),
                    WhatId       = parent.Id,
                    OwnerId      = financeUser != null ? financeUser : ownerOrMe(parent.OwnerId),
                    Description  = 'Legal has confirmed the Deed of Transfer for ' + unitName + ' and it '
                        + 'is being emailed to the customer.\n\n'
                        + 'Check the outstanding balance on the unit.\n'
                        + '• Nothing outstanding: close this task (Next Action). Customer Service then '
                        + 'arranges the signing.\n'
                        + '• A balance outstanding: tell Customer Service and LEAVE THIS TASK OPEN. The '
                        + 'transfer stops here until it is cleared - there is no override.'
                ));
            }
            // ------------------------------------------------ QC 22.4 : amend
            else if (done.Subject == TASK_LEGAL && done.Decision__c == DECISION_AMEND) {
                caseFor(caseChanges, parent.Id).Status = ST_LEGAL;
                nextTasks.add(new Task(
                    Subject      = TASK_REVISE,
                    Status       = 'Not Started',
                    Priority     = 'High',
                    ActivityDate = Date.today().addDays(3),
                    WhatId       = parent.Id,
                    OwnerId      = csOfficer,
                    Description  = 'Legal returned the Deed of Transfer for ' + unitName + ' on '
                        + System.now().format('dd/MM/yyyy HH:mm') + ' with this comment:\n\n'
                        + done.Decision_Reason__c.trim() + '\n\n'
                        + 'Revise the draft, upload the new version into the ' + DOC_DRAFT
                        + ' folder and complete this task (Next Action). A fresh review task goes to '
                        + 'Legal. The returned draft stays on file.'
                ));
                Case_DeedOfAssignment.sendBellNotification('Deed of Transfer returned by Legal',
                    'Case ' + parent.CaseNumber + ' (' + unitName + '): ' + done.Decision_Reason__c.trim(),
                    parent.Id, csOfficer);
            }
            // ------------------------------------------------ QC 23.6 -> signing
            else if (done.Subject == TASK_PAYMENT) {
                caseFor(caseChanges, parent.Id).Status = ST_SIGNING;
                nextTasks.add(new Task(
                    Subject      = TASK_SIGNING,
                    Status       = 'Not Started',
                    Priority     = 'Medium',
                    ActivityDate = Date.today().addDays(7),
                    WhatId       = parent.Id,
                    OwnerId      = csOfficer,
                    Description  = 'Finance has confirmed nothing is outstanding on ' + unitName + '.\n\n'
                        + 'Arrange and complete the signing with the customer. Then, in Next Action, '
                        + 'set the Signing Date and upload the executed deed into the ' + DOC_EXECUTED
                        + ' folder. Completing this task closes the ticket.'
                ));
            }
            // ------------------------------------------------ QC 24.4 : the ticket closes
            else if (done.Subject == TASK_SIGNING) {
                caseFor(caseChanges, parent.Id).Status = ST_CLOSED;
                if (parent.Unit__c != null && parent.Signing_Date__c != null) {
                    unitChanges.put(parent.Unit__c, new Unit__c(
                        Id = parent.Unit__c, Deed_Of_Transfer_Date__c = parent.Signing_Date__c));
                }
            }
        }

        Boolean wasSaving = systemIsSaving;
        systemIsSaving = true;
        try {
            if (!nextTasks.isEmpty()) {
                Database.insert(nextTasks, AccessLevel.SYSTEM_MODE);
            }
            if (!caseChanges.isEmpty()) {
                Database.update(caseChanges.values(), AccessLevel.SYSTEM_MODE);
            }
            if (!unitChanges.isEmpty()) {
                Database.update(unitChanges.values(), false, AccessLevel.SYSTEM_MODE);
            }
        } finally {
            systemIsSaving = wasSaving;
        }
        for (Task raised : nextTasks) {
            Case_DeedOfAssignment.sendBellNotification('New Task Assigned',
                'You have been assigned: ' + raised.Subject, raised.WhatId, raised.OwnerId);
        }
        if (!toSend.isEmpty()) {
            DeedOfTransferSender.queue(toSend);
        }
    }

    // ====================================================================================
    // WHO IS CLOSING
    // ====================================================================================
    /** The running user's team, read once. An administrator counts as every team. */
    public class Closer {
        public Boolean isCs = false;
        public Boolean isLegal = false;
        public Boolean isFinance = false;

        public Closer() {
            if (teamOverrideForTest != null) {
                isCs = teamOverrideForTest.contains('CS');
                isLegal = teamOverrideForTest.contains('LEGAL');
                isFinance = teamOverrideForTest.contains('FINANCE');
                return;
            }
            List<User> me = [
                SELECT Profile.Name, Profile.PermissionsModifyAllData, UserRole.Name, UserRole.DeveloperName
                FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1
            ];
            if (me.isEmpty()) {
                return;
            }
            Boolean admin = me[0].Profile.PermissionsModifyAllData == true;
            String profileName = me[0].Profile.Name == null ? '' : me[0].Profile.Name;
            String roleName = me[0].UserRole == null ? '' : me[0].UserRole.Name;
            String roleKey = me[0].UserRole == null ? '' : me[0].UserRole.DeveloperName;
            isCs = admin || profileName.startsWith('JKP - Customer Service') || roleName == ROLE_CS;
            isLegal = admin || profileName.startsWith('JKP - Legal') || roleName == ROLE_LEGAL;
            isFinance = admin || profileName.startsWith('JKP - Finance') || roleKey == ROLE_FINANCE;
        }
    }

    @TestVisible
    private static Set<String> teamOverrideForTest = null;

    // ====================================================================================
    // HELPERS
    // ====================================================================================
    public static Boolean isClosed(Task t) {
        return t.Status == 'Completed' || t.Status == 'Closed';
    }

    /** The case's files, newest first, read once. CreatedDate decides which draft is the latest. */
    public static Map<Id, List<Sub_Document__c>> filesOf(Set<Id> caseIds) {
        Map<Id, List<Sub_Document__c>> byCase = new Map<Id, List<Sub_Document__c>>();
        for (Id caseId : caseIds) {
            byCase.put(caseId, new List<Sub_Document__c>());
        }
        for (Sub_Document__c file : [
            SELECT Id, Name, Item_Id__c, CreatedDate, CreatedBy.Name, Document__r.Name, Document__r.Case__c
            FROM Sub_Document__c WHERE Document__r.Case__c IN :caseIds
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC, Id DESC
        ]) {
            byCase.get(file.Document__r.Case__c).add(file);
        }
        return byCase;
    }

    public static Sub_Document__c newestIn(List<Sub_Document__c> files, String folder) {
        for (Sub_Document__c file : orEmptyFiles(files)) {
            if (file.Document__r != null && file.Document__r.Name == folder) {
                return file;
            }
        }
        return null;
    }

    private static List<String> missingOrUnreadable(List<Sub_Document__c> files, String folder, String what) {
        Sub_Document__c newest = newestIn(files, folder);
        if (newest == null) {
            return new List<String>{ 'upload ' + what + ' into the ' + folder + ' folder' };
        }
        if (!isImageOrPdf(newest.Name)) {
            return new List<String>{ 'the latest file in the ' + folder + ' folder ("' + newest.Name
                + '") is not an image or a PDF - upload ' + what + ' as a PDF or an image' };
        }
        return new List<String>();
    }

    public static Boolean isImageOrPdf(String fileName) {
        if (String.isBlank(fileName) || !fileName.contains('.')) {
            return false;
        }
        return ACCEPTED_EXTENSIONS.contains(fileName.substringAfterLast('.').trim().toLowerCase());
    }

    public static String describe(Sub_Document__c file) {
        if (file == null) {
            return 'no draft is on file';
        }
        return file.Name + ' (uploaded ' + file.CreatedDate.format('dd/MM/yyyy HH:mm')
            + (file.CreatedBy == null ? '' : ' by ' + file.CreatedBy.Name) + ')';
    }

    private static Map<Id, List<Task>> openTasksOf(Set<Id> caseIds) {
        Map<Id, List<Task>> byCase = new Map<Id, List<Task>>();
        for (Task open : [
            SELECT Id, Subject, WhatId FROM Task
            WHERE WhatId IN :caseIds AND Subject IN :ALL_TASKS AND Status != 'Completed' AND Status != 'Closed'
            WITH SYSTEM_MODE
        ]) {
            if (!byCase.containsKey(open.WhatId)) {
                byCase.put(open.WhatId, new List<Task>());
            }
            byCase.get(open.WhatId).add(open);
        }
        return byCase;
    }

    private static Map<Id, Opportunity> bookingsOf(List<Case> cases) {
        Set<Id> bookingIds = new Set<Id>();
        for (Case record : cases) {
            if (record.Opportunity__c != null) {
                bookingIds.add(record.Opportunity__c);
            }
        }
        if (bookingIds.isEmpty()) {
            return new Map<Id, Opportunity>();
        }
        return new Map<Id, Opportunity>([
            SELECT Id, CS_Member__c FROM Opportunity WHERE Id IN :bookingIds WITH SYSTEM_MODE
        ]);
    }

    private static Id csOfficerFor(Case record, Map<Id, Opportunity> bookings, Set<Id> csOwners, Id fallbackCs) {
        Opportunity booking = record.Opportunity__c == null ? null : bookings.get(record.Opportunity__c);
        return pickCs(booking == null ? null : booking.CS_Member__c, record.OwnerId, csOwners, fallbackCs);
    }

    /**
     * Who does Customer Service's part of a ticket: the CS officer of the sale; else the ticket's owner
     * when that is a CS officer (the one who raised it); else the first holder of the CS role; else
     * the owner whoever they are.
     */
    private static Id pickCs(Id bookingCs, Id ownerId, Set<Id> csOwners, Id fallbackCs) {
        if (bookingCs != null) {
            return bookingCs;
        }
        if (ownerId != null && csOwners.contains(ownerId)) {
            return ownerId;
        }
        return fallbackCs != null ? fallbackCs : ownerOrMe(ownerId);
    }

    /** The owners of these tickets who are active Customer Service officers. */
    private static Set<Id> csUsersAmong(List<Case> cases) {
        Set<Id> ownerIds = new Set<Id>();
        for (Case record : cases) {
            if (record.OwnerId != null && record.OwnerId.getSObjectType() == User.SObjectType) {
                ownerIds.add(record.OwnerId);
            }
        }
        Set<Id> cs = new Set<Id>();
        if (ownerIds.isEmpty()) {
            return cs;
        }
        for (User owner : [
            SELECT Id, Profile.Name, UserRole.Name FROM User
            WHERE Id IN :ownerIds AND IsActive = true WITH SYSTEM_MODE
        ]) {
            String profileName = owner.Profile == null || owner.Profile.Name == null ? '' : owner.Profile.Name;
            String roleName = owner.UserRole == null ? '' : owner.UserRole.Name;
            if (profileName.startsWith('JKP - Customer Service') || roleName == ROLE_CS) {
                cs.add(owner.Id);
            }
        }
        return cs;
    }

    // A queue never takes a task
    private static Id ownerOrMe(Id ownerId) {
        return ownerId != null && ownerId.getSObjectType() == User.SObjectType ? ownerId : UserInfo.getUserId();
    }

    private static String unitLabel(Case record) {
        return record.Unit__r != null && String.isNotBlank(record.Unit__r.Unit_Name_Code__c)
            ? 'unit ' + record.Unit__r.Unit_Name_Code__c : 'the unit';
    }

    private static Case caseFor(Map<Id, Case> changes, Id caseId) {
        if (!changes.containsKey(caseId)) {
            changes.put(caseId, new Case(Id = caseId));
        }
        return changes.get(caseId);
    }

    // The fields a person can change, so a closed ticket can tell an edit from a re-save
    private static List<String> editableFields;

    private static List<String> changedFields(Case now, Case before) {
        if (editableFields == null) {
            editableFields = new List<String>();
            for (Schema.SObjectField field : Case.SObjectType.getDescribe().fields.getMap().values()) {
                Schema.DescribeFieldResult describe = field.getDescribe();
                if (describe.isUpdateable() && !describe.isCalculated()) {
                    editableFields.add(describe.getName());
                }
            }
        }
        List<String> changed = new List<String>();
        for (String name : editableFields) {
            if (now.get(name) != before.get(name)) {
                changed.add(name);
            }
        }
        return changed;
    }

    // Folder and relink jobs keep a closed ticket's SharePoint links current; they are not edits
    private static Boolean isBackgroundJob() {
        Quiddity running = Request.getCurrent().getQuiddity();
        return running == Quiddity.QUEUEABLE || running == Quiddity.BATCH_APEX
            || running == Quiddity.FUTURE || running == Quiddity.SCHEDULED;
    }

    private static List<Task> orEmpty(List<Task> given) {
        return given == null ? new List<Task>() : given;
    }

    private static List<Sub_Document__c> orEmptyFiles(List<Sub_Document__c> given) {
        return given == null ? new List<Sub_Document__c>() : given;
    }
}