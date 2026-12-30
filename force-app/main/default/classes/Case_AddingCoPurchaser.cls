/**
 * The Addendum lane that adds a joint owner to a booking (BRD ACP 01 - ACP 08).
 *
 * It is NOT a Deed of Assignment. A Deed of Assignment REPLACES the purchaser: the booking is
 * cancelled, a new one is raised for the new buyer and SAP gets a new sale order. This flow ADDS a
 * party and changes nothing else (ACP 01.5, ACP 07.2) - the existing purchaser stays primary, the
 * booking stays where it is, and SAP maps the new person onto the sale order that is already there.
 *
 * In Salesforce a co-purchaser is simply a second APPLICANT on the booking, exactly as the booking
 * form writes one. So the whole flow ends in three records: an Account, a Contact and an
 * Applicant__c row with IsPrimary false. Nothing else about the booking moves.
 *
 * The three tasks, in order:
 *   1. Verify & Upload Co-purchaser Documents  (CS)     - details and papers, then Compliance is told
 *   2. Confirm Addendum                        (Legal)  - closing it emails the addendum to both parties
 *   3. Addendum Signing                        (CS)     - closing it puts the co-purchaser on the booking
 *                                                         and closes the ticket
 *
 * Why the subjects are not the bare words on the flowchart: a task's Next Action screen is found by
 * matching Task Master on the SUBJECT ALONE. "Verify & Upload Documents" and "Signing" are already
 * taken by the Deed of Assignment, so an Addendum task under those names would open the Deed of
 * Assignment's screens.
 */
