/**
 * Everything the DLP lane tells people (BRD QC 13 - QC 18): the bell and the branded email to staff,
 * and the Customer App notification and the email to the customer. Case_DlpIssue decides WHEN; this
 * class decides WHO and WHAT.
 *
 * Staff emails go to the user record (setTargetObjectId), customer emails to the address on the
 * ticket's contact, the ticket, or the customer's account - in that order. All go from the JKP
 * Support org-wide address through PartnerEmailSender. A notice that fails never stops the step
 * that raised it: the ticket has moved on either way, and the failure is written to the debug log.
 */
public without sharing class DlpNotices {

    public static final String NO_DATES        = 'no dates';
    public static final String STARTED_EARLIER = 'started earlier';
    public static final String NOT_AT_HANDOVER = 'not at handover';

    public class ActivationNotice {
        public Opportunity booking;
        public String kind;
        public ActivationNotice(Opportunity booking, String kind) {
            this.booking = booking;
            this.kind = kind;
        }
    }

    // ====================================================================================
    // TEAMS (OP-1: public groups named "DLP Team - <team>")
    // ====================================================================================
    public class Team {
        @AuraEnabled public String name;
        @AuraEnabled public Integer members = 0;
    }

    /** Every DLP team with how many people it holds, alphabetically. */
    public static List<Team> teams() {
        Map<Id, Team> byGroup = new Map<Id, Team>();
        for (Group g : [
            SELECT Id, Name FROM Group
            WHERE Type = 'Regular' AND Name LIKE :(Case_DlpIssue.TEAM_GROUP_PREFIX + '%')
            WITH SYSTEM_MODE ORDER BY Name
        ]) {
            Team t = new Team();
            t.name = g.Name.removeStart(Case_DlpIssue.TEAM_GROUP_PREFIX).trim();
            byGroup.put(g.Id, t);
        }
        if (byGroup.isEmpty()) {
            return new List<Team>();
        }
        Map<Id, Set<Id>> members = membersByGroup(byGroup.keySet());
        for (Id groupId : byGroup.keySet()) {
            byGroup.get(groupId).members = members.containsKey(groupId) ? members.get(groupId).size() : 0;
        }
        return byGroup.values();
    }

    /** The active users in a team's group (direct members only). */
    public static Set<Id> teamMembers(String team) {
        if (String.isBlank(team)) {
            return new Set<Id>();
        }
        String groupName = Case_DlpIssue.TEAM_GROUP_PREFIX + team.trim();
        List<Group> found = [
            SELECT Id FROM Group WHERE Type = 'Regular' AND Name = :groupName WITH SYSTEM_MODE LIMIT 1
        ];
        if (found.isEmpty()) {
            return new Set<Id>();
        }
        Map<Id, Set<Id>> members = membersByGroup(new Set<Id>{ found[0].Id });
        return members.containsKey(found[0].Id) ? members.get(found[0].Id) : new Set<Id>();
    }

    private static Map<Id, Set<Id>> membersByGroup(Set<Id> groupIds) {
        Map<Id, Set<Id>> userIdsByGroup = new Map<Id, Set<Id>>();
        Set<Id> userIds = new Set<Id>();
        List<GroupMember> rows = [
            SELECT GroupId, UserOrGroupId FROM GroupMember WHERE GroupId IN :groupIds WITH SYSTEM_MODE
        ];
        for (GroupMember row : rows) {
            if (row.UserOrGroupId.getSObjectType() == User.SObjectType) {
                userIds.add(row.UserOrGroupId);
            }
        }
        Set<Id> active = new Map<Id, User>([
            SELECT Id FROM User WHERE Id IN :userIds AND IsActive = true WITH SYSTEM_MODE
        ]).keySet();
        for (GroupMember row : rows) {
            if (active.contains(row.UserOrGroupId)) {
                if (!userIdsByGroup.containsKey(row.GroupId)) {
                    userIdsByGroup.put(row.GroupId, new Set<Id>());
                }
                userIdsByGroup.get(row.GroupId).add(row.UserOrGroupId);
            }
        }
        return userIdsByGroup;
    }

    // ====================================================================================
    // QC 14.4 - A NEW TICKET, TO THE DLP MANAGER
    // ====================================================================================
    public static void newTickets(Set<Id> caseIds) {
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        for (Case ticket : details(caseIds)) {
            if (ticket.OwnerId == null || ticket.OwnerId.getSObjectType() != User.SObjectType) {
                continue;
            }
            Case_DeedOfAssignment.sendBellNotification('New DLP ticket ' + ticket.CaseNumber,
                unitOf(ticket) + ': ' + issueOf(ticket) + '. Set its severity and team (triage).',
                ticket.Id, ticket.OwnerId);
            Map<String, String> values = staffValues(ticket);
            values.put('[[Recipient]]', ticket.Owner.FirstName == null ? ticket.Owner.Name : ticket.Owner.FirstName);
            values.put('[[Origin]]', originOf(ticket));
            values.put('[[Description]]', String.isBlank(ticket.Description) ? '-' : ticket.Description);
            addIfBuilt(mails, staffMail('DLP_New_Ticket', values, ticket.OwnerId, ticket.Id));
        }
        send(mails);
    }

    // ====================================================================================
    // QC 15.4 / 15.6 - THE ASSIGNED TEAM
    // ====================================================================================
    public static void teamAssigned(Set<Id> caseIds, Boolean reassigned) {
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        for (Case ticket : details(caseIds)) {
            Set<Id> members = teamMembers(ticket.DLP_Team__c);
            Map<String, String> values = staffValues(ticket);
            values.put('[[Description]]', String.isBlank(ticket.Description) ? '-' : ticket.Description);
            for (Id member : members) {
                Case_DeedOfAssignment.sendBellNotification(
                    (reassigned ? 'DLP ticket re-assigned to ' : 'DLP ticket assigned to ') + ticket.DLP_Team__c,
                    ticket.CaseNumber + ' - ' + unitOf(ticket) + ' (' + ticket.DLP_Severity__c + '): ' + issueOf(ticket),
                    ticket.Id, member);
                Map<String, String> forMember = values.clone();
                forMember.put('[[Recipient]]', 'team');
                addIfBuilt(mails, staffMail('DLP_Team_Assigned', forMember, member, ticket.Id));
            }
        }
        send(mails);
    }

    /** QC 18.7: the customer says it is not fixed - the team hears it, with what is still wrong. */
    public static void disputed(Map<Id, String> reasonByCase) {
        for (Case ticket : details(reasonByCase.keySet())) {
            for (Id member : teamMembers(ticket.DLP_Team__c)) {
                Case_DeedOfAssignment.sendBellNotification('DLP ticket ' + ticket.CaseNumber + ' is not fixed',
                    'The customer says the defect on ' + unitOf(ticket) + ' is still there: '
                    + reasonByCase.get(ticket.Id), ticket.Id, member);
            }
        }
    }

    /** A step task raised for someone: the same bell every Case lane sends. */
    public static void taskBell(Task raised) {
        Case_DeedOfAssignment.sendBellNotification('New Task Assigned',
            'You have been assigned: ' + raised.Subject, raised.WhatId, raised.OwnerId);
    }

    // ====================================================================================
    // QC 16.3 - ESCALATION, TO THE DLP MANAGER'S MANAGER
    // ====================================================================================
    public static void escalated(List<Case> due, Id managerId, Datetime now) {
        if (managerId == null) {
            System.debug(LoggingLevel.ERROR, 'DLP escalation: nobody holds the role above '
                + Case_DlpIssue.ROLE_DLP_MANAGER + ', so ' + due.size() + ' escalation(s) went nowhere.');
            return;
        }
        Map<Id, Case> byId = new Map<Id, Case>(due);
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        List<User> manager = [SELECT FirstName, Name FROM User WHERE Id = :managerId WITH SYSTEM_MODE LIMIT 1];
        for (Case ticket : details(byId.keySet())) {
            Integer escalationNo = byId.get(ticket.Id).DLP_Escalation_Count__c == null
                ? 1 : byId.get(ticket.Id).DLP_Escalation_Count__c.intValue();
            String elapsed = Case_DlpIssue.elapsed(ticket.DLP_SLA_Start__c, now);
            Case_DeedOfAssignment.sendBellNotification('DLP escalation ' + escalationNo + ': ' + ticket.CaseNumber,
                ticket.DLP_Severity__c + ' on ' + unitOf(ticket) + ', team ' + ticket.DLP_Team__c
                + ', open ' + elapsed + ' (target ' + Case_DlpIssue.fmt(ticket.DLP_Target_By__c) + ').',
                ticket.Id, managerId);
            Map<String, String> values = staffValues(ticket);
            values.put('[[Recipient]]', manager.isEmpty() ? 'Manager'
                : (manager[0].FirstName == null ? manager[0].Name : manager[0].FirstName));
            values.put('[[Escalation]]', String.valueOf(escalationNo));
            values.put('[[Elapsed]]', elapsed);
            addIfBuilt(mails, staffMail('DLP_SLA_Escalation', values, managerId, ticket.Id));
        }
        send(mails);
    }

    // ====================================================================================
    // QC 13.3 / 13.6 - ACTIVATION, TO THE QC MANAGER
    // ====================================================================================
    public static void activation(List<ActivationNotice> notices) {
        if (notices.isEmpty()) {
            return;
        }
        Id qcManager = Case_DeedOfAssignment.getUserByRole(Case_DlpIssue.ROLE_QC_MANAGER);
        if (qcManager == null) {
            System.debug(LoggingLevel.ERROR, 'DLP activation: nobody holds ' + Case_DlpIssue.ROLE_QC_MANAGER);
            return;
        }
        List<User> manager = [SELECT FirstName, Name FROM User WHERE Id = :qcManager WITH SYSTEM_MODE LIMIT 1];
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        for (ActivationNotice notice : notices) {
            Opportunity booking = notice.booking;
            String unit = String.isNotBlank(booking.Unit__r.Unit_Name_Code__c)
                ? booking.Unit__r.Unit_Name_Code__c : booking.Unit__r.Name;
            String headline;
            String message;
            String noteTitle;
            String note;
            if (notice.kind == NO_DATES) {
                headline = 'DLP not activated: no DLP dates';
                message = 'The handover of ' + unit + ' is complete, but the unit has no DLP Start and End dates, so '
                    + 'its Defect Liability Period could not start and the customer cannot raise a defect ticket.';
                noteTitle = 'What to do';
                note = 'Open the unit and enter its DLP Start and End dates with Change DLP Dates. The Defect '
                    + 'Liability Period starts as soon as they are saved - nothing else is needed.';
            } else if (notice.kind == STARTED_EARLIER) {
                headline = 'DLP activated with its window already running';
                message = 'The Defect Liability Period of ' + unit + ' is now active. Its start date, '
                    + Case_DlpIssue.fmt(booking.Unit__r.DLP_Start_Date__c) + ', had already passed at handover, so '
                    + 'part of the window has elapsed. This is for your information.';
                noteTitle = 'If the window should be different';
                note = 'Use Change DLP Dates on the unit and give the reason. The system never moves the dates by '
                    + 'itself.';
            } else {
                headline = 'DLP not activated: booking not at Handover';
                message = 'The Sales Deed & Registration task of ' + unit + ' closed while its booking was at the '
                    + '"' + booking.StageName + '" stage, not Handover, so the Defect Liability Period was not started.';
                noteTitle = 'What to do';
                note = 'Check the booking\'s stage. Once it is at Handover, the DLP can be activated.';
            }
            Case_DeedOfAssignment.sendBellNotification(headline + ' - ' + unit, message,
                booking.Unit__c, qcManager);
            Map<String, String> values = new Map<String, String>{
                '[[Recipient]]' => manager.isEmpty() ? 'Manager'
                    : (manager[0].FirstName == null ? manager[0].Name : manager[0].FirstName),
                '[[Subject Line]]' => headline,
                '[[Message]]' => message,
                '[[Unit]]' => unit,
                '[[Booking]]' => booking.Name,
                '[[DLP Start]]' => Case_DlpIssue.fmt(booking.Unit__r.DLP_Start_Date__c),
                '[[DLP End]]' => Case_DlpIssue.fmt(booking.Unit__r.DLP_End_Date__c),
                '[[Note Title]]' => noteTitle,
                '[[Note]]' => note,
                '[[Link]]' => recordLink(booking.Unit__c),
                '[[Link Label]]' => 'Open ' + unit
            };
            addIfBuilt(mails, staffMail('DLP_Activation_Notice', values, qcManager, null));
        }
        send(mails);
    }

    // ====================================================================================
    // QC 17.5 - ISSUE RESOLUTION, TO THE CUSTOMER (BOTH CHANNELS)
    // ====================================================================================
    public static void issueResolved(Set<Id> caseIds) {
        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        List<Notification__c> inApp = new List<Notification__c>();
        for (Case ticket : details(caseIds)) {
            Id customerUser = customerUserOf(ticket);
            if (customerUser != null) {
                inApp.add(appNotification(customerUser, 'Issue Resolution - ticket ' + ticket.CaseNumber,
                    'We have fixed the issue you reported on ' + unitOf(ticket) + ' (' + issueOf(ticket) + '). '
                    + 'If you are happy it is fixed, open the ticket in Support and press Resolved.',
                    ticket.Id, ticket.Opportunity__c));
            }
            String to = customerEmailOf(ticket);
            if (String.isBlank(to)) {
                System.debug(LoggingLevel.ERROR, 'DLP issue resolution: no customer email on ' + ticket.CaseNumber);
                continue;
            }
            Map<String, String> values = new Map<String, String>{
                '[[Customer]]' => customerNameOf(ticket),
                '[[Ticket]]' => ticket.CaseNumber,
                '[[Unit]]' => unitOf(ticket),
                '[[Issue]]' => issueOf(ticket),
                '[[Resolved On]]' => Case_DlpIssue.fmt(ticket.DLP_Resolved_On__c),
                '[[Resolution]]' => String.isBlank(ticket.DLP_Resolution_Details__c) ? '-' : ticket.DLP_Resolution_Details__c,
                '[[Link]]' => portalLink(),
                '[[Link Label]]' => 'Open the Customer Portal'
            };
            addIfBuilt(mails, customerMail('DLP_Issue_Resolution', values, to, ticket.Id));
        }
        if (!inApp.isEmpty()) {
            Database.insert(inApp, false, AccessLevel.SYSTEM_MODE);
        }
        send(mails);
    }

    // ====================================================================================
    // HELPERS
    // ====================================================================================
    public static Notification__c appNotification(Id userId, String title, String body, Id relatedId, Id bookingId) {
        return new Notification__c(
            User__c = userId,
            Notification_For__c = 'Mobile App',
            Title__c = title.left(255),
            Body__c = body,
            Status__c = 'Unread',
            Notification_Fired_Date_Time__c = System.now(),
            Related_Record_Id__c = relatedId,
            Opportunity__c = bookingId
        );
    }

    private static List<Case> details(Set<Id> caseIds) {
        if (caseIds == null || caseIds.isEmpty()) {
            return new List<Case>();
        }
        return [
            SELECT Id, CaseNumber, Origin, Description, Subject, OwnerId, Owner.Name, Owner.FirstName,
                   AccountId, Account.Name, Account.Email__c, ContactId, ContactEmail, Email__c, Name__c,
                   Opportunity__c, Unit__r.Unit_Name_Code__c, Unit__r.Name, Project__r.Name,
                   Location__c, Master_Category__c, Sub_category__c,
                   DLP_Severity__c, DLP_Team__c, DLP_Target_Window__c, DLP_Target_By__c, DLP_SLA_Start__c,
                   DLP_Resolution_Details__c, DLP_Resolved_On__c
            FROM Case WHERE Id IN :caseIds WITH SYSTEM_MODE
        ];
    }

    private static Map<String, String> staffValues(Case ticket) {
        return new Map<String, String>{
            '[[Ticket]]' => ticket.CaseNumber,
            '[[Unit]]' => unitOf(ticket),
            '[[Project]]' => ticket.Project__r == null ? '-' : ticket.Project__r.Name,
            '[[Customer]]' => customerNameOf(ticket),
            '[[Location]]' => String.isBlank(ticket.Location__c) ? '-' : ticket.Location__c,
            '[[Issue]]' => issueOf(ticket),
            '[[Severity]]' => String.isBlank(ticket.DLP_Severity__c) ? '-' : ticket.DLP_Severity__c,
            '[[Team]]' => String.isBlank(ticket.DLP_Team__c) ? '-' : ticket.DLP_Team__c,
            '[[Target]]' => String.isBlank(ticket.DLP_Target_Window__c) ? '-' : ticket.DLP_Target_Window__c,
            '[[Resolve By]]' => Case_DlpIssue.fmt(ticket.DLP_Target_By__c),
            '[[Link]]' => recordLink(ticket.Id),
            '[[Link Label]]' => 'Open ticket ' + ticket.CaseNumber
        };
    }

    public static String unitOf(Case ticket) {
        if (ticket.Unit__r == null) {
            return 'the unit';
        }
        return String.isNotBlank(ticket.Unit__r.Unit_Name_Code__c) ? ticket.Unit__r.Unit_Name_Code__c : ticket.Unit__r.Name;
    }

    public static String issueOf(Case ticket) {
        List<String> parts = new List<String>();
        for (String part : new List<String>{ ticket.Master_Category__c, ticket.Sub_category__c }) {
            if (String.isNotBlank(part)) {
                parts.add(part);
            }
        }
        if (!parts.isEmpty()) {
            return String.join(parts, ' - ');
        }
        return String.isNotBlank(ticket.Subject) ? ticket.Subject : 'Defect';
    }

    private static String originOf(Case ticket) {
        if (ticket.Origin == Case_DlpIssue.ORIGIN_APP) {
            return 'Customer App / Portal';
        }
        return String.isBlank(ticket.Origin) ? '-' : ticket.Origin + ' (raised by the QC team)';
    }

    private static String customerNameOf(Case ticket) {
        if (String.isNotBlank(ticket.Name__c)) {
            return ticket.Name__c;
        }
        return ticket.Account == null || String.isBlank(ticket.Account.Name) ? 'Customer' : ticket.Account.Name;
    }

    /** Where the customer's email goes: the ticket's contact, the ticket, then the account. */
    public static String customerEmailOf(Case ticket) {
        for (String candidate : new List<String>{
                ticket.ContactEmail, ticket.Email__c, ticket.Account == null ? null : ticket.Account.Email__c }) {
            if (String.isNotBlank(candidate)) {
                return candidate.trim();
            }
        }
        return null;
    }

    /** The customer's Customer App login: the ticket's contact's, else any active login on the account. */
    public static Id customerUserOf(Case ticket) {
        if (ticket.ContactId != null) {
            for (User u : [SELECT Id FROM User WHERE ContactId = :ticket.ContactId AND IsActive = true WITH SYSTEM_MODE LIMIT 1]) {
                return u.Id;
            }
        }
        if (ticket.AccountId != null) {
            for (User u : [
                SELECT Id FROM User WHERE Contact.AccountId = :ticket.AccountId AND IsActive = true
                WITH SYSTEM_MODE ORDER BY CreatedDate LIMIT 1
            ]) {
                return u.Id;
            }
        }
        return null;
    }

    public static String recordLink(Id recordId) {
        return URL.getOrgDomainUrl().toExternalForm() + '/' + recordId;
    }

    private static String portalUrl;

    /** The Customer Portal's sign-in page; the customer finds the ticket under Support. */
    public static String portalLink() {
        if (portalUrl == null) {
            portalUrl = '';
            try {
                List<Network> sites = [SELECT Id FROM Network WHERE Name = 'SFA' WITH SYSTEM_MODE LIMIT 1];
                if (!sites.isEmpty()) {
                    portalUrl = Network.getLoginUrl(sites[0].Id);
                }
            } catch (Exception noSite) {
                portalUrl = '';
            }
        }
        return String.isBlank(portalUrl) ? URL.getOrgDomainUrl().toExternalForm() : portalUrl;
    }

    // ---------------------------------------------------------------- emails
    private static Map<String, EmailTemplate> templates = new Map<String, EmailTemplate>();

    private static EmailTemplate template(String developerName) {
        if (!templates.containsKey(developerName)) {
            List<EmailTemplate> found = [
                SELECT Subject, HtmlValue, Body FROM EmailTemplate WHERE DeveloperName = :developerName
                WITH SYSTEM_MODE LIMIT 1
            ];
            templates.put(developerName, found.isEmpty() ? null : found[0]);
        }
        return templates.get(developerName);
    }

    private static Messaging.SingleEmailMessage staffMail(String templateName, Map<String, String> values,
            Id userId, Id whatId) {
        Messaging.SingleEmailMessage mail = fromTemplate(templateName, values);
        if (mail == null) {
            return null;
        }
        mail.setTargetObjectId(userId);
        mail.setSaveAsActivity(false);
        return mail;
    }

    public static Messaging.SingleEmailMessage customerMail(String templateName, Map<String, String> values,
            String toAddress, Id whatId) {
        Messaging.SingleEmailMessage mail = fromTemplate(templateName, values);
        if (mail == null) {
            return null;
        }
        mail.setToAddresses(new List<String>{ toAddress });
        mail.setSaveAsActivity(false);
        return mail;
    }

    private static Messaging.SingleEmailMessage fromTemplate(String templateName, Map<String, String> values) {
        EmailTemplate t = template(templateName);
        if (t == null) {
            System.debug(LoggingLevel.ERROR, 'DLP email template missing: ' + templateName);
            return null;
        }
        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setSubject(PartnerEmailSender.fill(t.Subject, values));
        mail.setHtmlBody(PartnerEmailSender.fillHtml(t.HtmlValue, values));
        mail.setPlainTextBody(PartnerEmailSender.fill(t.Body, values));
        return mail;
    }

    private static void addIfBuilt(List<Messaging.SingleEmailMessage> mails, Messaging.SingleEmailMessage mail) {
        if (mail != null) {
            mails.add(mail);
        }
    }

    /** Sends and returns one result per email (null each when nothing could be sent). */
    public static List<Messaging.SendEmailResult> send(List<Messaging.SingleEmailMessage> mails) {
        if (mails.isEmpty()) {
            return new List<Messaging.SendEmailResult>();
        }
        try {
            List<Messaging.SendEmailResult> results = PartnerEmailSender.send(mails);
            for (Integer i = 0; i < results.size(); i++) {
                if (!results[i].isSuccess()) {
                    System.debug(LoggingLevel.ERROR, 'DLP email not sent: ' + results[i].getErrors());
                }
            }
            return results;
        } catch (Exception failed) {
            System.debug(LoggingLevel.ERROR, 'DLP emails not sent: ' + failed.getMessage());
            return null;
        }
    }
}