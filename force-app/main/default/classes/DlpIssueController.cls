/**
 * The Next Action screen of the DLP lane (BRD QC 15 - QC 18), and the DLP panel on the ticket.
 *
 * One screen for the three tasks: the Next Action wrapper hands it the CASE, and the open task tells
 * it which step to show - triage, the resolution (with follow-up notes, re-grade and re-assign), or
 * the customer's acknowledgement.
 *
 * Severity, team, resolution and closure are DLP-Manager-only (QC 15.7): the holder of the open task,
 * anyone in the DLP Manager's role, or a user allowed to act on other users' tasks. Every rule is
 * checked again by Case_DlpIssue when the task saves, so the screen and the task's own Status picklist
 * are held to the same standard.
 */
public without sharing class DlpIssueController {

    public class Option {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        public Option(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    public class Entry {
        @AuraEnabled public String key;
        @AuraEnabled public String kind;
        @AuraEnabled public String text;
        @AuraEnabled public String who;
        @AuraEnabled public String whenText;
    }

    public class Folder {
        @AuraEnabled public Id documentId;
        @AuraEnabled public String name;
        @AuraEnabled public Integer fileCount = 0;
        @AuraEnabled public Id latestFileId;
        @AuraEnabled public String latestName;
        @AuraEnabled public Boolean hasFile { get { return fileCount > 0; } }
    }

    public class DlpView {
        @AuraEnabled public Id caseId;
        @AuraEnabled public String caseNumber;
        @AuraEnabled public Boolean isDlpLane = false;
        @AuraEnabled public String status;
        @AuraEnabled public String origin;
        @AuraEnabled public String contactPreference;
        @AuraEnabled public String unitName;
        @AuraEnabled public String tower;
        @AuraEnabled public String projectName;
        @AuraEnabled public String customerName;
        @AuraEnabled public String customerEmail;
        @AuraEnabled public String location;
        @AuraEnabled public String issue;
        @AuraEnabled public String description;
        @AuraEnabled public String dlpWindow;

        @AuraEnabled public String severity;
        @AuraEnabled public String team;
        @AuraEnabled public String targetWindow;
        @AuraEnabled public String slaStart;
        @AuraEnabled public String targetBy;
        @AuraEnabled public String nextEscalation;
        @AuraEnabled public Integer escalations = 0;
        @AuraEnabled public String clock;           // running | stopped | not started
        @AuraEnabled public String clockLine;
        @AuraEnabled public Boolean overdue = false;
        @AuraEnabled public String slaOutcome;

        @AuraEnabled public String resolutionDetails;
        @AuraEnabled public String resolvedBy;
        @AuraEnabled public String resolvedOn;
        @AuraEnabled public String closureMethod;
        @AuraEnabled public String confirmationReference;
        @AuraEnabled public String confirmationDate;
        @AuraEnabled public String closedBy;

        @AuraEnabled public String openStep;
        @AuraEnabled public String openTaskOwner;
        @AuraEnabled public Integer openForDays;
        @AuraEnabled public Boolean openTaskIsMine = false;
        @AuraEnabled public Boolean canAct = false;

        @AuraEnabled public List<Option> severityOptions = new List<Option>();
        @AuraEnabled public List<DlpNotices.Team> teams = new List<DlpNotices.Team>();
        @AuraEnabled public List<Entry> timeline = new List<Entry>();
        @AuraEnabled public List<Folder> folders = new List<Folder>();
    }

    // ====================================================================================
    // WHAT THE SCREEN SHOWS
    // ====================================================================================
    @AuraEnabled
    public static DlpView load(String recordId) {
        Id caseId = resolveCaseId(recordId);
        if (caseId == null) {
            throw problem('This screen could not work out which ticket it belongs to.');
        }
        List<Case> found = [
            SELECT Id, CaseNumber, Type, Status, Origin, Description, Subject, Name__c, Email__c, ContactEmail,
                   Account.Name, Account.Email__c, Unit__r.Unit_Name_Code__c, Unit__r.Name,
                   Unit__r.DLP_Start_Date__c, Unit__r.DLP_End_Date__c, DLP_Tower__c, Project__r.Name,
                   Location__c, Master_Category__c, Sub_category__c, DLP_Contact_Preference__c,
                   DLP_Severity__c, DLP_Team__c, DLP_Target_Window__c, DLP_SLA_Start__c, DLP_Target_By__c,
                   DLP_Next_Escalation__c, DLP_Escalation_Count__c, DLP_SLA_Stopped_On__c, DLP_SLA_Outcome__c,
                   DLP_Resolution_Details__c, DLP_Resolved_By__c, DLP_Resolved_On__c, DLP_Closure_Method__c,
                   DLP_Confirmation_Reference__c, DLP_Confirmation_Date__c, DLP_Closed_By__r.Name
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        if (found.isEmpty()) {
            throw problem('That ticket could not be read.');
        }
        Case record = found[0];
        DlpView view = new DlpView();
        view.caseId = record.Id;
        view.caseNumber = record.CaseNumber;
        view.status = record.Status;
        view.isDlpLane = Case_DlpIssue.isDLP(record);
        view.origin = record.Origin == Case_DlpIssue.ORIGIN_APP ? 'Customer App / Portal' : record.Origin;
        view.contactPreference = record.DLP_Contact_Preference__c;
        view.unitName = record.Unit__r == null ? null
            : (String.isNotBlank(record.Unit__r.Unit_Name_Code__c) ? record.Unit__r.Unit_Name_Code__c : record.Unit__r.Name);
        view.tower = record.DLP_Tower__c;
        view.projectName = record.Project__r == null ? null : record.Project__r.Name;
        view.customerName = String.isNotBlank(record.Name__c) ? record.Name__c
            : (record.Account == null ? null : record.Account.Name);
        view.customerEmail = String.isNotBlank(record.ContactEmail) ? record.ContactEmail
            : (String.isNotBlank(record.Email__c) ? record.Email__c : (record.Account == null ? null : record.Account.Email__c));
        view.location = record.Location__c;
        view.issue = DlpNotices.issueOf(record);
        view.description = record.Description;
        if (record.Unit__r != null && record.Unit__r.DLP_End_Date__c != null) {
            view.dlpWindow = Case_DlpIssue.fmt(record.Unit__r.DLP_Start_Date__c) + ' - '
                + Case_DlpIssue.fmt(record.Unit__r.DLP_End_Date__c);
        }

        view.severity = record.DLP_Severity__c;
        view.team = record.DLP_Team__c;
        view.targetWindow = record.DLP_Target_Window__c;
        view.slaStart = Case_DlpIssue.fmt(record.DLP_SLA_Start__c);
        view.targetBy = Case_DlpIssue.fmt(record.DLP_Target_By__c);
        view.nextEscalation = Case_DlpIssue.fmt(record.DLP_Next_Escalation__c);
        view.escalations = record.DLP_Escalation_Count__c == null ? 0 : record.DLP_Escalation_Count__c.intValue();
        view.slaOutcome = record.DLP_SLA_Outcome__c;
        fillClock(view, record);

        view.resolutionDetails = record.DLP_Resolution_Details__c;
        view.resolvedBy = record.DLP_Resolved_By__c;
        view.resolvedOn = record.DLP_Resolved_On__c == null ? null : String.valueOf(record.DLP_Resolved_On__c);
        view.closureMethod = record.DLP_Closure_Method__c;
        view.confirmationReference = record.DLP_Confirmation_Reference__c;
        view.confirmationDate = Case_DlpIssue.fmt(record.DLP_Confirmation_Date__c);
        view.closedBy = record.DLP_Closed_By__r == null ? null : record.DLP_Closed_By__r.Name;

        for (String severity : new List<String>{ 'P1', 'P2', 'P3' }) {
            view.severityOptions.add(new Option(severity + ' - ' + windowOf(severity), severity));
        }
        view.teams = DlpNotices.teams();
        fillOpenStep(view, caseId);
        view.timeline = timelineOf(caseId);
        view.folders = foldersOf(caseId);
        return view;
    }

    @AuraEnabled
    public static List<Folder> refreshFolders(String recordId) {
        return foldersOf(resolveCaseId(recordId));
    }

    @AuraEnabled
    public static String getFileLink(String recordId, String fileId) {
        Id caseId = resolveCaseId(recordId);
        List<Sub_Document__c> files = [
            SELECT Id, Item_Id__c FROM Sub_Document__c
            WHERE Id = :fileId AND Document__r.Case__c = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        if (files.isEmpty()) {
            throw problem('That file is not on this ticket.');
        }
        String address = SharePointLinks.viewUrlFor(files[0]);
        if (String.isBlank(address)) {
            throw problem('SharePoint did not return a link for that file. Try again in a moment.');
        }
        return address;
    }

    // ====================================================================================
    // THE STEPS
    // ====================================================================================
    /** QC 15: severity and team, both required; the SLA starts when the task closes. */
    @AuraEnabled
    public static Id saveTriage(String recordId, String severity, String team, String note) {
        Id caseId = resolveCaseId(recordId);
        requireDlpManager(caseId);
        if (!Case_DlpIssue.TARGET_HOURS.containsKey(severity)) {
            throw problem('Choose the severity: P1, P2 or P3.');
        }
        requireTeam(team);
        Savepoint before = Database.setSavepoint();
        try {
            Case_DlpIssue.saveTickets(new List<Case>{ new Case(Id = caseId, DLP_Severity__c = severity, DLP_Team__c = team) });
            closeTask(caseId, Case_DlpIssue.TASK_TRIAGE, null, null, note);
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    /** QC 17.2: a dated note of an offline follow-up, on the ticket's timeline. */
    @AuraEnabled
    public static Id addNote(String recordId, String note) {
        Id caseId = resolveCaseId(recordId);
        requireDlpManager(caseId);
        Case ticket = ticketOf(caseId);
        if (ticket.Status != Case_DlpIssue.STATUS_IN_PROGRESS && ticket.Status != Case_DlpIssue.STATUS_WAITING) {
            throw problem('Follow-up notes are added while the ticket is being worked on.');
        }
        if (String.isBlank(note)) {
            throw problem('Write the follow-up note.');
        }
        logEntry(caseId, Case_DlpIssue.LOG_FOLLOW_UP, note.trim());
        return caseId;
    }

    /** QC 15.6 / QC 16.5: a new severity, with a reason; the clock re-baselines from now. */
    @AuraEnabled
    public static Id regrade(String recordId, String severity, String reason) {
        Id caseId = resolveCaseId(recordId);
        requireDlpManager(caseId);
        Case ticket = ticketOf(caseId);
        if (ticket.Status != Case_DlpIssue.STATUS_IN_PROGRESS) {
            throw problem('The severity can be re-graded while the ticket is In-Progress.');
        }
        if (!Case_DlpIssue.TARGET_HOURS.containsKey(severity)) {
            throw problem('Choose the new severity: P1, P2 or P3.');
        }
        if (severity == ticket.DLP_Severity__c) {
            throw problem('The ticket is already ' + severity + '.');
        }
        if (String.isBlank(reason)) {
            throw problem('Write why the severity changes - it is required.');
        }
        Case change = new Case(Id = caseId, DLP_Severity__c = severity);
        Case_DlpIssue.startClock(change, severity, System.now());
        Case_DlpIssue.saveTickets(new List<Case>{ change });
        logEntry(caseId, Case_DlpIssue.LOG_REGRADE, ticket.DLP_Severity__c + ' -> ' + severity + ': ' + reason.trim()
            + '\nThe SLA restarted now; new target ' + Case_DlpIssue.fmt(change.DLP_Target_By__c) + '.');
        return caseId;
    }

    /** QC 15.6: another team, with a reason; the new team is told. */
    @AuraEnabled
    public static Id reassign(String recordId, String team, String reason) {
        Id caseId = resolveCaseId(recordId);
        requireDlpManager(caseId);
        Case ticket = ticketOf(caseId);
        if (ticket.Status != Case_DlpIssue.STATUS_IN_PROGRESS) {
            throw problem('The team can be changed while the ticket is In-Progress.');
        }
        requireTeam(team);
        if (team == ticket.DLP_Team__c) {
            throw problem('The ticket is already with ' + team + '.');
        }
        if (String.isBlank(reason)) {
            throw problem('Write why the team changes - it is required.');
        }
        Case_DlpIssue.saveTickets(new List<Case>{ new Case(Id = caseId, DLP_Team__c = team) });
        logEntry(caseId, Case_DlpIssue.LOG_REASSIGN, ticket.DLP_Team__c + ' -> ' + team + ': ' + reason.trim());
        DlpNotices.teamAssigned(new Set<Id>{ caseId }, true);
        return caseId;
    }

    /** QC 17.3 / 17.4: what was done, by whom, when - then the customer is asked to acknowledge. */
    @AuraEnabled
    public static Id resolve(String recordId, String details, String resolvedBy, String resolvedOn) {
        Id caseId = resolveCaseId(recordId);
        requireDlpManager(caseId);
        if (String.isBlank(details) || String.isBlank(resolvedBy) || String.isBlank(resolvedOn)) {
            throw problem('Record what was done, by whom and when - all three are required.');
        }
        Date onDay = asDate(resolvedOn);
        if (onDay > Date.today()) {
            throw problem('The fix cannot be dated in the future.');
        }
        Savepoint before = Database.setSavepoint();
        try {
            Case_DlpIssue.saveTickets(new List<Case>{ new Case(Id = caseId,
                DLP_Resolution_Details__c = details.trim(), DLP_Resolved_By__c = resolvedBy.trim().left(255),
                DLP_Resolved_On__c = onDay) });
            closeTask(caseId, Case_DlpIssue.TASK_RESOLUTION, null, null, null);
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    /** QC 18.2: the customer confirmed by email or on a call - the reference and its date are required. */
    @AuraEnabled
    public static Id confirmClosure(String recordId, String method, String reference, String confirmedOn) {
        Id caseId = resolveCaseId(recordId);
        requireDlpManager(caseId);
        if (method != Case_DlpIssue.CLOSE_EMAIL && method != Case_DlpIssue.CLOSE_CALL) {
            throw problem('Choose how the customer confirmed: by email or on a call.');
        }
        if (String.isBlank(reference) || String.isBlank(confirmedOn)) {
            throw problem('The confirmation reference (the email reference or a note of the call) and its date '
                + 'are required.');
        }
        Date onDay = asDate(confirmedOn);
        if (onDay > Date.today()) {
            throw problem('The confirmation cannot be dated in the future.');
        }
        Savepoint before = Database.setSavepoint();
        try {
            Case_DlpIssue.saveTickets(new List<Case>{ new Case(Id = caseId, DLP_Closure_Method__c = method,
                DLP_Confirmation_Reference__c = reference.trim().left(255), DLP_Confirmation_Date__c = onDay,
                DLP_Closed_By__c = UserInfo.getUserId()) });
            closeTask(caseId, Case_DlpIssue.TASK_ACK, Case_DlpIssue.DECISION_CLOSE, null, null);
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    /** QC 18.7: the customer says it is not fixed - back to In-Progress. */
    @AuraEnabled
    public static Id dispute(String recordId, String reason) {
        Id caseId = resolveCaseId(recordId);
        requireDlpManager(caseId);
        if (String.isBlank(reason)) {
            throw problem('Write what the customer says is still wrong, so the team knows what to fix.');
        }
        Savepoint before = Database.setSavepoint();
        try {
            closeTask(caseId, Case_DlpIssue.TASK_ACK, Case_DlpIssue.DECISION_DISPUTE, reason.trim(), null);
            logEntry(caseId, Case_DlpIssue.LOG_DISPUTE, reason.trim());
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    // ====================================================================================
    // SHARED
    // ====================================================================================
    private static void fillClock(DlpView view, Case record) {
        Datetime now = System.now();
        if (record.DLP_SLA_Start__c == null) {
            view.clock = 'not started';
            view.clockLine = 'The SLA clock starts at triage.';
        } else if (record.DLP_SLA_Stopped_On__c != null || record.Status == Case_DlpIssue.STATUS_CLOSED) {
            view.clock = 'stopped';
            view.clockLine = 'Clock stopped' + (record.DLP_SLA_Stopped_On__c == null ? ''
                : ' on ' + Case_DlpIssue.fmt(record.DLP_SLA_Stopped_On__c))
                + (String.isBlank(record.DLP_SLA_Outcome__c) ? '' : ' - SLA ' + record.DLP_SLA_Outcome__c.toLowerCase()) + '.';
        } else {
            view.clock = 'running';
            view.overdue = record.DLP_Target_By__c != null && now > record.DLP_Target_By__c;
            view.clockLine = view.overdue
                ? 'Past its target by ' + Case_DlpIssue.elapsed(record.DLP_Target_By__c, now) + '.'
                : Case_DlpIssue.elapsed(now, record.DLP_Target_By__c) + ' left to the target.';
        }
    }

    private static void fillOpenStep(DlpView view, Id caseId) {
        List<Task> open = [
            SELECT Id, Subject, OwnerId, Owner.Name, CreatedDate FROM Task
            WHERE WhatId = :caseId AND Status != 'Completed' AND Status != 'Closed'
              AND Subject IN (:Case_DlpIssue.TASK_TRIAGE, :Case_DlpIssue.TASK_RESOLUTION, :Case_DlpIssue.TASK_ACK)
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 1
        ];
        if (open.isEmpty()) {
            return;
        }
        view.openStep = open[0].Subject;
        view.openTaskOwner = open[0].Owner.Name;
        view.openForDays = open[0].CreatedDate.date().daysBetween(Date.today());
        view.openTaskIsMine = open[0].OwnerId == UserInfo.getUserId();
        view.canAct = isDlpManager(open[0].OwnerId);
    }

    private static List<Entry> timelineOf(Id caseId) {
        List<Entry> entries = new List<Entry>();
        Set<String> kinds = new Set<String>{
            Case_DlpIssue.LOG_FOLLOW_UP, Case_DlpIssue.LOG_REGRADE, Case_DlpIssue.LOG_REASSIGN,
            Case_DlpIssue.LOG_ESCALATION, Case_DlpIssue.LOG_DISPUTE
        };
        for (Task t : [
            SELECT Id, Subject, Description, CreatedDate, CreatedBy.Name, Owner.Name FROM Task
            WHERE WhatId = :caseId AND Subject IN :kinds WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 50
        ]) {
            Entry e = new Entry();
            e.key = t.Id;
            e.kind = t.Subject.removeStart('DLP ');
            e.text = t.Description;
            e.who = t.Subject == Case_DlpIssue.LOG_ESCALATION ? 'to ' + t.Owner.Name : t.CreatedBy.Name;
            e.whenText = Case_DlpIssue.fmt(t.CreatedDate);
            entries.add(e);
        }
        return entries;
    }

    private static List<Folder> foldersOf(Id caseId) {
        List<Folder> folders = new List<Folder>();
        for (Document__c doc : [
            SELECT Id, Name, Document_Id__c,
                   (SELECT Id, Name FROM Sub_Documents__r ORDER BY CreatedDate DESC)
            FROM Document__c WHERE Case__c = :caseId AND Document_Id__c != null WITH SYSTEM_MODE ORDER BY Name
        ]) {
            Folder f = new Folder();
            f.documentId = doc.Id;
            f.name = doc.Name;
            f.fileCount = doc.Sub_Documents__r.size();
            if (!doc.Sub_Documents__r.isEmpty()) {
                f.latestFileId = doc.Sub_Documents__r[0].Id;
                f.latestName = doc.Sub_Documents__r[0].Name;
            }
            folders.add(f);
        }
        return folders;
    }

    private static String windowOf(String severity) {
        switch on severity {
            when 'P1' { return 'resolve within 2-4 hours, escalates after 4 hours'; }
            when 'P2' { return 'resolve within 24-48 hours, escalates after 48 hours'; }
            when else { return 'resolve within 5-7 days, escalates after 7 days'; }
        }
    }

    private static void requireTeam(String team) {
        for (DlpNotices.Team t : DlpNotices.teams()) {
            if (t.name == team) {
                return;
            }
        }
        throw problem(String.isBlank(team) ? 'Choose the concerned team.' : '"' + team + '" is not a DLP team.');
    }

    /** QC 15.7: the DLP Manager acts; everyone else reads. */
    private static void requireDlpManager(Id caseId) {
        Case ticket = ticketOf(caseId);
        if (!Case_DlpIssue.isDLP(ticket)) {
            throw problem('This is not a DLP ticket.');
        }
        if (ticket.Status == Case_DlpIssue.STATUS_CLOSED) {
            throw problem('This DLP ticket is closed and can no longer be changed.');
        }
        List<Task> open = [
            SELECT OwnerId FROM Task
            WHERE WhatId = :caseId AND Status != 'Completed' AND Status != 'Closed'
              AND Subject IN (:Case_DlpIssue.TASK_TRIAGE, :Case_DlpIssue.TASK_RESOLUTION, :Case_DlpIssue.TASK_ACK)
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 1
        ];
        if (!isDlpManager(open.isEmpty() ? null : open[0].OwnerId)) {
            throw problem('Only the DLP Manager can change the triage, the resolution or the closure of a DLP '
                + 'ticket. You can view it.');
        }
    }

    private static Boolean isDlpManager(Id taskOwnerId) {
        if (taskOwnerId == UserInfo.getUserId()) {
            return true;
        }
        if (FeatureManagement.checkPermission('Manage_Other_Users_Tasks')) {
            return true;
        }
        List<User> me = [SELECT UserRole.Name, UserRole.DeveloperName FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1];
        return !me.isEmpty() && me[0].UserRole != null
            && (me[0].UserRole.Name == Case_DlpIssue.ROLE_DLP_MANAGER || me[0].UserRole.DeveloperName == Case_DlpIssue.ROLE_DLP_MANAGER);
    }

    private static Case ticketOf(Id caseId) {
        Case ticket = Case_DlpIssue.ticketsById(new Set<Id>{ caseId }).get(caseId);
        if (ticket == null) {
            throw problem('That ticket could not be read.');
        }
        return ticket;
    }

    private static void logEntry(Id caseId, String subject, String text) {
        Task entry = Case_DlpIssue.newTask(caseId, UserInfo.getUserId(), subject, 'Normal', text);
        entry.Status = 'Completed';
        Database.insert(entry, AccessLevel.SYSTEM_MODE);
    }

    /** Closes the open task of that step. Updating it is what makes Case_DlpIssue check it and move on. */
    private static void closeTask(Id caseId, String subject, String decision, String reason, String note) {
        List<Task> open = [
            SELECT Id, Status, Description FROM Task
            WHERE WhatId = :caseId AND Subject = :subject AND Status != 'Completed' AND Status != 'Closed'
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC, Id DESC LIMIT 1
        ];
        if (open.isEmpty()) {
            throw problem('There is no open "' + subject + '" task on this ticket. It may already have been '
                + 'completed - refresh the ticket to see where it has got to.');
        }
        Task t = open[0];
        t.Status = 'Completed';
        if (decision != null) {
            t.Decision__c = decision;
            t.Decision_Reason__c = reason;
        }
        if (String.isNotBlank(note)) {
            t.Description = (String.isBlank(t.Description) ? '' : t.Description)
                + '\n\n--- Completed ' + System.now().format('dd/MM/yyyy HH:mm', Case_DlpIssue.timeZone()) + ' by '
                + UserInfo.getName() + ' ---\n' + note.trim();
        }
        Database.update(t, AccessLevel.SYSTEM_MODE);
    }

    public static Id resolveCaseId(String recordId) {
        if (String.isBlank(recordId)) {
            return null;
        }
        Id given = (Id) recordId;
        if (given.getSObjectType() == Task.SObjectType) {
            List<Task> tasks = [SELECT WhatId FROM Task WHERE Id = :given WITH SYSTEM_MODE LIMIT 1];
            return tasks.isEmpty() ? null : tasks[0].WhatId;
        }
        return given;
    }

    private static Date asDate(String given) {
        try {
            return Date.valueOf(given.trim().left(10));
        } catch (Exception notADate) {
            throw problem('"' + given + '" is not a date this screen can read.');
        }
    }

    /** The sentence a validation put on the record, without the machinery around it. */
    private static String plainly(Exception thrown) {
        if (thrown instanceof AuraHandledException) {
            return thrown.getMessage();
        }
        String message = thrown.getMessage();
        if (String.isBlank(message)) {
            return 'That step could not be completed.';
        }
        if (message.contains('FIELD_CUSTOM_VALIDATION_EXCEPTION,')) {
            message = message.substringAfter('FIELD_CUSTOM_VALIDATION_EXCEPTION,');
        } else if (message.contains('first error:')) {
            message = message.substringAfter('first error:');
        }
        message = message.trim();
        if (message.endsWith(': []')) {
            message = message.removeEnd(': []').trim();
        }
        return message;
    }

    private static AuraHandledException problem(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}