public without sharing class Case_AddingCoPurchaser {

    public static final String TASK_VERIFY_DOCS      = 'Verify & Upload Co-purchaser Documents';
    public static final String TASK_CONFIRM_ADDENDUM = 'Confirm Addendum';
    public static final String TASK_SIGNING          = 'Addendum Signing';

    // Document folders the flow itself fills, named exactly as the Document Master names them.
    @TestVisible
    private static final String DOC_CONFIRMED_ADDENDUM = 'Confirmed Addendum';
    @TestVisible
    private static final String DOC_SIGNED_ADDENDUM    = 'Signed Addendum';

    public static final String CASE_TYPE = 'Addendum';
    public static final String SUB_TYPE  = 'adding a co-purchaser';

    private static final String ROLE_CS         = 'Executive Customer Service';
    private static final String ROLE_LEGAL      = 'Head - Legal';
    private static final String ROLE_COMPLIANCE = 'Head - Compliance';
    private static final String ROLE_FINANCE    = 'Senior_Accountant_Financial_Accounting';
    private static final String CS_PROFILE      = 'JKP - Customer Service';
    private static final String SENDER_NAME     = 'JKP Support';
    // One template per party. Two emails rather than one, because the existing owner and the person
    // being added are in different positions: a single message to both had to say "Dear Customer"
    // and left each of them working out which half applied to them.
    private static final String TEMPLATE_EXISTING_OWNER = 'Addendum_Co_Purchaser_Existing_Owner';
    private static final String TEMPLATE_NEW_OWNER      = 'Addendum_Co_Purchaser_New_Owner';

    private static Set<Id> startedCaseIds = new Set<Id>();

    // ====================================================================================
    // WHICH CASES THIS LANE OWNS
    // ====================================================================================
    /**
     * An Addendum whose Sub Type is "adding a co-purchaser". Both halves matter: the record type
     * covers every kind of addendum, and the other kinds (car park, price change, unit
     * customisation) are a different flow with a different checklist - they stay with
     * CaseDOAHandler until their own lane is built.
     */
    public static Boolean isCoPurchaserAddendum(String caseType, String subType) {
        return String.isNotBlank(caseType) && caseType.equalsIgnoreCase(CASE_TYPE)
            && String.isNotBlank(subType) && subType.equalsIgnoreCase(SUB_TYPE);
    }

    public static Boolean isCoPurchaserAddendum(Case record) {
        return record != null && isCoPurchaserAddendum(record.Type, record.Sub_Type__c);
    }

    // ====================================================================================
    // BEFORE SAVE: KEEP THE COMMUNICATION ADDRESS HONEST
    // ====================================================================================
    /**
     * While "Communication Address Same as Permanent" is ticked, the communication address is held
     * as a COPY of the permanent one rather than left empty. The booking form works the same way,
     * and it means anything reading the communication address - the addendum itself, a letter, the
     * Contact created at signing - finds an address there instead of nothing.
     */
    public static void mirrorCommunicationAddress(List<Case> newCases) {
        for (Case record : newCases) {
            if (!isCoPurchaserAddendum(record) || record.Co_Purchaser_Same_Address__c != true) {
                continue;
            }
            record.Co_Purchaser_Communication_Address__Street__s      = record.Co_Purchaser_Permanent_Address__Street__s;
            record.Co_Purchaser_Communication_Address__City__s        = record.Co_Purchaser_Permanent_Address__City__s;
            record.Co_Purchaser_Communication_Address__StateCode__s   = record.Co_Purchaser_Permanent_Address__StateCode__s;
            record.Co_Purchaser_Communication_Address__PostalCode__s  = record.Co_Purchaser_Permanent_Address__PostalCode__s;
            record.Co_Purchaser_Communication_Address__CountryCode__s = record.Co_Purchaser_Permanent_Address__CountryCode__s;
        }
    }

    // ====================================================================================
    // 1. THE TICKET'S FIRST TASK AND ITS DOCUMENT FOLDERS (ACP 01, ACP 02)
    // ====================================================================================
    /**
     * Runs on insert AND on the update that first makes a case a co-purchaser addendum. Sub Type is
     * not always set at creation - a case raised from the app or from the booking's Cases list
     * arrives typed but without it - so an insert-only hook would leave those tickets with no task.
     */
    public static void handleCaseTyped(List<Case> newCases, Map<Id, Case> oldMap) {
        List<Case> starting = new List<Case>();
        for (Case record : newCases) {
            if (!isCoPurchaserAddendum(record) || record.Id == null) {
                continue;
            }
            Case before = oldMap == null ? null : oldMap.get(record.Id);
            if (before == null || !isCoPurchaserAddendum(before)) {
                starting.add(record);
            }
        }
        if (starting.isEmpty()) {
            return;
        }

        // A ticket that already carries the task keeps it - re-typing a case never raises a second.
        Set<Id> caseIds = new Map<Id, Case>(starting).keySet();
        Set<Id> alreadyStarted = new Set<Id>(startedCaseIds);
        for (Task existing : [
            SELECT WhatId FROM Task
            WHERE WhatId IN :caseIds AND Subject = :TASK_VERIFY_DOCS WITH SYSTEM_MODE
        ]) {
            alreadyStarted.add(existing.WhatId);
        }

        Map<Id, Opportunity> bookings = bookingsOf(starting);
        Id fallbackCs = Case_DeedOfAssignment.getUserByRole(ROLE_CS);

        List<Task> toRaise = new List<Task>();
        List<Case> toStart = new List<Case>();
        for (Case record : starting) {
            if (alreadyStarted.contains(record.Id)) {
                continue;
            }
            Task first = new Task(
                Subject      = TASK_VERIFY_DOCS,
                Status       = 'Not Started',
                Priority     = 'Medium',
                ActivityDate = Date.today().addDays(3),
                WhatId       = record.Id,
                OwnerId      = csOfficerFor(record, bookings, fallbackCs),
                Description  =
                    'Capture the co-purchaser\'s details and upload clear scanned copies of:\n'
                    + '• Customer Due Diligence Form\n'
                    + '• National Identity Card\n'
                    + '• Passport (if expired: lost affidavit)\n'
                    + '• Customer Risk Profile\n'
                    + '• Anti Money Laundering\n'
                    + '• If Dual Citizen: Dual Citizenship Certification\n'
                    + '• Power of Attorney (if applicable)\n\n'
                    + 'These are the CO-PURCHASER\'s papers. The existing purchaser\'s file is not '
                    + 'collected again. Use Next Action on this task - one screen takes the details '
                    + 'and the documents together.'
            );
            toRaise.add(first);
            toStart.add(record);
            startedCaseIds.add(record.Id);
        }

        if (!toRaise.isEmpty()) {
            Database.insert(toRaise, AccessLevel.SYSTEM_MODE);
            for (Task raised : toRaise) {
                Case_DeedOfAssignment.sendBellNotification('New Task Assigned',
                    'You have been assigned: ' + raised.Subject, raised.WhatId, raised.OwnerId);
            }
        }
        createDocumentFolders(toStart);
    }

    /**
     * The ticket's own folder in SharePoint with one folder inside it for every document this lane
     * collects. Queued, because folders are made with callouts and a trigger cannot call out.
     */
    @TestVisible
    private static void createDocumentFolders(List<Case> cases) {
        List<Id> wanted = new List<Id>();
        for (Case record : cases) {
            if (String.isBlank(record.Document_Id__c)) {
                wanted.add(record.Id);
            }
        }
        if (wanted.isEmpty() || Test.isRunningTest()) {
            return;
        }
        try {
            System.enqueueJob(new CreateSharePointFoldersQueueable(wanted));
        } catch (Exception couldNotQueue) {
            // The ticket and its task still stand; the folders can be made again by re-saving it.
            System.debug(LoggingLevel.ERROR,
                'Co-purchaser document folders were not queued: ' + couldNotQueue.getMessage());
        }
    }

    // ====================================================================================
    // 2. REFUSING A CLOSURE THE FLOW IS NOT READY FOR
    // ====================================================================================
    /**
     * A task closed straight from the Status picklist goes around every screen, so each rule the
     * BRD puts on finishing a step is enforced here, on the save itself:
     *   ACP 02.5  the verification task needs the co-purchaser's details and every mandatory paper
     *   ACP 04.3  Legal cannot close without the confirmed addendum attached
     *   ACP 06.3  only Customer Service closes the signing task
     *   ACP 06.4  the signed addendum, with its signing and upload dates, closes the signing task
     */
    public static void validateManualTaskClosure(List<Task> newTasks, Map<Id, Task> oldMap) {
        if (oldMap == null) {
            return;
        }
        Map<Id, List<Task>> closingByCase = new Map<Id, List<Task>>();
        for (Task now : newTasks) {
            Task before = oldMap.get(now.Id);
            if (before == null || !closing(now, before) || now.WhatId == null || now.Subject == null) {
                continue;
            }
            if (!String.valueOf(now.WhatId).startsWith('500')) {
                continue;
            }
            if (!closingByCase.containsKey(now.WhatId)) {
                closingByCase.put(now.WhatId, new List<Task>());
            }
            closingByCase.get(now.WhatId).add(now);
        }
        if (closingByCase.isEmpty()) {
            return;
        }
        Set<Id> caseIds = closingByCase.keySet();

        Map<Id, Case> cases = new Map<Id, Case>([
            SELECT Id, Type, Sub_Type__c, Opportunity__c,
                   Co_Purchaser_Salutation__c, Co_Purchaser_First_Name__c,
                   Co_Purchaser_Last_Name__c, Co_Purchaser_Email__c, Co_Purchaser_Phone__c,
                   Co_Purchaser_NIC__c, Co_Purchaser_Same_Address__c,
                   Co_Purchaser_Permanent_Address__Street__s,
                   Co_Purchaser_Permanent_Address__City__s,
                   Co_Purchaser_Permanent_Address__StateCode__s,
                   Co_Purchaser_Permanent_Address__PostalCode__s,
                   Co_Purchaser_Permanent_Address__CountryCode__s,
                   Co_Purchaser_Communication_Address__Street__s,
                   Co_Purchaser_Communication_Address__City__s,
                   Co_Purchaser_Communication_Address__StateCode__s,
                   Co_Purchaser_Communication_Address__PostalCode__s,
                   Co_Purchaser_Communication_Address__CountryCode__s,
                   Is_Dual_Citizen__c, Has_Power_of_Attorney__c, Passport_Expired__c,
                   Signing_Date__c, Upload_Date__c
            FROM Case WHERE Id IN :caseIds WITH SYSTEM_MODE
        ]);
        // Only this lane's cases are worth any further work.
        List<Case> mine = new List<Case>();
        for (Case record : cases.values()) {
            if (isCoPurchaserAddendum(record)) {
                mine.add(record);
            }
        }
        if (mine.isEmpty()) {
            return;
        }

        Map<Id, Set<String>> filled = filledFoldersOf(new Map<Id, Case>(mine).keySet());
        Map<Id, List<Document_Category__c>> checklists = DocumentCreationHandler.checklistsFor(mine);
        Boolean closerIsCs = runningUserIsCustomerService();

        for (Case record : mine) {
            Set<String> hasFile = filled.get(record.Id);
            for (Task closingTask : closingByCase.get(record.Id)) {

                if (closingTask.Subject == TASK_VERIFY_DOCS) {
                    List<String> blanks = whatIsStillBlank(record);
                    List<String> missing = new List<String>();
                    for (Document_Category__c category : orEmpty(checklists.get(record.Id))) {
                        if (category.Mandatory__c == true && !hasFile.contains(category.Name)) {
                            missing.add(category.Name);
                        }
                    }
                    List<String> todo = new List<String>();
                    if (!blanks.isEmpty()) {
                        todo.add('fill in ' + andList(blanks) + ' on the case');
                    }
                    if (!missing.isEmpty()) {
                        todo.add('upload every required document. Still missing: '
                            + String.join(missing, ', '));
                    }
                    if (!todo.isEmpty()) {
                        closingTask.addError('Before closing this task, ' + String.join(todo, '; and ')
                            + '. Next Action on this task does both in one screen.');
                    }

                } else if (closingTask.Subject == TASK_CONFIRM_ADDENDUM) {
                    if (!hasFile.contains(DOC_CONFIRMED_ADDENDUM)) {
                        closingTask.addError('Attach the confirmed addendum to the '
                            + DOC_CONFIRMED_ADDENDUM + ' folder on this case before closing this '
                            + 'task. The version you close here is the version emailed to the '
                            + 'customer and the co-purchaser.');
                    }

                } else if (closingTask.Subject == TASK_SIGNING) {
                    // ACP 06.3: who may close is asked first - what is missing is not their concern
                    // if closing the task was never theirs to do.
                    if (!systemIsClosingTasks && !closerIsCs
                            && closingTask.OwnerId != UserInfo.getUserId()) {
                        closingTask.addError('Only Customer Service can close the signing task. If '
                            + 'you are standing in for CS, have the task reassigned to you first.');
                        continue;
                    }
                    List<String> problems = new List<String>();
                    if (!hasFile.contains(DOC_SIGNED_ADDENDUM)) {
                        problems.add('upload the signed addendum into the ' + DOC_SIGNED_ADDENDUM + ' folder');
                    }
                    if (record.Signing_Date__c == null) {
                        problems.add('set the Signing Date');
                    }
                    if (record.Upload_Date__c == null) {
                        problems.add('set the Upload Date');
                    }
                    if (record.Signing_Date__c != null && record.Upload_Date__c != null
                            && record.Signing_Date__c > record.Upload_Date__c) {
                        problems.add('the Signing Date cannot be later than the Upload Date');
                    }
                    Date today = Date.today();
                    if (record.Signing_Date__c != null && record.Signing_Date__c > today) {
                        problems.add('the Signing Date cannot be in the future');
                    }
                    if (record.Upload_Date__c != null && record.Upload_Date__c > today) {
                        problems.add('the Upload Date cannot be in the future');
                    }
                    if (!problems.isEmpty()) {
                        closingTask.addError('Before closing this task, ' + String.join(problems, '; ') + '.');
                    }
                }
            }
        }
    }

    // ====================================================================================
    // 3. THE TASK CHAIN (ACP 03 - ACP 08)
    // ====================================================================================
    public static void handleTaskCompletion(List<Task> updatedTasks, Map<Id, Task> oldMap) {
        Set<Id> parentCaseIds = new Set<Id>();
        for (Task now : updatedTasks) {
            Task before = oldMap == null ? null : oldMap.get(now.Id);
            if (before != null && closing(now, before) && now.WhatId != null
                    && now.WhatId.getSObjectType() == Case.SObjectType) {
                parentCaseIds.add(now.WhatId);
            }
        }
        if (parentCaseIds.isEmpty()) {
            return;
        }

        Map<Id, Case> cases = new Map<Id, Case>([
            SELECT Id, CaseNumber, Type, Sub_Type__c, Status, OwnerId, ContactEmail,
                   AccountId, ContactId, Email__c, Name__c, Opportunity__c,
                   Opportunity__r.Name, Opportunity__r.AccountId, Opportunity__r.ContactId,
                   Opportunity__r.CS_Member__c, Unit__r.Unit_Name_Code__c,
                   Project__r.Name, Account.Name,
                   Co_Purchaser_Salutation__c, Co_Purchaser_First_Name__c, Co_Purchaser_Last_Name__c,
                   Co_Purchaser_Email__c, Co_Purchaser_Phone__c, Co_Purchaser_NIC__c,
                   Co_Purchaser_Account__c, Co_Purchaser_Contact__c, Co_Purchaser_Applicant__c,
                   Co_Purchaser_Permanent_Address__Street__s, Co_Purchaser_Permanent_Address__City__s,
                   Co_Purchaser_Permanent_Address__StateCode__s,
                   Co_Purchaser_Permanent_Address__PostalCode__s,
                   Co_Purchaser_Permanent_Address__CountryCode__s,
                   Co_Purchaser_Communication_Address__Street__s,
                   Co_Purchaser_Communication_Address__City__s,
                   Co_Purchaser_Communication_Address__StateCode__s,
                   Co_Purchaser_Communication_Address__PostalCode__s,
                   Co_Purchaser_Communication_Address__CountryCode__s
            FROM Case WHERE Id IN :parentCaseIds WITH SYSTEM_MODE
        ]);

        Id fallbackCs  = null;
        Id legalUserId = null;
        Id complianceUserId = null;
        Boolean rolesResolved = false;

        List<Task> nextTasks  = new List<Task>();
        List<Case> toClose    = new List<Case>();
        List<Case> toStamp    = new List<Case>();
        List<Messaging.SingleEmailMessage> toSend = new List<Messaging.SingleEmailMessage>();
        List<Case> documentFor = new List<Case>();
        // The case each queued email belongs to, in the order they are sent, so the results can be
        // read back against them.
        List<Id> issuedForCase = new List<Id>();
        Map<Id, Id> officerForCase = new Map<Id, Id>();

        for (Task now : updatedTasks) {
            Task before = oldMap == null ? null : oldMap.get(now.Id);
            if (before == null || !closing(now, before)) {
                continue;
            }
            Case parent = cases.get(now.WhatId);
            if (parent == null || !isCoPurchaserAddendum(parent)) {
                continue;
            }
            if (!rolesResolved) {
                fallbackCs      = Case_DeedOfAssignment.getUserByRole(ROLE_CS);
                legalUserId     = Case_DeedOfAssignment.getUserByRole(ROLE_LEGAL);
                complianceUserId = Case_DeedOfAssignment.getUserByRole(ROLE_COMPLIANCE);
                rolesResolved = true;
            }
            Id csOfficer = parent.Opportunity__r != null && parent.Opportunity__r.CS_Member__c != null
                ? parent.Opportunity__r.CS_Member__c
                : (fallbackCs != null ? fallbackCs : parent.OwnerId);

            // ---------------------------------------------------------------- ACP 03 + ACP 04
            if (now.Subject == TASK_VERIFY_DOCS) {
                // Compliance is told and Legal is given its task in the SAME breath: ACP 03.4 says
                // the two run in parallel, so Legal never waits on Compliance.
                if (complianceUserId != null) {
                    Case_DeedOfAssignment.sendBellNotification(
                        'Co-purchaser documents verified - please review',
                        'Case ' + parent.CaseNumber + ': ' + coPurchaserName(parent)
                            + ' is being added to ' + bookingLabel(parent)
                            + '. Review their documents, including the AML and the Customer Risk '
                            + 'Profile, and record what you find in Compliance Outcome. Legal is '
                            + 'working in parallel and does not wait for you.',
                        parent.Id, complianceUserId);
                }
                toStamp.add(new Case(Id = parent.Id, Compliance_Outcome__c = 'Pending Review'));

                nextTasks.add(new Task(
                    Subject      = TASK_CONFIRM_ADDENDUM,
                    Status       = 'Not Started',
                    Priority     = 'High',
                    ActivityDate = Date.today().addDays(2),
                    WhatId       = parent.Id,
                    OwnerId      = legalUserId != null ? legalUserId : parent.OwnerId,
                    Description  = 'Draft and confirm the addendum adding ' + coPurchaserName(parent)
                        + ' as a co-purchaser on ' + bookingLabel(parent) + '.\n\n'
                        + 'It merges the existing purchaser, the co-purchaser, the unit, the '
                        + 'original SPA reference and the ownership terms. Attach the confirmed '
                        + 'version to the ' + DOC_CONFIRMED_ADDENDUM + ' folder - the task cannot '
                        + 'be closed without it, and closing it emails that version to both parties.'
                ));
            }
            // ---------------------------------------------------------------- ACP 05 + ACP 06
            else if (now.Subject == TASK_CONFIRM_ADDENDUM) {
                List<Messaging.SingleEmailMessage> issued = CaseClmDocuments.hasAttachment(parent.Id)
                    ? new List<Messaging.SingleEmailMessage>() : addendumEmails(parent);
                if (CaseClmDocuments.hasAttachment(parent.Id)) {
                    // Legal confirmed with the generated addendum: it goes to both parties with the
                    // team's document email (sendTheDocument) in place of the two notices
                    documentFor.add(parent);
                    officerForCase.put(parent.Id, csOfficer);
                } else if (!issued.isEmpty()) {
                    // Stamped only once the send has actually been accepted - see below. Recording
                    // "issued" before knowing would make the ticket claim something that may not
                    // have happened.
                    for (Messaging.SingleEmailMessage one : issued) {
                        toSend.add(one);
                        issuedForCase.add(parent.Id);
                    }
                    officerForCase.put(parent.Id, csOfficer);
                } else {
                    // ACP 05.3: a send that cannot happen raises an alert to CS. The flow still
                    // advances to signing - what it must not do is pretend the email went. When
                    // Legal confirmed with a generated addendum, their screen refuses instead.
                    CaseClmDocuments.noteRefusal(parent.Id, 'there is no email address for either party');
                    Case_DeedOfAssignment.sendBellNotification('Addendum could not be emailed',
                        'Case ' + parent.CaseNumber + ' has no email address for either party, so '
                            + 'the confirmed addendum was not sent. Send it by hand and record it '
                            + 'on the ticket.', parent.Id, csOfficer);
                }

                nextTasks.add(new Task(
                    Subject      = TASK_SIGNING,
                    Status       = 'Not Started',
                    Priority     = 'Medium',
                    ActivityDate = Date.today().addDays(3),
                    WhatId       = parent.Id,
                    OwnerId      = csOfficer,
                    Description  = 'The addendum is confirmed by Legal and has gone to the customer. '
                        + 'Arrange signing, then upload the signed copy into the '
                        + DOC_SIGNED_ADDENDUM + ' folder and set the Signing Date and Upload Date.\n\n'
                        + 'Closing this task adds ' + coPurchaserName(parent) + ' to '
                        + bookingLabel(parent) + ' as a joint applicant and closes the ticket.'
                ));
            }
            // ---------------------------------------------------------------- ACP 06.4, 07, 08
            else if (now.Subject == TASK_SIGNING) {
                List<String> failures = new List<String>();
                Case joined;
                try {
                    joined = addTheCoPurchaserToTheBooking(parent);
                } catch (Exception couldNotJoin) {
                    failures.add('the co-purchaser could not be added to the booking ('
                        + couldNotJoin.getMessage() + ')');
                }
                if (joined != null) {
                    toStamp.add(joined);
                }

                // ACP 07: SAP maps the co-purchaser onto the EXISTING sale order - no new order is
                // raised and the existing one is not cancelled. The outbound push to SAP is not
                // built in this org yet, so Finance is told to do the mapping and record the code.
                Id financeUserId = Case_DeedOfAssignment.getUserByRole(ROLE_FINANCE);
                if (financeUserId != null) {
                    Case_DeedOfAssignment.sendBellNotification(
                        'Addendum signed - map the co-purchaser in SAP',
                        'Case ' + parent.CaseNumber + ': ' + coPurchaserName(parent)
                            + ' is now a joint applicant on ' + bookingLabel(parent)
                            + '. Map them onto the EXISTING sale order in SAP - no new sale order is '
                            + 'raised and the existing one is not cancelled - then put the SAP '
                            + 'customer code on the ticket.',
                        parent.Id, financeUserId);
                }
                if (!failures.isEmpty()) {
                    Case_DeedOfAssignment.sendBellNotification('Signing completed with problems',
                        'Case ' + parent.CaseNumber + ': ' + String.join(failures, '; ')
                            + '. Please check before the addendum is filed.', parent.Id, now.OwnerId);
                }
                // ACP 08.1: the ticket closes itself. The status is system-set, never typed.
                toClose.add(new Case(Id = parent.Id, Status = 'Closed'));
            }
        }

        // Sent first, because whether it went decides what the ticket is allowed to claim.
        sendTheAddendum(toSend, issuedForCase, officerForCase, toStamp);
        sendTheDocument(documentFor, officerForCase, toStamp);

        if (!nextTasks.isEmpty()) {
            Database.insert(nextTasks, AccessLevel.SYSTEM_MODE);
            for (Task raised : nextTasks) {
                Case_DeedOfAssignment.sendBellNotification('New Task Created',
                    'You have been assigned: ' + raised.Subject, raised.WhatId, raised.OwnerId);
            }
        }
        // The stamps and the closure touch the same cases, so they go in one pass - two updates of
        // one record in a trigger is how a case ends up losing the first of them.
        Map<Id, Case> merged = new Map<Id, Case>();
        for (Case change : toStamp) {
            Case held = merged.get(change.Id);
            if (held == null) {
                merged.put(change.Id, change);
            } else {
                for (String field : change.getPopulatedFieldsAsMap().keySet()) {
                    if (field != 'Id') {
                        held.put(field, change.get(field));
                    }
                }
            }
        }
        for (Case change : toClose) {
            Case held = merged.get(change.Id);
            if (held == null) {
                merged.put(change.Id, change);
            } else {
                held.Status = change.Status;
            }
        }
        if (!merged.isEmpty()) {
            Database.update(merged.values(), false, AccessLevel.SYSTEM_MODE);
        }
    }

    /**
     * ACP 05.2 when Legal confirmed with the generated addendum: the team's document email
     * (CaseClmDocuments.sendDocument) to the existing purchaser and to the person being added, the
     * same people as the notices. The ticket is stamped with whoever it reached; anyone it missed
     * is noted, so Legal's screen stays open, and Customer Service gets a bell.
     */
    private static void sendTheDocument(List<Case> parents, Map<Id, Id> officerForCase, List<Case> toStamp) {
        for (Case parent : parents) {
            List<CaseClmDocuments.Recipient> to = new List<CaseClmDocuments.Recipient>();
            for (String address : addressesOf(new List<String>{ parent.Email__c, parent.ContactEmail })) {
                to.add(new CaseClmDocuments.Recipient(existingPurchaserName(parent), address));
            }
            for (String address : addressesOf(new List<String>{ parent.Co_Purchaser_Email__c })) {
                to.add(new CaseClmDocuments.Recipient(coPurchaserName(parent), address));
            }
            CaseClmDocuments.Sent sent = CaseClmDocuments.sendFiledDocument(
                parent.Id, CaseClmDocuments.KEY_ADDENDUM, parent.Opportunity__c, to);
            if (!sent.reached.isEmpty()) {
                toStamp.add(new Case(
                    Id = parent.Id,
                    Addendum_Issued_On__c = System.now(),
                    Addendum_Sent_To__c = String.join(sent.reached, ', ').left(255)
                ));
            }
            if (!sent.missed.isEmpty() || sent.reached.isEmpty()) {
                Case_DeedOfAssignment.sendBellNotification('Addendum could not be emailed',
                    'The confirmed addendum was NOT sent'
                        + (sent.missed.isEmpty() ? ' - there is no email address for either party'
                            : ' to ' + String.join(sent.missed, '; '))
                        + '. Send it by hand and record it on the ticket.',
                    parent.Id, officerForCase.get(parent.Id));
            }
        }
    }

    /**
     * Sends the confirmed addendum and believes only what comes back (BRD ACP 05.3).
     *
     * Messaging.sendEmail with allOrNone false does NOT throw on a refused address - it hands the
     * failure back in the result, which the first version of this threw away. The ticket then
     * stamped "issued" whether or not anything had gone, which is the one thing an audit trail
     * must never do. Now the stamp follows the send, and a failure reaches Customer Service with
     * the reason on it so they can send it by hand.
     */
    private static void sendTheAddendum(List<Messaging.SingleEmailMessage> toSend,
            List<Id> issuedForCase, Map<Id, Id> officerForCase, List<Case> toStamp) {
        if (toSend.isEmpty()) {
            return;
        }
        List<Messaging.SendEmailResult> results;
        try {
            results = Messaging.sendEmail(toSend, false);
        } catch (Exception refused) {
            // The whole batch was refused outright - the org will not send at all
            for (Id caseId : issuedForCase) {
                CaseClmDocuments.noteRefusal(caseId, refused.getMessage());
            }
            for (Integer at = 0; at < issuedForCase.size(); at++) {
                Case_DeedOfAssignment.sendBellNotification('Addendum could not be emailed',
                    'The confirmed addendum was NOT sent: ' + refused.getMessage()
                        + '. Send it by hand and record it on the ticket.',
                    issuedForCase[at], officerForCase.get(issuedForCase[at]));
            }
            return;
        }
        // A ticket sends TWO emails, so the results are gathered per ticket before anything is
        // written: one stamp naming everybody it reached, and one alert naming everybody it did not.
        Map<Id, List<String>> reached = new Map<Id, List<String>>();
        Map<Id, List<String>> missed = new Map<Id, List<String>>();
        for (Integer at = 0; at < results.size() && at < issuedForCase.size(); at++) {
            Id caseId = issuedForCase[at];
            String addressed = String.join(toSend[at].getToAddresses(), ', ');
            if (results[at].isSuccess()) {
                if (!reached.containsKey(caseId)) {
                    reached.put(caseId, new List<String>());
                }
                reached.get(caseId).add(addressed);
                continue;
            }
            List<String> reasons = new List<String>();
            for (Messaging.SendEmailError problem : results[at].getErrors()) {
                reasons.add(problem.getStatusCode() + ': ' + problem.getMessage());
            }
            if (!missed.containsKey(caseId)) {
                missed.put(caseId, new List<String>());
            }
            missed.get(caseId).add(addressed + ' (' + String.join(reasons, '; ') + ')');
        }
        for (Id caseId : reached.keySet()) {
            toStamp.add(new Case(
                Id = caseId,
                Addendum_Issued_On__c = System.now(),
                Addendum_Sent_To__c = String.join(reached.get(caseId), ', ').left(255)
            ));
        }
        for (Id caseId : missed.keySet()) {
            CaseClmDocuments.noteRefusal(caseId, String.join(missed.get(caseId), '; '));
            Case_DeedOfAssignment.sendBellNotification('Addendum could not be emailed',
                'The confirmed addendum was NOT sent to ' + String.join(missed.get(caseId), '; ')
                    + '. Send it by hand and record it on the ticket.',
                caseId, officerForCase.get(caseId));
        }
    }

    // ====================================================================================
    // 4. PUTTING THE CO-PURCHASER ON THE BOOKING
    // ====================================================================================
    /**
     * The whole point of this lane, in records: an Account, a Contact and an Applicant__c row
     * against the booking that is already there.
     *
     * Nothing about the booking changes - not its customer, not its stage, not its schedule. The
     * existing purchaser stays the PRIMARY applicant and the co-purchaser joins as a second one,
     * which is exactly the shape the booking form produces for a joint purchase.
     *
     * A person who already has an account here is reused rather than duplicated, matched on name
     * and phone the same way the booking form matches one.
     *
     * @return the changes to stamp on the case, or null when there is no booking to join
     */
    @TestVisible
    private static Case addTheCoPurchaserToTheBooking(Case parent) {
        if (parent.Opportunity__c == null) {
            throw new CoPurchaserException('this ticket is not linked to a booking, so there is '
                + 'nothing to add the co-purchaser to');
        }
        if (String.isBlank(parent.Co_Purchaser_Last_Name__c)) {
            throw new CoPurchaserException('the Co-purchaser Last Name is blank, so no customer '
                + 'record could be created');
        }

        Database.DMLOptions allowDuplicates = new Database.DMLOptions();
        allowDuplicates.DuplicateRuleHeader.allowSave = true;
        allowDuplicates.optAllOrNone = true;

        String fullName = coPurchaserName(parent);
        String phoneKey = digitsOf(parent.Co_Purchaser_Phone__c);

        // ---- the account: reuse the one this person already has, or raise a new one
        Id accountId = parent.Co_Purchaser_Account__c;
        if (accountId == null) {
            for (Account candidate : [
                SELECT Id, Phone FROM Account WHERE Name = :fullName WITH SYSTEM_MODE
                ORDER BY CreatedDate ASC
            ]) {
                if (digitsOf(candidate.Phone) == phoneKey) {
                    accountId = candidate.Id;
                    break;
                }
            }
        }
        if (accountId == null) {
            Account added = new Account(Name = fullName, Phone = parent.Co_Purchaser_Phone__c);
            // A co-purchaser is a Customer, never a Channel Partner. Left unset the account takes
            // the saver's default record type, which for Customer Service is Channel Partner - and
            // the buyer then collects a partner's folders in Salesforce and in SharePoint.
            Id buyerType = Case_DeedOfAssignment.customerRecordTypeId();
            if (buyerType != null) {
                added.RecordTypeId = buyerType;
            }
            applyAddresses(added, parent);
            if (Schema.SObjectType.Account.fields.getMap().containsKey('email__c')) {
                added.put('Email__c', parent.Co_Purchaser_Email__c);
            }
            Database.insert(added, allowDuplicates, AccessLevel.SYSTEM_MODE);
            accountId = added.Id;
        }

        // ---- the contact under it
        Id contactId = parent.Co_Purchaser_Contact__c;
        if (contactId == null) {
            for (Contact candidate : [
                SELECT Id, FirstName, LastName, Phone FROM Contact
                WHERE AccountId = :accountId WITH SYSTEM_MODE ORDER BY CreatedDate ASC
            ]) {
                Boolean samePhone = phoneKey != '' && digitsOf(candidate.Phone) == phoneKey;
                Boolean sameName = phoneKey == ''
                    && sameText(candidate.FirstName, parent.Co_Purchaser_First_Name__c)
                    && sameText(candidate.LastName, parent.Co_Purchaser_Last_Name__c);
                if (samePhone || sameName) {
                    contactId = candidate.Id;
                    break;
                }
            }
        }
        if (contactId == null) {
            Contact added = new Contact(
                AccountId  = accountId,
                Salutation = parent.Co_Purchaser_Salutation__c,
                FirstName  = parent.Co_Purchaser_First_Name__c,
                LastName   = parent.Co_Purchaser_Last_Name__c,
                Phone      = parent.Co_Purchaser_Phone__c,
                Email      = parent.Co_Purchaser_Email__c,
                MailingStreet      = parent.Co_Purchaser_Communication_Address__Street__s,
                MailingCity        = parent.Co_Purchaser_Communication_Address__City__s,
                MailingPostalCode  = parent.Co_Purchaser_Communication_Address__PostalCode__s,
                MailingStateCode   = parent.Co_Purchaser_Communication_Address__StateCode__s,
                MailingCountryCode = parent.Co_Purchaser_Communication_Address__CountryCode__s
            );
            Database.insert(added, allowDuplicates, AccessLevel.SYSTEM_MODE);
            contactId = added.Id;
        }

        // ---- the applicant row, which IS the joint ownership
        List<Applicant__c> onTheBooking = [
            SELECT Id, Account__c, IsPrimary__c FROM Applicant__c
            WHERE Opportunity__c = :parent.Opportunity__c WITH SYSTEM_MODE
        ];
        Id applicantId;
        Boolean hasPrimary = false;
        for (Applicant__c existing : onTheBooking) {
            if (existing.IsPrimary__c == true) {
                hasPrimary = true;
            }
            if (existing.Account__c == accountId) {
                applicantId = existing.Id;      // already a party - the ticket just records it
            }
        }
        // A booking made before applicants were captured can have no rows at all. Adding the
        // co-purchaser as a non-primary party to an empty list would leave a joint purchase with
        // no primary owner, so the existing purchaser takes their place first.
        if (!hasPrimary && parent.Opportunity__r != null && parent.Opportunity__r.AccountId != null
                && parent.Opportunity__r.AccountId != accountId) {
            Database.insert(new Applicant__c(
                Opportunity__c = parent.Opportunity__c,
                Account__c     = parent.Opportunity__r.AccountId,
                Contact__c     = parent.Opportunity__r.ContactId,
                IsPrimary__c   = true
            ), AccessLevel.SYSTEM_MODE);
        }
        if (applicantId == null) {
            Applicant__c joint = new Applicant__c(
                Opportunity__c = parent.Opportunity__c,
                Account__c     = accountId,
                Contact__c     = contactId,
                IsPrimary__c   = false        // ACP 01.5: this ADDS a party, it never replaces one
            );
            Database.insert(joint, AccessLevel.SYSTEM_MODE);
            applicantId = joint.Id;
        }

        return new Case(
            Id = parent.Id,
            Co_Purchaser_Account__c   = accountId,
            Co_Purchaser_Contact__c   = contactId,
            Co_Purchaser_Applicant__c = applicantId
        );
    }

    public class CoPurchaserException extends Exception {}

    private static void applyAddresses(Account added, Case parent) {
        added.BillingStreet      = parent.Co_Purchaser_Permanent_Address__Street__s;
        added.BillingCity        = parent.Co_Purchaser_Permanent_Address__City__s;
        added.BillingPostalCode  = parent.Co_Purchaser_Permanent_Address__PostalCode__s;
        added.BillingStateCode   = parent.Co_Purchaser_Permanent_Address__StateCode__s;
        added.BillingCountryCode = parent.Co_Purchaser_Permanent_Address__CountryCode__s;
        added.ShippingStreet      = parent.Co_Purchaser_Communication_Address__Street__s;
        added.ShippingCity        = parent.Co_Purchaser_Communication_Address__City__s;
        added.ShippingPostalCode  = parent.Co_Purchaser_Communication_Address__PostalCode__s;
        added.ShippingStateCode   = parent.Co_Purchaser_Communication_Address__StateCode__s;
        added.ShippingCountryCode = parent.Co_Purchaser_Communication_Address__CountryCode__s;
    }

    // ====================================================================================
    // HELPERS
    // ====================================================================================
    /** Set while the flow closes tasks itself, so a rule meant for people does not block it. */
    @TestVisible
    private static Boolean systemIsClosingTasks = false;

    @TestVisible
    private static Boolean customerServiceOverrideForTest = null;

    private static Boolean runningUserIsCustomerService() {
        if (customerServiceOverrideForTest != null) {
            return customerServiceOverrideForTest;
        }
        List<User> me = [
            SELECT Profile.Name, Profile.PermissionsModifyAllData, UserRole.Name
            FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1
        ];
        if (me.isEmpty()) {
            return false;
        }
        // An administrator has to be able to unstick a ticket; locking them out would make the flow
        // unsupportable the first time a task landed on somebody who had left.
        return me[0].Profile.PermissionsModifyAllData == true
            || (me[0].Profile.Name != null && me[0].Profile.Name.equalsIgnoreCase(CS_PROFILE))
            || (me[0].UserRole != null && me[0].UserRole.Name == ROLE_CS);
    }

    /** True when this save is the one that closes the task. */
    private static Boolean closing(Task now, Task before) {
        Boolean wasOpen = before.Status != 'Closed' && before.Status != 'Completed';
        Boolean isShut = now.Status == 'Closed' || now.Status == 'Completed';
        return wasOpen && isShut;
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

    /**
     * Who the ticket's work belongs to: the Customer Service officer looking after that sale
     * (ACP 01.4), then the first holder of the Executive Customer Service role, then whoever owns
     * the case. A queue never takes a task, so an owner that is a queue falls through.
     */
    private static Id csOfficerFor(Case record, Map<Id, Opportunity> bookings, Id fallbackCs) {
        Opportunity booking = record.Opportunity__c == null ? null : bookings.get(record.Opportunity__c);
        if (booking != null && booking.CS_Member__c != null) {
            return booking.CS_Member__c;
        }
        if (fallbackCs != null) {
            return fallbackCs;
        }
        if (record.OwnerId != null && !String.valueOf(record.OwnerId).startsWith('00G')) {
            return record.OwnerId;
        }
        return UserInfo.getUserId();
    }

    /** Which document folders on each case actually hold a file. */
    private static Map<Id, Set<String>> filledFoldersOf(Set<Id> caseIds) {
        Map<Id, Set<String>> filled = new Map<Id, Set<String>>();
        for (Id caseId : caseIds) {
            filled.put(caseId, new Set<String>());
        }
        for (Sub_Document__c file : [
            SELECT Document__r.Case__c, Document__r.Name FROM Sub_Document__c
            WHERE Document__r.Case__c IN :caseIds WITH SYSTEM_MODE
        ]) {
            filled.get(file.Document__r.Case__c).add(file.Document__r.Name);
        }
        return filled;
    }

    public static String coPurchaserName(Case record) {
        List<String> parts = new List<String>();
        for (String part : new List<String>{
            record.Co_Purchaser_First_Name__c, record.Co_Purchaser_Last_Name__c
        }) {
            if (String.isNotBlank(part)) {
                parts.add(part.trim());
            }
        }
        return parts.isEmpty() ? 'the co-purchaser' : String.join(parts, ' ');
    }

    private static String bookingLabel(Case record) {
        if (record.Unit__r != null && String.isNotBlank(record.Unit__r.Unit_Name_Code__c)) {
            return 'unit ' + record.Unit__r.Unit_Name_Code__c;
        }
        if (record.Opportunity__r != null && String.isNotBlank(record.Opportunity__r.Name)) {
            return record.Opportunity__r.Name;
        }
        return 'the booking';
    }

    /**
     * The two confirmed-addendum emails (BRD ACP 05.2): one to the existing purchaser, one to the
     * person being added.
     *
     * Both are the branded John Keells templates, filled here rather than by Salesforce merge
     * fields: a classic template cannot reach a record through another, and at this point the
     * co-purchaser has no Contact at all - that is created at signing - so there is no target
     * object for Salesforce to merge against.
     *
     * Neither carries an attachment. The confirmed addendum lives in the ticket's SharePoint
     * folder, which a customer cannot open, so the emails say a copy comes at signing rather than
     * pointing at something the reader cannot reach.
     *
     * Public so the exact messages can be previewed without closing a task.
     */
    public static List<Messaging.SingleEmailMessage> addendumEmails(Case record) {
        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();

        List<String> toExistingOwner = addressesOf(new List<String>{
            record.Email__c, record.ContactEmail });
        List<String> toNewOwner = addressesOf(new List<String>{ record.Co_Purchaser_Email__c });
        if (toExistingOwner.isEmpty() && toNewOwner.isEmpty()) {
            return emails;
        }

        Map<String, String> values = new Map<String, String>{
            '[[Existing Purchaser]]' => existingPurchaserName(record),
            '[[Co-purchaser]]'       => coPurchaserName(record),
            '[[Unit]]'               => unitLabel(record),
            '[[Project]]'            => projectLabel(record),
            '[[Ticket]]'             => record.CaseNumber,
            // The confirmed addendum goes attached when Legal generated it on the Next Action screen
            '[[Copy]]'               => CaseClmDocuments.hasAttachment(record.Id)
                ? 'The confirmed addendum is attached to this email, so you can read it before then.'
                : 'If you would like to read it before then, reply to this email and we will send it to you.',
            '[[Copy Attached]]'      => CaseClmDocuments.hasAttachment(record.Id)
                ? 'The confirmed addendum is attached to this email, so you can read it before then.'
                : ''
        };
        Map<String, EmailTemplate> templates = brandedTemplates();
        Id sender = senderId();

        if (!toExistingOwner.isEmpty()) {
            emails.add(oneEmail(templates.get(TEMPLATE_EXISTING_OWNER), toExistingOwner, values,
                sender, 'A joint owner is being added to ' + values.get('[[Unit]]')));
        }
        if (!toNewOwner.isEmpty()) {
            emails.add(oneEmail(templates.get(TEMPLATE_NEW_OWNER), toNewOwner, values,
                sender, 'You are being added as a joint owner of ' + values.get('[[Unit]]')));
        }
        Messaging.EmailFileAttachment confirmed = CaseClmDocuments.attachmentFor(record.Id);
        if (confirmed != null) {
            for (Messaging.SingleEmailMessage mail : emails) {
                mail.setFileAttachments(new List<Messaging.EmailFileAttachment>{ confirmed });
            }
        }
        return emails;
    }

    /**
     * One message from a branded template. Where the template is missing - somebody deleted it, or
     * it was never deployed to this org - a plain message goes instead: the parties being told late
     * and plainly beats their not being told at all.
     */
    private static Messaging.SingleEmailMessage oneEmail(EmailTemplate template,
            List<String> to, Map<String, String> values, Id sender, String fallbackSubject) {
        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(to);
        mail.setSaveAsActivity(false);
        if (sender != null) {
            mail.setOrgWideEmailAddressId(sender);
        }
        if (template == null) {
            mail.setSubject(fallbackSubject);
            mail.setPlainTextBody(
                'Dear Customer,\n\n'
                + 'The addendum adding ' + values.get('[[Co-purchaser]]') + ' as a joint owner of '
                + values.get('[[Unit]]') + ' has been confirmed by our Legal Department.\n\n'
                + 'Our Customer Service team will contact you to arrange signing.\n\n'
                + 'Thanks,\nJohn Keells Properties');
            return mail;
        }
        mail.setSubject(PartnerEmailSender.fill(template.Subject, values));
        mail.setHtmlBody(PartnerEmailSender.fillHtml(template.HtmlValue, values));
        mail.setPlainTextBody(PartnerEmailSender.fill(template.Body, values));
        return mail;
    }

    private static Map<String, EmailTemplate> brandedTemplates() {
        Map<String, EmailTemplate> byName = new Map<String, EmailTemplate>();
        for (EmailTemplate template : [
            SELECT DeveloperName, Subject, HtmlValue, Body FROM EmailTemplate
            WHERE DeveloperName IN (:TEMPLATE_EXISTING_OWNER, :TEMPLATE_NEW_OWNER)
            WITH SYSTEM_MODE
        ]) {
            byName.put(template.DeveloperName, template);
        }
        return byName;
    }

    /** The addresses that are really there, each only once. */
    private static List<String> addressesOf(List<String> given) {
        Set<String> kept = new Set<String>();
        for (String address : given) {
            if (String.isNotBlank(address)) {
                kept.add(address.trim());
            }
        }
        return new List<String>(kept);
    }

    private static String existingPurchaserName(Case record) {
        if (String.isNotBlank(record.Name__c)) {
            return record.Name__c;
        }
        return record.Account != null && String.isNotBlank(record.Account.Name)
            ? record.Account.Name : 'Customer';
    }

    private static String unitLabel(Case record) {
        if (record.Unit__r != null && String.isNotBlank(record.Unit__r.Unit_Name_Code__c)) {
            return record.Unit__r.Unit_Name_Code__c;
        }
        return record.Opportunity__r != null && String.isNotBlank(record.Opportunity__r.Name)
            ? record.Opportunity__r.Name : 'your property';
    }

    private static String projectLabel(Case record) {
        if (record.Project__r != null && String.isNotBlank(record.Project__r.Name)) {
            return record.Project__r.Name;
        }
        return record.Opportunity__r != null && String.isNotBlank(record.Opportunity__r.Name)
            ? record.Opportunity__r.Name : '-';
    }

    // The org-wide "JKP Support" address. Without it the mail goes out as whoever closed the task,
    // and Gmail refuses an unsigned personal address outright.
    private static Id senderId() {
        List<OrgWideEmailAddress> senders = [
            SELECT Id FROM OrgWideEmailAddress WHERE DisplayName = :SENDER_NAME WITH SYSTEM_MODE LIMIT 1
        ];
        return senders.isEmpty() ? null : senders[0].Id;
    }

    private static String digitsOf(String phone) {
        return phone == null ? '' : phone.replaceAll('[^0-9]', '');
    }

    private static Boolean sameText(String left, String right) {
        return (left == null ? '' : left.trim().toLowerCase())
            == (right == null ? '' : right.trim().toLowerCase());
    }

    /**
     * Everything the co-purchaser's details must carry before the step can be finished.
     *
     * All of it is required (asked for on 13 November), which is why this is one list in one place
     * rather than a test on each screen: the Next Action screen marks the same fields and the save
     * refuses the same blanks, so a task closed from the Status picklist is held to the standard
     * the screen would have held it to.
     */
    public static List<String> whatIsStillBlank(Case record) {
        List<String> blanks = new List<String>();
        if (String.isBlank(record.Co_Purchaser_Salutation__c)) { blanks.add('the Co-purchaser Title'); }
        if (String.isBlank(record.Co_Purchaser_First_Name__c)) { blanks.add('the First Name'); }
        if (String.isBlank(record.Co_Purchaser_Last_Name__c))  { blanks.add('the Last Name'); }
        if (String.isBlank(record.Co_Purchaser_Phone__c))      { blanks.add('the Phone No'); }
        if (String.isBlank(record.Co_Purchaser_Email__c))      { blanks.add('the Email'); }
        if (String.isBlank(record.Co_Purchaser_NIC__c))        { blanks.add('the NIC'); }

        blanks.addAll(addressBlanks('Permanent Address',
            record.Co_Purchaser_Permanent_Address__Street__s,
            record.Co_Purchaser_Permanent_Address__City__s,
            record.Co_Purchaser_Permanent_Address__CountryCode__s,
            record.Co_Purchaser_Permanent_Address__StateCode__s,
            record.Co_Purchaser_Permanent_Address__PostalCode__s));

        // While "same as permanent" is ticked the communication address is a copy kept by
        // mirrorCommunicationAddress, so there is nothing of its own to ask for.
        if (record.Co_Purchaser_Same_Address__c != true) {
            blanks.addAll(addressBlanks('Communication Address',
                record.Co_Purchaser_Communication_Address__Street__s,
                record.Co_Purchaser_Communication_Address__City__s,
                record.Co_Purchaser_Communication_Address__CountryCode__s,
                record.Co_Purchaser_Communication_Address__StateCode__s,
                record.Co_Purchaser_Communication_Address__PostalCode__s));
        }
        return blanks;
    }

    private static List<String> addressBlanks(String which, String street, String city,
            String countryCode, String stateCode, String postalCode) {
        List<String> blanks = new List<String>();
        if (String.isBlank(street))     { blanks.add(which + ' Street'); }
        if (String.isBlank(city))       { blanks.add(which + ' City'); }
        if (String.isBlank(countryCode)) {
            blanks.add(which + ' Country');
        } else if (String.isBlank(stateCode) && countriesWithDistricts().contains(countryCode)) {
            // Only where the country HAS districts. 55 of the 242 countries in this org's list
            // have none at all - Gibraltar and Nepal among them - and demanding one of those
            // would make the form impossible to finish.
            blanks.add(which + ' State / District');
        }
        if (String.isBlank(postalCode)) { blanks.add(which + ' Pin Code'); }
        return blanks;
    }

    /**
     * The country codes that actually offer a state or district.
     *
     * Apex describe does not expose the dependency, but serialising the state picklist does: each
     * entry carries a validFor bitmap whose bit positions are the positions of the country list.
     * One pass answers for every country, and the answer is held for the transaction because it
     * costs a serialize of 4,661 entries.
     */
    @TestVisible
    private static Set<String> countriesWithDistricts() {
        if (districtCountries != null) {
            return districtCountries;
        }
        districtCountries = new Set<String>();
        List<Schema.PicklistEntry> countries =
            Case.Co_Purchaser_Permanent_Address__CountryCode__s.getDescribe().getPicklistValues();
        List<Object> districts = (List<Object>) JSON.deserializeUntyped(JSON.serialize(
            Case.Co_Purchaser_Permanent_Address__StateCode__s.getDescribe().getPicklistValues()));
        Set<Integer> positions = new Set<Integer>();
        for (Object raw : districts) {
            String encoded = (String) ((Map<String, Object>) raw).get('validFor');
            if (String.isBlank(encoded)) {
                continue;
            }
            String bits = EncodingUtil.convertToHex(EncodingUtil.base64Decode(encoded)).toLowerCase();
            for (Integer pos = 0; pos < countries.size(); pos++) {
                if (positions.contains(pos)) {
                    continue;
                }
                Integer byteIndex = pos / 8;
                if (bits.length() < (byteIndex + 1) * 2) {
                    continue;
                }
                Integer theByte = HEX_DIGITS.get(bits.substring(byteIndex * 2, byteIndex * 2 + 1)) * 16
                                + HEX_DIGITS.get(bits.substring(byteIndex * 2 + 1, byteIndex * 2 + 2));
                if ((theByte & (128 >> Math.mod(pos, 8))) != 0) {
                    positions.add(pos);
                }
            }
        }
        for (Integer pos : positions) {
            districtCountries.add(countries[pos].getValue());
        }
        return districtCountries;
    }

    private static Set<String> districtCountries;

    private static final Map<String, Integer> HEX_DIGITS = new Map<String, Integer>{
        '0' => 0, '1' => 1, '2' => 2, '3' => 3, '4' => 4, '5' => 5, '6' => 6, '7' => 7,
        '8' => 8, '9' => 9, 'a' => 10, 'b' => 11, 'c' => 12, 'd' => 13, 'e' => 14, 'f' => 15
    };

    // "a, b and c" - so a list of several blanks does not read like a machine wrote it
    private static String andList(List<String> items) {
        if (items.size() < 2) {
            return items.isEmpty() ? '' : items[0];
        }
        List<String> head = new List<String>(items);
        String last = head.remove(head.size() - 1);
        return String.join(head, ', ') + ' and ' + last;
    }

    private static List<Document_Category__c> orEmpty(List<Document_Category__c> given) {
        return given == null ? new List<Document_Category__c>() : given;
    }
}