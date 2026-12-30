// The Partner Portal's own notifications: the bell of the channel partner portal (partnerWebPortal), kept as
// Notification__c records with Notification For "CP Web". The standard Salesforce bell does not exist in a Build Your
// Own (LWR) site and no Apex API reads its feed, so the portal shows these records instead of a platform notification.
//
// What is notified, each one beside the email the same event already sends:
//  - a site visit request the CP Manager rejected, and one cancelled because the lead closed meanwhile (the partner who
//    asked for the visit);
//  - the CP Lead Approval decision on a lead Direct Sales already had, taken by the Direct Sales Manager and the JKP CP
//    Manager (the agent who submitted it);
//  - a lead lost because another channel partner completed the first site visit with the customer (the losing agent);
//  - an executive the CP Manager approved or rejected (their channel head, the CP Master);
//  - a decided Partner Access Request: the access window extension, and a lead's grace period (whoever asked).
//
// Partners cannot read Notification__c (it is Private to them), so this runs without sharing in system mode and every
// read is filtered to the logged-in user. A notification that cannot be written is logged and never breaks the save it
// came from.
public without sharing class PartnerPortalNotifier {

    // The channel the portal reads; the other values of the picklist belong to the Customer Portal and the mobile app
    public static final String CP_WEB = 'CP Web';

    private static final String UNREAD = 'Unread';
    private static final String READ = 'Read';

    // How far back the bell looks for notifications already read; unread ones are shown however old they are
    private static final Integer RECENT_DAYS = 30;
    private static final Integer MAX_SHOWN = 50;

    public static final String TYPE_VISIT_WITH_MANAGER = 'Site Visit With CP Manager';
    public static final String TYPE_VISIT_APPROVED = 'Site Visit Approved';
    public static final String TYPE_VISIT_CANCELLED = 'Site Visit Cancelled';
    public static final String TYPE_LEAD_APPROVED = 'Lead Approved';
    public static final String TYPE_LEAD_REJECTED = 'Lead Rejected';
    public static final String TYPE_LEAD_LOST = 'Lead Won by Other Partner';
    public static final String TYPE_EXECUTIVE_APPROVED = 'Executive Approved';
    public static final String TYPE_EXECUTIVE_REJECTED = 'Executive Rejected';
    public static final String TYPE_EXTENSION_APPROVED = 'Access Extension Approved';
    public static final String TYPE_EXTENSION_REJECTED = 'Access Extension Rejected';
    public static final String TYPE_GRACE_APPROVED = 'Lead Grace Approved';
    public static final String TYPE_GRACE_REJECTED = 'Lead Grace Rejected';

    // The texts the bell shows. {0}.. are filled in by the methods below.
    private static final String VISIT_MANAGER_TITLE = 'Site visit request with the CP Manager: {0}';
    private static final String VISIT_MANAGER_BODY = 'Your site visit request for {0} on {1} is now with the JKP CP Manager for a decision. We will tell you the outcome.';
    private static final String VISIT_APPROVED_TITLE = 'Site visit confirmed: {0}';
    private static final String VISIT_APPROVED_BODY = 'Your site visit at {0} is confirmed for {1}.';
    private static final String VISIT_APPROVED_TIME = ' The time is {0}.';
    private static final String VISIT_CANCELLED_TITLE = 'Site visit not approved: {0}';
    private static final String VISIT_CANCELLED_BODY = 'Your site visit request for {0} on {1} was not approved.';
    private static final String VISIT_CANCELLED_REASON = ' Reason: {0}';
    private static final String VISIT_CANCELLED_NEXT = ' You can request a new site visit for this lead.';

    private static final String LEAD_APPROVED_TITLE = 'Lead approved: {0}';
    private static final String LEAD_APPROVED_BODY = 'This customer was already with Direct Sales. The Direct Sales Manager and the JKP CP Manager have approved your lead, and it is now yours to work on.';
    private static final String LEAD_REJECTED_TITLE = 'Lead not approved: {0}';
    private static final String LEAD_REJECTED_BODY = 'This customer was already with Direct Sales. Your lead was not approved, so it no longer appears on the portal.';

    private static final String LEAD_LOST_TITLE = 'Lead closed: {0}';
    private static final String LEAD_LOST_BODY = 'Another channel partner completed the first site visit with this customer, so the lead has gone to them. Its site visits still to happen have been cancelled.';

    private static final String EXECUTIVE_APPROVED_TITLE = 'Executive approved: {0}';
    private static final String EXECUTIVE_APPROVED_BODY = 'The JKP CP Manager has approved the executive you added. Their portal login is being created and they will receive a welcome email.';
    private static final String EXECUTIVE_REJECTED_TITLE = 'Executive not approved: {0}';
    private static final String EXECUTIVE_REJECTED_BODY = 'The JKP CP Manager did not approve the executive you added, so no portal login was created for them.';

    private static final String EXTENSION_APPROVED_TITLE = 'Access extended';
    private static final String EXTENSION_APPROVED_BODY = 'The CP Manager has approved your extension. Your Partner Portal access now runs to {0}.';
    private static final String EXTENSION_REJECTED_TITLE = 'Extension not approved';
    private static final String EXTENSION_REJECTED_BODY = 'The CP Manager did not approve your request to extend your Partner Portal access.';

    private static final String GRACE_APPROVED_TITLE = 'More time approved: {0}';
    private static final String GRACE_APPROVED_BODY = 'The CP Manager has approved {0} more days on this lead. It now stays with you until {1}.';
    private static final String GRACE_REJECTED_TITLE = 'More time not approved: {0}';
    private static final String GRACE_REJECTED_BODY = 'The CP Manager did not approve more time on this lead, so its freezing date has not moved.';

    private static final String PARTNER_PORTAL_NO_ACCESS = 'Your Partner Portal access is not active. Please contact the JKP CP team.';

    // The notifications written and inserted (for tests)
    @TestVisible private static Integer written = 0;
    @TestVisible private static Integer saved = 0;

    // =====================================================================================================
    // THE PORTAL (the bell)
    // =====================================================================================================

    public class Notice {
        @AuraEnabled public Id id;
        @AuraEnabled public String title;
        @AuraEnabled public String body;
        @AuraEnabled public String dateText;
        @AuraEnabled public Boolean unread = false;
        // The portal page this notification is about, and the record on it; null when it has none
        @AuraEnabled public String page;
        @AuraEnabled public String recordId;
    }

    public class Notices {
        @AuraEnabled public List<Notice> items = new List<Notice>();
        @AuraEnabled public Integer unreadCount = 0;
    }

    // The logged-in partner's notifications: everything unread, and what was read in the last RECENT_DAYS
    @AuraEnabled
    public static Notices getNotifications() {
        Notices result = new Notices();
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null) {
            return result;
        }
        Id me = UserInfo.getUserId();
        Datetime since = Datetime.now().addDays(-RECENT_DAYS);
        for (Notification__c record : [
            SELECT Id, Title__c, Body__c, Status__c, Related_Record_Id__c, Notification_Fired_Date_Time__c, CreatedDate
            FROM Notification__c
            WHERE User__c = :me AND Notification_For__c = :CP_WEB
                AND (Status__c != :READ OR CreatedDate >= :since)
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC, Id DESC
            LIMIT :MAX_SHOWN
        ]) {
            Notice notice = new Notice();
            notice.id = record.Id;
            notice.title = record.Title__c;
            notice.body = record.Body__c;
            notice.unread = record.Status__c != READ;
            Datetime shownAt = record.Notification_Fired_Date_Time__c == null ? record.CreatedDate : record.Notification_Fired_Date_Time__c;
            notice.dateText = whenText(shownAt);
            notice.recordId = record.Related_Record_Id__c;
            notice.page = pageOf(record.Related_Record_Id__c);
            if (notice.unread) {
                result.unreadCount++;
            }
            result.items.add(notice);
        }
        return result;
    }

    // Marks the partner's own notifications read (the bell, when it is opened); their notifications stay theirs
    @AuraEnabled
    public static Notices markRead(List<Id> notificationIds) {
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null) {
            throw userError(PARTNER_PORTAL_NO_ACCESS);
        }
        if (notificationIds != null && !notificationIds.isEmpty()) {
            Id me = UserInfo.getUserId();
            List<Notification__c> toRead = new List<Notification__c>();
            for (Notification__c record : [
                SELECT Id FROM Notification__c
                WHERE Id IN :notificationIds AND User__c = :me AND Notification_For__c = :CP_WEB AND Status__c != :READ
                WITH SYSTEM_MODE
            ]) {
                toRead.add(new Notification__c(Id = record.Id, Status__c = READ));
            }
            if (!toRead.isEmpty()) {
                for (Database.SaveResult result : Database.update(toRead, false, AccessLevel.SYSTEM_MODE)) {
                    if (!result.isSuccess()) {
                        System.debug(LoggingLevel.ERROR, 'Notification not marked read: ' + result.getErrors());
                    }
                }
            }
        }
        return getNotifications();
    }

    // Which portal page a notification's record belongs to; null when it has no record or no page shows it
    private static String pageOf(String recordId) {
        if (String.isBlank(recordId)) {
            return null;
        }
        try {
            String name = String.valueOf(Id.valueOf(recordId).getSObjectType());
            if (name == 'Lead') {
                return 'leads';
            }
            if (name == 'Visit__c') {
                return 'siteVisits';
            }
            if (name == 'Account') {
                return 'myTeam';
            }
        } catch (Exception ignored) {
            // A record that no longer parses as an id simply gets no link
        }
        return null;
    }

    private static String whenText(Datetime moment) {
        return moment == null ? null : moment.format('d MMM yyyy, h:mm a');
    }

    // =====================================================================================================
    // THE EVENTS
    // =====================================================================================================

    // What one notification needs; the methods below build these from the records their callers already hold
    public class Item {
        public Id userId;
        public String notificationType;
        public String title;
        public String body;
        public String relatedRecordId;

        public Item(Id userId, String notificationType, String title, String body, Id relatedRecordId) {
            this.userId = userId;
            this.notificationType = notificationType;
            this.title = title;
            this.body = body;
            this.relatedRecordId = relatedRecordId == null ? null : String.valueOf(relatedRecordId);
        }
    }

    // 1a. Site visit requests the CP Executive passed up: they are now with the CP Manager, who decides. Only the ones
    // that really reached the CP Manager are told, so a request whose escalation failed is not promised a decision it
    // will not get. The visits need Id, OwnerId, Lead__r.Name, Project__r.Name and Visit_Date__c.
    public static void visitsEscalated(List<Visit__c> visits) {
        if (visits == null || visits.isEmpty()) {
            return;
        }
        List<Item> items = new List<Item>();
        for (Visit__c visit : visits) {
            String customer = visit.Lead__r == null ? '' : visit.Lead__r.Name;
            String project = visit.Project__r == null ? 'the project' : visit.Project__r.Name;
            items.add(new Item(visit.OwnerId, TYPE_VISIT_WITH_MANAGER,
                String.format(VISIT_MANAGER_TITLE, new List<Object>{ customer }),
                String.format(VISIT_MANAGER_BODY, new List<Object>{ project, dayText(visit.Visit_Date__c) }),
                visit.Id));
        }
        notify(items);
    }

    // 1b. Site visit requests that were approved and are now scheduled. The visits need Id, OwnerId, Lead__r.Name,
    // Project__r.Name, Visit_Date__c and Visit_Time__c.
    public static void visitsApproved(List<Visit__c> visits) {
        if (visits == null || visits.isEmpty()) {
            return;
        }
        List<Item> items = new List<Item>();
        for (Visit__c visit : visits) {
            String customer = visit.Lead__r == null ? '' : visit.Lead__r.Name;
            String project = visit.Project__r == null ? 'the project' : visit.Project__r.Name;
            String body = String.format(VISIT_APPROVED_BODY, new List<Object>{ project, dayText(visit.Visit_Date__c) });
            String timeText = PartnerSiteVisitService.timeText(visit.Visit_Time__c);
            if (String.isNotBlank(timeText)) {
                body += String.format(VISIT_APPROVED_TIME, new List<Object>{ timeText });
            }
            items.add(new Item(visit.OwnerId, TYPE_VISIT_APPROVED,
                String.format(VISIT_APPROVED_TITLE, new List<Object>{ customer }), body, visit.Id));
        }
        notify(items);
    }

    // 1c. Site visit requests that will not happen: rejected by the CP Manager, or cancelled because the lead closed.
    // The visits need Id, OwnerId, Lead__r.Name, Project__r.Name and Visit_Date__c; a reason is shown when there is one.
    public static void visitsCancelled(List<Visit__c> visits, Map<Id, String> reasonByVisit) {
        if (visits == null || visits.isEmpty()) {
            return;
        }
        List<Item> items = new List<Item>();
        for (Visit__c visit : visits) {
            String customer = visit.Lead__r == null ? '' : visit.Lead__r.Name;
            String project = visit.Project__r == null ? 'the project' : visit.Project__r.Name;
            String body = String.format(VISIT_CANCELLED_BODY, new List<Object>{ project, dayText(visit.Visit_Date__c) });
            String reason = reasonByVisit == null ? null : reasonByVisit.get(visit.Id);
            if (String.isNotBlank(reason)) {
                body += String.format(VISIT_CANCELLED_REASON, new List<Object>{ reason.trim() });
            }
            body += VISIT_CANCELLED_NEXT;
            items.add(new Item(visit.OwnerId, TYPE_VISIT_CANCELLED,
                String.format(VISIT_CANCELLED_TITLE, new List<Object>{ customer }), body, visit.Id));
        }
        notify(items);
    }

    // 2. The CP Lead Approval decision on a lead Direct Sales already had
    public static void leadDecided(Set<Id> leadIds, Boolean approved) {
        List<Lead> leads = leadsWithNames(leadIds);
        if (leads.isEmpty()) {
            return;
        }
        List<Item> items = new List<Item>();
        for (Lead record : leads) {
            items.add(approved
                ? new Item(record.OwnerId, TYPE_LEAD_APPROVED,
                    String.format(LEAD_APPROVED_TITLE, new List<Object>{ record.Name }), LEAD_APPROVED_BODY, record.Id)
                : new Item(record.OwnerId, TYPE_LEAD_REJECTED,
                    String.format(LEAD_REJECTED_TITLE, new List<Object>{ record.Name }), LEAD_REJECTED_BODY, record.Id));
        }
        notify(items);
    }

    // 3. Leads lost because another channel partner completed the first site visit
    public static void leadsLostToOtherPartner(Set<Id> leadIds) {
        List<Lead> leads = leadsWithNames(leadIds);
        if (leads.isEmpty()) {
            return;
        }
        List<Item> items = new List<Item>();
        for (Lead record : leads) {
            items.add(new Item(record.OwnerId, TYPE_LEAD_LOST,
                String.format(LEAD_LOST_TITLE, new List<Object>{ record.Name }), LEAD_LOST_BODY, record.Id));
        }
        notify(items);
    }

    // 4. An executive the CP Manager decided on: their channel head (the CP Master) is told. A partner that is not an
    // executive has no channel head and nobody is notified.
    public static void executiveDecided(Set<Id> executiveAccountIds, Boolean approved) {
        if (executiveAccountIds == null || executiveAccountIds.isEmpty()) {
            return;
        }
        Map<Id, Id> headByExecutive = new Map<Id, Id>();
        Map<Id, String> nameByExecutive = new Map<Id, String>();
        for (Account executive : [
            SELECT Id, Name, Channel_Head__c FROM Account WHERE Id IN :executiveAccountIds AND Channel_Head__c != null
            WITH SYSTEM_MODE
        ]) {
            headByExecutive.put(executive.Id, executive.Channel_Head__c);
            nameByExecutive.put(executive.Id, executive.Name);
        }
        if (headByExecutive.isEmpty()) {
            return;
        }
        Map<Id, List<Id>> usersByHead = portalUsersByAccount(new Set<Id>(headByExecutive.values()));
        List<Item> items = new List<Item>();
        for (Id executiveId : headByExecutive.keySet()) {
            String name = nameByExecutive.get(executiveId);
            for (Id userId : usersOf(usersByHead, headByExecutive.get(executiveId))) {
                items.add(approved
                    ? new Item(userId, TYPE_EXECUTIVE_APPROVED,
                        String.format(EXECUTIVE_APPROVED_TITLE, new List<Object>{ name }), EXECUTIVE_APPROVED_BODY, executiveId)
                    : new Item(userId, TYPE_EXECUTIVE_REJECTED,
                        String.format(EXECUTIVE_REJECTED_TITLE, new List<Object>{ name }), EXECUTIVE_REJECTED_BODY, executiveId));
            }
        }
        notify(items);
    }

    // 5. Decided Partner Access Requests: the access window extension, and a lead's grace period. A termination is not
    // notified here (the partner's access is over and the portal shows its own screen). The requests need Id, Type__c,
    // Status__c, Requested_By__c, Account__c, Lead__c, Lead__r.Name, Extension_Days__c and New_End_Date__c.
    public static void accessRequestDecided(List<Partner_Access_Request__c> requests) {
        if (requests == null || requests.isEmpty()) {
            return;
        }
        Set<Id> accountsWithoutRequester = new Set<Id>();
        for (Partner_Access_Request__c request : requests) {
            if (request.Requested_By__c == null && request.Type__c == PartnerAccessRequestService.EXTENSION && request.Account__c != null) {
                accountsWithoutRequester.add(request.Account__c);
            }
        }
        Map<Id, List<Id>> usersByAccount = portalUsersByAccount(accountsWithoutRequester);
        List<Item> items = new List<Item>();
        for (Partner_Access_Request__c request : requests) {
            Boolean approved = request.Status__c == PartnerAccessRequestService.APPROVED;
            if (request.Type__c == PartnerAccessRequestService.EXTENSION) {
                String body = approved
                    ? String.format(EXTENSION_APPROVED_BODY, new List<Object>{ dayText(request.New_End_Date__c) })
                    : EXTENSION_REJECTED_BODY;
                for (Id userId : request.Requested_By__c != null
                        ? new List<Id>{ request.Requested_By__c } : usersOf(usersByAccount, request.Account__c)) {
                    items.add(new Item(userId, approved ? TYPE_EXTENSION_APPROVED : TYPE_EXTENSION_REJECTED,
                        approved ? EXTENSION_APPROVED_TITLE : EXTENSION_REJECTED_TITLE, body, request.Account__c));
                }
            } else if (request.Type__c == PartnerLeadFreeze.GRACE && request.Requested_By__c != null) {
                String customer = request.Lead__r == null ? '' : request.Lead__r.Name;
                Integer days = request.Extension_Days__c == null ? 0 : request.Extension_Days__c.intValue();
                items.add(new Item(request.Requested_By__c, approved ? TYPE_GRACE_APPROVED : TYPE_GRACE_REJECTED,
                    String.format(approved ? GRACE_APPROVED_TITLE : GRACE_REJECTED_TITLE, new List<Object>{ customer }),
                    approved
                        ? String.format(GRACE_APPROVED_BODY, new List<Object>{ String.valueOf(days), dayText(request.New_End_Date__c) })
                        : GRACE_REJECTED_BODY,
                    request.Lead__c));
            }
        }
        notify(items);
    }

    // =====================================================================================================
    // WRITING
    // =====================================================================================================

    // Writes these notifications for the portal users among their recipients. One that already exists unread for the
    // same user, type and record is not written again, so an approval saved twice does not show twice. A notification
    // that cannot be saved is logged: it never breaks the save it came from.
    public static void notify(List<Item> items) {
        if (items == null || items.isEmpty()) {
            return;
        }
        Set<Id> userIds = new Set<Id>();
        for (Item item : items) {
            if (item.userId != null) {
                userIds.add(item.userId);
            }
        }
        if (userIds.isEmpty()) {
            return;
        }
        partnerWebPortalLeadEditController.loadOwners(userIds);

        // What this user already has unread of the same kind for the same record
        Set<String> already = new Set<String>();
        for (Notification__c existing : [
            SELECT User__c, Notification_Type__c, Related_Record_Id__c FROM Notification__c
            WHERE User__c IN :userIds AND Notification_For__c = :CP_WEB AND Status__c != :READ
            WITH SYSTEM_MODE LIMIT 2000
        ]) {
            already.add(keyOf(existing.User__c, existing.Notification_Type__c, existing.Related_Record_Id__c));
        }

        List<Notification__c> records = new List<Notification__c>();
        Datetime now = Datetime.now();
        for (Item item : items) {
            if (item.userId == null || String.isBlank(item.title)
                    || !partnerWebPortalLeadEditController.isPartnerUser(item.userId)) {
                continue;
            }
            String key = keyOf(item.userId, item.notificationType, item.relatedRecordId);
            if (!already.add(key)) {
                continue;
            }
            records.add(new Notification__c(
                User__c = item.userId,
                Title__c = trimTo(item.title, 255),
                Body__c = item.body,
                Status__c = UNREAD,
                Notification_For__c = CP_WEB,
                Notification_Type__c = item.notificationType,
                Related_Record_Id__c = item.relatedRecordId,
                Notification_Fired_Date_Time__c = now
            ));
        }
        if (records.isEmpty()) {
            return;
        }
        written += records.size();
        for (Database.SaveResult result : Database.insert(records, false, AccessLevel.SYSTEM_MODE)) {
            if (result.isSuccess()) {
                saved++;
            } else {
                System.debug(LoggingLevel.ERROR, 'Partner portal notification not saved: ' + result.getErrors());
            }
        }
    }

    // =====================================================================================================
    // HELPERS
    // =====================================================================================================

    // The leads with the names the bell shows; read here so that no caller has to carry Name through trigger context
    private static List<Lead> leadsWithNames(Set<Id> leadIds) {
        if (leadIds == null || leadIds.isEmpty()) {
            return new List<Lead>();
        }
        return [SELECT Id, OwnerId, Name FROM Lead WHERE Id IN :leadIds WITH SYSTEM_MODE];
    }

    private static String keyOf(Id userId, String notificationType, String recordId) {
        return String.valueOf(userId) + '|' + notificationType + '|' + (recordId == null ? '' : recordId);
    }

    // The active portal users of these accounts (the account's own, not its executives')
    private static Map<Id, List<Id>> portalUsersByAccount(Set<Id> accountIds) {
        Map<Id, List<Id>> usersByAccount = new Map<Id, List<Id>>();
        if (accountIds == null || accountIds.isEmpty()) {
            return usersByAccount;
        }
        for (User person : [
            SELECT Id, Contact.AccountId FROM User
            WHERE ContactId != null AND IsActive = true AND Contact.AccountId IN :accountIds
            WITH SYSTEM_MODE
        ]) {
            Id accountId = person.Contact.AccountId;
            if (!usersByAccount.containsKey(accountId)) {
                usersByAccount.put(accountId, new List<Id>());
            }
            usersByAccount.get(accountId).add(person.Id);
        }
        return usersByAccount;
    }

    private static List<Id> usersOf(Map<Id, List<Id>> usersByAccount, Id accountId) {
        return accountId != null && usersByAccount.containsKey(accountId) ? usersByAccount.get(accountId) : new List<Id>();
    }

    private static String dayText(Date day) {
        return day == null ? 'the agreed date' : Datetime.newInstance(day, Time.newInstance(0, 0, 0, 0)).format('d MMM yyyy');
    }

    private static String trimTo(String text, Integer length) {
        return text != null && text.length() > length ? text.substring(0, length) : text;
    }

    private static AuraHandledException userError(String message) {
        AuraHandledException error = new AuraHandledException(message);
        error.setMessage(message);
        return error;
    }
}