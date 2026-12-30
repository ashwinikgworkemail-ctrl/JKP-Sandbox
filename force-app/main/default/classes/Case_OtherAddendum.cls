/**
 * The Addendum lane for every change that is NOT adding a co-purchaser (BRD OAD 01 - OAD 07):
 * adding or removing a car park, a unit customisation, removing a co-purchaser, a rectification
 * and any other price change.
 *
 * Six sub types, ONE flow. The three tasks are the same whichever change is being made - what
 * differs is the DETAIL the ticket has to carry and the PAPERS it has to collect, and both of those
 * are configuration rather than code: the checklist comes from the Document Master of that sub
 * type, and the detail is a handful of fields the screen shows or hides.
 *
 *   1. Verify & Upload Addendum Documents  (CS)     - the change and its papers, then Compliance is told
 *   2. Confirm Addendum Draft              (Legal)  - closing it emails the addendum to the customer
 *   3. Sign the Addendum                   (CS)     - closing it hands over to Finance and closes the ticket
 *
 * The deliberate difference from the other two lanes: there is NO SAP push (OAD 07.4). The approved
 * flow carries the note "this is not being integrated to SAP", so Finance is told to act by hand.
 */
public without sharing class Case_OtherAddendum {

    public static final String TASK_VERIFY_DOCS = 'Verify & Upload Addendum Documents';
    public static final String TASK_CONFIRM     = 'Confirm Addendum Draft';
    public static final String TASK_SIGNING     = 'Sign the Addendum';

    @TestVisible
    private static final String DOC_CONFIRMED = 'Confirmed Addendum';
    @TestVisible
    private static final String DOC_SIGNED    = 'Signed Addendum';

    public static final String CASE_TYPE = 'Addendum';

    /** The six changes this lane covers. Adding a co-purchaser has a lane of its own. */
    public static final Set<String> SUB_TYPES = new Set<String>{
        'adding car park', 'removing car park', 'unit customization',
        'removing co-purchaser', 'rectification', 'other price change'
    };
    /** The ones that move money, and so need an amount and its approval (BRD OAD 01.5, 04.3). */
    public static final Set<String> PRICE_AFFECTING = new Set<String>{
        'adding car park', 'removing car park', 'unit customization', 'other price change'
    };
    private static final Set<String> CAR_PARK = new Set<String>{
        'adding car park', 'removing car park'
    };
    private static final String REMOVES_A_PARTY = 'removing co-purchaser';

    private static final String ROLE_CS         = 'Executive Customer Service';
    private static final String ROLE_LEGAL      = 'Head - Legal';
    private static final String ROLE_COMPLIANCE = 'Head - Compliance';
    private static final String ROLE_FINANCE    = 'Senior Accountant Financial Accounting';
    private static final String CS_PROFILE      = 'JKP - Customer Service';
    private static final String SENDER_NAME     = 'JKP Support';
    private static final String TEMPLATE        = 'Addendum_Change_Confirmed';

    private static Set<Id> startedCaseIds = new Set<Id>();

    // ====================================================================================
    // WHICH CASES THIS LANE OWNS
    // ====================================================================================
    public static Boolean isOtherAddendum(String caseType, String subType) {
        return String.isNotBlank(caseType) && caseType.equalsIgnoreCase(CASE_TYPE)
            && String.isNotBlank(subType) && SUB_TYPES.contains(subType.toLowerCase().trim());
    }

    public static Boolean isOtherAddendum(Case record) {
        return record != null && isOtherAddendum(record.Type, record.Sub_Type__c);
    }

    private static String subTypeOf(Case record) {
        return record.Sub_Type__c == null ? '' : record.Sub_Type__c.toLowerCase().trim();
    }

    public static Boolean changesThePrice(Case record) {
        return PRICE_AFFECTING.contains(subTypeOf(record));
    }

    private static Boolean isAboutCarParks(Case record) {
        return CAR_PARK.contains(subTypeOf(record));
    }

    private static Boolean removesAParty(Case record) {
        return REMOVES_A_PARTY.equals(subTypeOf(record));
    }

    // ====================================================================================
    // 1. THE TICKET'S FIRST TASK AND ITS DOCUMENT FOLDERS (OAD 01, OAD 02)
    // ====================================================================================
    public static void handleCaseTyped(List<Case> newCases, Map<Id, Case> oldMap) {
        List<Case> starting = new List<Case>();
        for (Case record : newCases) {
            if (!isOtherAddendum(record) || record.Id == null) {
                continue;
            }
            Case before = oldMap == null ? null : oldMap.get(record.Id);
            // A ticket that moves from one of these sub types to ANOTHER is still the same ticket
            // on the same step, so only a ticket arriving in this lane starts it.
            if (before == null || !isOtherAddendum(before)) {
                starting.add(record);
            }
        }
        if (starting.isEmpty()) {
            return;
        }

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
            toRaise.add(new Task(
                Subject      = TASK_VERIFY_DOCS,
                Status       = 'Not Started',
                Priority     = 'Medium',
                ActivityDate = Date.today().addDays(3),
                WhatId       = record.Id,
                OwnerId      = csOfficerFor(record, bookings, fallbackCs),
                Description  = 'Addendum: ' + record.Sub_Type__c + '\n\n'
                    + 'Record what the customer has asked for in Change Being Made, then upload '
                    + 'clear scanned copies of the documents this change needs. The folders on the '
                    + 'ticket are the checklist - everything marked Required must hold a file '
                    + 'before this task can be closed.\n\n'
                    + 'Use Next Action on this task: one screen takes the detail and the documents '
                    + 'together.'
            ));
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
            System.debug(LoggingLevel.ERROR,
                'Addendum document folders were not queued: ' + couldNotQueue.getMessage());
        }
    }

    // ====================================================================================
    // 2. REFUSING A CLOSURE THE FLOW IS NOT READY FOR
    // ====================================================================================
    /**
     *   OAD 02.5  the verification task needs the change, its detail and every mandatory paper
     *   OAD 04.3  a price-affecting addendum needs the revised amount AND its approval before Legal
     *   OAD 04.4  Legal cannot close without the confirmed addendum attached
     *   OAD 06.3  only Customer Service closes the signing task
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
            SELECT Id, Type, Sub_Type__c, Opportunity__c, Addendum_Change_Summary__c,
                   Amount_Before_Addendum__c, Amount_After_Addendum__c,
                   Revised_Amount_Approved_By__c, Revised_Amount_Approved_On__c,
                   Car_Park_Count__c, Applicant_To_Remove__c,
                   Applicant_To_Remove__r.IsPrimary__c, Applicant_To_Remove__r.Opportunity__c,
                   Signing_Date__c, Upload_Date__c
            FROM Case WHERE Id IN :caseIds WITH SYSTEM_MODE
        ]);
        List<Case> mine = new List<Case>();
        for (Case record : cases.values()) {
            if (isOtherAddendum(record)) {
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
                    List<String> todo = new List<String>();
                    List<String> blanks = whatIsStillBlank(record);
                    if (!blanks.isEmpty()) {
                        todo.add('fill in ' + andList(blanks) + ' on the ticket');
                    }
                    List<String> missing = new List<String>();
                    for (Document_Category__c category : orEmpty(checklists.get(record.Id))) {
                        if (category.Mandatory__c == true && !hasFile.contains(category.Name)) {
                            missing.add(category.Name);
                        }
                    }
                    if (!missing.isEmpty()) {
                        todo.add('upload every required document. Still missing: '
                            + String.join(missing, ', '));
                    }
                    if (!todo.isEmpty()) {
                        closingTask.addError('Before closing this task, ' + String.join(todo, '; and ')
                            + '. Next Action on this task does both in one screen.');
                    }

                } else if (closingTask.Subject == TASK_CONFIRM) {
                    List<String> problems = new List<String>();
                    if (!hasFile.contains(DOC_CONFIRMED)) {
                        problems.add('attach the confirmed addendum to the ' + DOC_CONFIRMED
                            + ' folder. The version you close here is the version sent to the customer');
                    }
                    // OAD 04.3: a price change cannot be drafted on an amount nobody approved.
                    if (changesThePrice(record)) {
                        if (record.Revised_Amount_Approved_By__c == null
                                || record.Revised_Amount_Approved_On__c == null) {
                            problems.add('record who approved the revised amount and when - this '
                                + 'addendum changes the price, and Legal cannot confirm one that '
                                + 'has not been approved');
                        }
                    }
                    if (!problems.isEmpty()) {
                        closingTask.addError('Before closing this task, ' + String.join(problems, '; and ') + '.');
                    }

                } else if (closingTask.Subject == TASK_SIGNING) {
                    if (!systemIsClosingTasks && !closerIsCs
                            && closingTask.OwnerId != UserInfo.getUserId()) {
                        closingTask.addError('Only Customer Service can close the signing task. If '
                            + 'you are standing in for CS, have the task reassigned to you first.');
                        continue;
                    }
                    List<String> problems = new List<String>();
                    if (!hasFile.contains(DOC_SIGNED)) {
                        problems.add('upload the signed addendum into the ' + DOC_SIGNED + ' folder');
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

    /**
     * What the ticket must carry before the change can be verified. The common part is the same
     * for all six; the rest follows the sub type, which is the only place they really differ.
     */
    public static List<String> whatIsStillBlank(Case record) {
        List<String> blanks = new List<String>();
        if (String.isBlank(record.Addendum_Change_Summary__c)) {
            blanks.add('Change Being Made');
        }
        if (changesThePrice(record)) {
            if (record.Amount_After_Addendum__c == null) {
                blanks.add('Amount After Change');
            }
            if (record.Amount_Before_Addendum__c == null) {
                blanks.add('Amount Before Change');
            }
        }
        if (isAboutCarParks(record)
                && (record.Car_Park_Count__c == null || record.Car_Park_Count__c <= 0)) {
            blanks.add('Number of Car Parks');
        }
        if (removesAParty(record)) {
            if (record.Applicant_To_Remove__c == null) {
                blanks.add('Co-purchaser Being Removed');
            } else if (record.Applicant_To_Remove__r != null
                    && record.Applicant_To_Remove__r.IsPrimary__c == true) {
                // The primary owner is the purchaser. Taking them off would leave the booking with
                // nobody holding it, which is a Deed of Assignment, not an addendum.
                blanks.add('a joint owner who is NOT the primary owner - the primary owner cannot '
                    + 'be removed by an addendum');
            } else if (record.Applicant_To_Remove__r != null && record.Opportunity__c != null
                    && record.Applicant_To_Remove__r.Opportunity__c != record.Opportunity__c) {
                blanks.add('a joint owner who is actually on this ticket\'s booking');
            }
        }
        return blanks;
    }

    // ====================================================================================
    // 3. THE TASK CHAIN (OAD 03 - OAD 07)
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
            SELECT Id, CaseNumber, Type, Sub_Type__c, Status, OwnerId, ContactEmail, Email__c,
                   Name__c, AccountId, Account.Name, Account.Email__c, Opportunity__c, Opportunity__r.Name,
                   Opportunity__r.CS_Member__c, Unit__r.Unit_Name_Code__c, Project__r.Name,
                   Addendum_Change_Summary__c, Amount_Before_Addendum__c, Amount_After_Addendum__c,
                   Car_Park_Count__c, Applicant_To_Remove__c,
                   Applicant_To_Remove__r.Account__c, Applicant_To_Remove__r.Contact__c,
                   Applicant_To_Remove__r.Account__r.Name, Applicant_To_Remove__r.IsPrimary__c
            FROM Case WHERE Id IN :parentCaseIds WITH SYSTEM_MODE
        ]);

        Id fallbackCs = null, legalUserId = null, complianceUserId = null;
        Boolean rolesResolved = false;

        List<Task> nextTasks = new List<Task>();
        List<Case> toClose   = new List<Case>();
        List<Case> toStamp   = new List<Case>();
        List<Messaging.SingleEmailMessage> toSend = new List<Messaging.SingleEmailMessage>();
        List<Case> documentFor = new List<Case>();
        List<Id> issuedForCase = new List<Id>();
        Map<Id, Id> officerForCase = new Map<Id, Id>();

        for (Task now : updatedTasks) {
            Task before = oldMap == null ? null : oldMap.get(now.Id);
            if (before == null || !closing(now, before)) {
                continue;
            }
            Case parent = cases.get(now.WhatId);
            if (parent == null || !isOtherAddendum(parent)) {
                continue;
            }
            if (!rolesResolved) {
                fallbackCs       = Case_DeedOfAssignment.getUserByRole(ROLE_CS);
                legalUserId      = Case_DeedOfAssignment.getUserByRole(ROLE_LEGAL);
                complianceUserId = Case_DeedOfAssignment.getUserByRole(ROLE_COMPLIANCE);
                rolesResolved = true;
            }
            Id csOfficer = parent.Opportunity__r != null && parent.Opportunity__r.CS_Member__c != null
                ? parent.Opportunity__r.CS_Member__c
                : (fallbackCs != null ? fallbackCs : parent.OwnerId);

            // ---------------------------------------------------------------- OAD 03 + OAD 04
            if (now.Subject == TASK_VERIFY_DOCS) {
                if (complianceUserId != null) {
                    Case_DeedOfAssignment.sendBellNotification(
                        'Addendum documents verified - please review',
                        'Case ' + parent.CaseNumber + ' (' + parent.Sub_Type__c + ') on '
                            + bookingLabel(parent) + ': ' + changeLine(parent)
                            + ' Review the uploaded documents and record what you find in '
                            + 'Compliance Outcome. Legal is working in parallel and does not wait '
                            + 'for you.',
                        parent.Id, complianceUserId);
                }
                toStamp.add(new Case(Id = parent.Id, Compliance_Outcome__c = 'Pending Review'));

                nextTasks.add(new Task(
                    Subject      = TASK_CONFIRM,
                    Status       = 'Not Started',
                    Priority     = 'High',
                    ActivityDate = Date.today().addDays(2),
                    WhatId       = parent.Id,
                    OwnerId      = legalUserId != null ? legalUserId : parent.OwnerId,
                    Description  = 'Addendum: ' + parent.Sub_Type__c + ' on ' + bookingLabel(parent)
                        + '.\n\n' + changeLine(parent) + '\n\n'
                        + 'Draft the addendum from the customer, the unit, the original SPA and the '
                        + 'change above. Attach the confirmed version to the ' + DOC_CONFIRMED
                        + ' folder - the task cannot be closed without it, and closing it emails '
                        + 'that version to the customer.'
                        + (changesThePrice(parent)
                            ? '\n\nThis addendum changes the price, so the revised amount and its '
                              + 'approval must be on the ticket before you can close this task.'
                            : '')
                ));
            }
            // ---------------------------------------------------------------- OAD 05 + OAD 06
            else if (now.Subject == TASK_CONFIRM) {
                Boolean generated = CaseClmDocuments.hasAttachment(parent.Id);
                Messaging.SingleEmailMessage issued = generated ? null : addendumEmail(parent);
                if (generated) {
                    // Legal confirmed with the generated addendum: it goes with the team's document
                    // email (sendTheDocument) in place of the notice
                    documentFor.add(parent);
                    officerForCase.put(parent.Id, csOfficer);
                } else if (issued != null) {
                    toSend.add(issued);
                    issuedForCase.add(parent.Id);
                    officerForCase.put(parent.Id, csOfficer);
                } else {
                    CaseClmDocuments.noteRefusal(parent.Id, 'there is no email address for the customer');
                    Case_DeedOfAssignment.sendBellNotification('Addendum could not be emailed',
                        'Case ' + parent.CaseNumber + ' has no email address for the customer, so '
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
                        + 'Arrange signing, then upload the signed copy into the ' + DOC_SIGNED
                        + ' folder and set the Signing Date and Upload Date.\n\n'
                        + 'Closing this task hands the change to Finance and closes the ticket.'
                ));
            }
            // ---------------------------------------------------------------- OAD 06.4, 07
            else if (now.Subject == TASK_SIGNING) {
                Case stamp = new Case(Id = parent.Id, Finance_Notified_On__c = System.now());

                // "Removing co-purchaser" is the reverse of the co-purchaser addendum (OAD 01.6):
                // the joint owner comes OFF the booking. Who it was is kept on the ticket first -
                // the applicant row goes, so without this the record of the removal goes with it.
                if (removesAParty(parent) && parent.Applicant_To_Remove__c != null
                        && parent.Applicant_To_Remove__r != null
                        && parent.Applicant_To_Remove__r.IsPrimary__c != true) {
                    stamp.Co_Purchaser_Account__c = parent.Applicant_To_Remove__r.Account__c;
                    stamp.Co_Purchaser_Contact__c = parent.Applicant_To_Remove__r.Contact__c;
                    try {
                        Database.delete(new Applicant__c(Id = parent.Applicant_To_Remove__c),
                                        AccessLevel.SYSTEM_MODE);
                    } catch (Exception couldNotRemove) {
                        Case_DeedOfAssignment.sendBellNotification('Joint owner was not removed',
                            'Case ' + parent.CaseNumber + ': the addendum is signed but '
                                + removedName(parent) + ' could not be taken off the booking ('
                                + couldNotRemove.getMessage() + '). Please remove them by hand.',
                            parent.Id, now.OwnerId);
                    }
                }
                toStamp.add(stamp);

                // OAD 07: Finance acts BY HAND. This lane is deliberately not integrated to SAP.
                Id financeUserId = Case_DeedOfAssignment.getUserByRole(ROLE_FINANCE);
                if (financeUserId != null) {
                    Case_DeedOfAssignment.sendBellNotification(
                        'Addendum signed - please carry out the necessary actions',
                        financeLine(parent), parent.Id, financeUserId);
                } else {
                    Case_DeedOfAssignment.sendBellNotification('Finance was not told',
                        'Case ' + parent.CaseNumber + ' is signed but nobody holds the '
                            + ROLE_FINANCE + ' role, so Finance has not been told to act. Please '
                            + 'tell them by hand.', parent.Id, csOfficer);
                }
                toClose.add(new Case(Id = parent.Id, Status = 'Closed'));
            }
        }

        sendTheAddendum(toSend, issuedForCase, officerForCase, toStamp);
        sendTheDocument(documentFor, officerForCase, toStamp);

        if (!nextTasks.isEmpty()) {
            Database.insert(nextTasks, AccessLevel.SYSTEM_MODE);
            for (Task raised : nextTasks) {
                Case_DeedOfAssignment.sendBellNotification('New Task Created',
                    'You have been assigned: ' + raised.Subject, raised.WhatId, raised.OwnerId);
            }
        }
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

    // ====================================================================================
    // THE CUSTOMER EMAIL (OAD 05)
    // ====================================================================================
    /**
     * The confirmed addendum, to the customer. One recipient, unlike the co-purchaser lane: this
     * change is between John Keells Properties and the person who already holds the booking.
     *
     * Public so the exact message can be previewed without closing a task.
     */
    public static Messaging.SingleEmailMessage addendumEmail(Case record) {
        Set<String> recipients = recipientsOf(record);
        if (recipients.isEmpty()) {
            return null;
        }
        Map<String, String> values = new Map<String, String>{
            '[[Customer]]'       => customerName(record),
            '[[Addendum Type]]'  => record.Sub_Type__c == null ? 'addendum' : record.Sub_Type__c,
            '[[Change]]'         => String.isBlank(record.Addendum_Change_Summary__c)
                                        ? 'the change you asked for'
                                        : record.Addendum_Change_Summary__c,
            '[[Unit]]'           => unitLabel(record),
            '[[Project]]'        => projectLabel(record),
            '[[Ticket]]'         => record.CaseNumber,
            // The confirmed addendum goes attached when Legal generated it on the Next Action screen
            '[[Copy]]'           => CaseClmDocuments.hasAttachment(record.Id)
                ? 'The confirmed addendum is attached to this email, so you can read it before then.'
                : 'If you would like to read it before then, reply to this email and we will send it to you.'
        };

        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(new List<String>(recipients));
        mail.setSaveAsActivity(false);
        Messaging.EmailFileAttachment confirmed = CaseClmDocuments.attachmentFor(record.Id);
        if (confirmed != null) {
            mail.setFileAttachments(new List<Messaging.EmailFileAttachment>{ confirmed });
        }
        Id sender = senderId();
        if (sender != null) {
            mail.setOrgWideEmailAddressId(sender);
        }
        List<EmailTemplate> templates = [
            SELECT Subject, HtmlValue, Body FROM EmailTemplate
            WHERE DeveloperName = :TEMPLATE WITH SYSTEM_MODE LIMIT 1
        ];
        if (templates.isEmpty()) {
            // Better plainly and late than not at all
            mail.setSubject('Your addendum for ' + values.get('[[Unit]]') + ' has been confirmed');
            mail.setPlainTextBody('Dear ' + values.get('[[Customer]]') + ',\n\n'
                + 'The addendum for ' + values.get('[[Addendum Type]]') + ' on '
                + values.get('[[Unit]]') + ' has been confirmed by our Legal Department.\n\n'
                + 'Our Customer Service team will be in touch to arrange signing.\n\n'
                + 'Thanks,\nJohn Keells Properties');
            return mail;
        }
        mail.setSubject(PartnerEmailSender.fill(templates[0].Subject, values));
        mail.setHtmlBody(PartnerEmailSender.fillHtml(templates[0].HtmlValue, values));
        mail.setPlainTextBody(PartnerEmailSender.fill(templates[0].Body, values));
        return mail;
    }

    /**
     * Who the confirmed addendum goes to: the case's own email, else its contact's, else the booking
     * customer's account. Only the Deed of Assignment and co-purchaser lanes copy the customer's
     * details onto the case, so on every other sub type the first two are blank unless someone
     * picked a contact - and the confirmed addendum went to nobody while the screen said it had
     * been emailed.
     */
    private static Set<String> recipientsOf(Case record) {
        Set<String> recipients = new Set<String>();
        String fallback = String.isBlank(record.Email__c) && String.isBlank(record.ContactEmail)
            ? record.Account?.Email__c : null;
        for (String address : new List<String>{ record.Email__c, record.ContactEmail, fallback }) {
            if (String.isNotBlank(address)) {
                recipients.add(address.trim());
            }
        }
        return recipients;
    }

    /**
     * OAD 05.2 when Legal confirmed with the generated addendum: the team's document email
     * (CaseClmDocuments.sendDocument) to the same people as the notice. The ticket is stamped with
     * whoever it reached; a miss is noted, so Legal's screen stays open, and Customer Service gets
     * a bell.
     */
    private static void sendTheDocument(List<Case> parents, Map<Id, Id> officerForCase, List<Case> toStamp) {
        for (Case parent : parents) {
            List<CaseClmDocuments.Recipient> to = new List<CaseClmDocuments.Recipient>();
            for (String address : recipientsOf(parent)) {
                to.add(new CaseClmDocuments.Recipient(customerName(parent), address));
            }
            CaseClmDocuments.Sent sent = CaseClmDocuments.sendFiledDocument(
                parent.Id, CaseClmDocuments.KEY_ADDENDUM, parent.Opportunity__c, to);
            if (!sent.reached.isEmpty()) {
                toStamp.add(new Case(Id = parent.Id, Addendum_Issued_On__c = System.now(),
                                     Addendum_Sent_To__c = String.join(sent.reached, ', ').left(255)));
            }
            if (!sent.missed.isEmpty() || sent.reached.isEmpty()) {
                Case_DeedOfAssignment.sendBellNotification('Addendum could not be emailed',
                    'The confirmed addendum was NOT sent'
                        + (sent.missed.isEmpty() ? ' - there is no email address for the customer'
                            : ' to ' + String.join(sent.missed, '; '))
                        + '. Send it by hand and record it on the ticket.',
                    parent.Id, officerForCase.get(parent.Id));
            }
        }
    }

    /** Sends, and believes only what comes back (OAD 05.3). */
    private static void sendTheAddendum(List<Messaging.SingleEmailMessage> toSend,
            List<Id> issuedForCase, Map<Id, Id> officerForCase, List<Case> toStamp) {
        if (toSend.isEmpty()) {
            return;
        }
        List<Messaging.SendEmailResult> results;
        try {
            results = Messaging.sendEmail(toSend, false);
        } catch (Exception refused) {
            for (Id caseId : issuedForCase) {
                CaseClmDocuments.noteRefusal(caseId, refused.getMessage());
                Case_DeedOfAssignment.sendBellNotification('Addendum could not be emailed',
                    'The confirmed addendum was NOT sent: ' + refused.getMessage()
                        + '. Send it by hand and record it on the ticket.',
                    caseId, officerForCase.get(caseId));
            }
            return;
        }
        for (Integer at = 0; at < results.size() && at < issuedForCase.size(); at++) {
            Id caseId = issuedForCase[at];
            String addressed = String.join(toSend[at].getToAddresses(), ', ');
            if (results[at].isSuccess()) {
                toStamp.add(new Case(Id = caseId, Addendum_Issued_On__c = System.now(),
                                     Addendum_Sent_To__c = addressed.left(255)));
                continue;
            }
            List<String> reasons = new List<String>();
            for (Messaging.SendEmailError problem : results[at].getErrors()) {
                reasons.add(problem.getStatusCode() + ': ' + problem.getMessage());
            }
            CaseClmDocuments.noteRefusal(caseId, String.join(reasons, '; '));
            Case_DeedOfAssignment.sendBellNotification('Addendum could not be emailed',
                'The confirmed addendum was NOT sent to ' + addressed + ' - '
                    + String.join(reasons, '; ') + '. Send it by hand and record it on the ticket.',
                caseId, officerForCase.get(caseId));
        }
    }

    // ====================================================================================
    // HELPERS
    // ====================================================================================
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
        return me[0].Profile.PermissionsModifyAllData == true
            || (me[0].Profile.Name != null && me[0].Profile.Name.equalsIgnoreCase(CS_PROFILE))
            || (me[0].UserRole != null && me[0].UserRole.Name == ROLE_CS);
    }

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

    public static String customerName(Case record) {
        if (String.isNotBlank(record.Name__c)) {
            return record.Name__c;
        }
        return record.Account != null && String.isNotBlank(record.Account.Name)
            ? record.Account.Name : 'Customer';
    }

    public static String unitLabel(Case record) {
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
        return '-';
    }

    private static String bookingLabel(Case record) {
        if (record.Unit__r != null && String.isNotBlank(record.Unit__r.Unit_Name_Code__c)) {
            return 'unit ' + record.Unit__r.Unit_Name_Code__c;
        }
        return record.Opportunity__r != null && String.isNotBlank(record.Opportunity__r.Name)
            ? record.Opportunity__r.Name : 'the booking';
    }

    private static String removedName(Case record) {
        return record.Applicant_To_Remove__r != null
            && record.Applicant_To_Remove__r.Account__r != null
            ? record.Applicant_To_Remove__r.Account__r.Name : 'the joint owner';
    }

    private static String changeLine(Case record) {
        return String.isBlank(record.Addendum_Change_Summary__c)
            ? 'No change was recorded on the ticket.'
            : record.Addendum_Change_Summary__c.left(400);
    }

    /** Everything Finance needs to act without chasing CS (OAD 07.3). */
    private static String financeLine(Case record) {
        List<String> parts = new List<String>{
            'Case ' + record.CaseNumber + ' (' + record.Sub_Type__c + ') on ' + bookingLabel(record)
                + ' is signed.',
            changeLine(record)
        };
        if (record.Car_Park_Count__c != null) {
            parts.add('Car parks: ' + record.Car_Park_Count__c + '.');
        }
        if (record.Amount_After_Addendum__c != null) {
            parts.add('Amount changes from '
                + (record.Amount_Before_Addendum__c == null ? '(not recorded)'
                    : String.valueOf(record.Amount_Before_Addendum__c))
                + ' to ' + record.Amount_After_Addendum__c + '.');
        }
        parts.add('This lane is NOT integrated to SAP - please make the change by hand, including '
            + 'the cost sheet and payment schedule where it affects them.');
        return String.join(parts, ' ');
    }

    private static Id senderId() {
        List<OrgWideEmailAddress> senders = [
            SELECT Id FROM OrgWideEmailAddress WHERE DisplayName = :SENDER_NAME WITH SYSTEM_MODE LIMIT 1
        ];
        return senders.isEmpty() ? null : senders[0].Id;
    }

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