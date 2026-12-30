// The Partner Portal's notifications (PartnerPortalNotifier): the bell shows the logged-in partner their own unread
// decisions, the five portal events each write one, a decision saved twice is not shown twice, and internal users get
// none.
@isTest
private class PartnerPortalNotifierTest {

    private static Integer leadCount = 0;

    private static void useSetting() {
        Partner_Portal_Setting__mdt setting = new Partner_Portal_Setting__mdt(
            Visit_Status__c = 'Upcoming',
            Visit_Request_Status__c = 'Requested',
            Visit_Rejected_Status__c = 'Rejected',
            Open_Visit_Statuses__c = 'Upcoming',
            Completed_Visit_Status__c = 'Completed',
            Cancelled_Visit_Status__c = 'Cancelled',
            CP_Lead_Lost_Status__c = 'Site Visit Done by Other Agent'
        );
        PartnerSiteVisitService.setting = setting;
        PartnerVisitReminders.setting = setting;
        PartnerLeadFreeze.setting = setting;
        LeadLogicController.portalSetting = setting;
    }

    private static Id accountOf(User portalUser) {
        return [SELECT Contact.AccountId FROM User WHERE Id = :portalUser.Id].Contact.AccountId;
    }

    private static Lead leadOf(Id channelPartnerId, Id ownerId, Id projectId) {
        leadCount++;
        Lead record = new Lead(LastName = 'Notice Buyer ' + leadCount, Company = 'Notice Holdings ' + leadCount,
            Phone = '07712388' + String.valueOf(leadCount).leftPad(2, '0'), Email = 'notice.buyer' + leadCount + '@example.com',
            LeadSource = 'Channel Partner', Lead_Sub_Source__c = 'Channel Partner',
            Budget_Aligned__c = 'Matching Budget', Project__c = projectId,
            Channel_Partner__c = channelPartnerId, OwnerId = ownerId);
        insert record;
        return [SELECT Id, Name, OwnerId, Project__c FROM Lead WHERE Id = :record.Id];
    }

    private static Notification__c noticeFor(Id userId, String notificationType, String channel) {
        return new Notification__c(User__c = userId, Title__c = 'A title', Body__c = 'A body',
            Status__c = 'Unread', Notification_For__c = channel, Notification_Type__c = notificationType);
    }

    // The bell shows the partner their own unread notifications of the CP Web channel, and nobody else's
    @isTest
    static void theAgentSeesOnlyTheirOwnCpWebNotifications() {
        User partner = PartnerPortalTestUser.create();
        User other = PartnerPortalTestUser.createExecutiveOf(accountOf(partner));
        Notification__c mine = noticeFor(partner.Id, PartnerPortalNotifier.TYPE_LEAD_APPROVED, PartnerPortalNotifier.CP_WEB);
        Notification__c read = noticeFor(partner.Id, PartnerPortalNotifier.TYPE_LEAD_REJECTED, PartnerPortalNotifier.CP_WEB);
        read.Status__c = 'Read';
        Notification__c mobile = noticeFor(partner.Id, PartnerPortalNotifier.TYPE_LEAD_LOST, 'Mobile App');
        Notification__c theirs = noticeFor(other.Id, PartnerPortalNotifier.TYPE_LEAD_APPROVED, PartnerPortalNotifier.CP_WEB);
        insert new List<Notification__c>{ mine, read, mobile, theirs };

        PartnerPortalNotifier.Notices notices;
        System.runAs(partner) {
            notices = PartnerPortalNotifier.getNotifications();
        }
        Set<Id> shown = new Set<Id>();
        for (PartnerPortalNotifier.Notice notice : notices.items) {
            shown.add(notice.id);
        }
        System.assertEquals(new Set<Id>{ mine.Id, read.Id }, shown, 'Only this partner\'s CP Web notifications');
        System.assertEquals(1, notices.unreadCount, 'Only the unread one counts');
    }

    // Marking read: the partner's own notification turns Read and the count drops; another partner's is left alone
    @isTest
    static void markingReadOnlyTouchesTheirOwn() {
        User partner = PartnerPortalTestUser.create();
        User other = PartnerPortalTestUser.createExecutiveOf(accountOf(partner));
        Notification__c mine = noticeFor(partner.Id, PartnerPortalNotifier.TYPE_LEAD_APPROVED, PartnerPortalNotifier.CP_WEB);
        Notification__c theirs = noticeFor(other.Id, PartnerPortalNotifier.TYPE_LEAD_APPROVED, PartnerPortalNotifier.CP_WEB);
        insert new List<Notification__c>{ mine, theirs };

        PartnerPortalNotifier.Notices after;
        System.runAs(partner) {
            after = PartnerPortalNotifier.markRead(new List<Id>{ mine.Id, theirs.Id });
        }
        System.assertEquals(0, after.unreadCount, 'Their own is read now');
        System.assertEquals('Read', [SELECT Status__c FROM Notification__c WHERE Id = :mine.Id].Status__c);
        System.assertEquals('Unread', [SELECT Status__c FROM Notification__c WHERE Id = :theirs.Id].Status__c,
            'Another partner\'s notification is not touched');
    }

    // A request the CP Executive passed up tells the agent it is now with the CP Manager, without calling it rejected
    @isTest
    static void anEscalatedVisitTellsTheAgentItIsWithTheManager() {
        useSetting();
        User partner = PartnerPortalTestUser.create();
        Project__c project = TestRecordDefaults.project('Notice Project', true);
        insert project;
        Lead record = leadOf(accountOf(partner), partner.Id, project.Id);
        Visit__c visit = new Visit__c(Lead__c = record.Id, Project__c = project.Id, Visit_Date__c = Date.today().addDays(4),
            Status__c = 'Requested', OwnerId = partner.Id);
        insert visit;

        Test.startTest();
        PartnerPortalNotifier.visitsEscalated([
            SELECT Id, OwnerId, Visit_Date__c, Lead__r.Name, Project__r.Name FROM Visit__c WHERE Id = :visit.Id
        ]);
        Test.stopTest();

        Notification__c saved = [
            SELECT User__c, Title__c, Body__c, Status__c, Related_Record_Id__c
            FROM Notification__c WHERE Notification_Type__c = :PartnerPortalNotifier.TYPE_VISIT_WITH_MANAGER
        ];
        System.assertEquals(partner.Id, saved.User__c, 'The partner who asked for the visit');
        System.assertEquals(visit.Id, saved.Related_Record_Id__c);
        System.assertEquals('Unread', saved.Status__c);
        System.assert(saved.Title__c.contains(record.Name), 'The customer is named: ' + saved.Title__c);
        System.assert(saved.Body__c.contains('CP Manager'), 'It says who has it now: ' + saved.Body__c);
        System.assert(!saved.Body__c.containsIgnoreCase('rejected'), 'Nothing is decided yet: ' + saved.Body__c);
    }

    // An approved site visit tells the agent it is confirmed, with the project, date and time
    @isTest
    static void anApprovedVisitNotifiesTheAgent() {
        useSetting();
        User partner = PartnerPortalTestUser.create();
        Project__c project = TestRecordDefaults.project('Notice Project', true);
        insert project;
        Lead record = leadOf(accountOf(partner), partner.Id, project.Id);
        Visit__c visit = new Visit__c(Lead__c = record.Id, Project__c = project.Id, Visit_Date__c = Date.today().addDays(3),
            Visit_Time__c = Time.newInstance(10, 0, 0, 0), Status__c = 'Upcoming', OwnerId = partner.Id);
        insert visit;

        Test.startTest();
        PartnerPortalNotifier.visitsApproved([
            SELECT Id, OwnerId, Visit_Date__c, Visit_Time__c, Lead__r.Name, Project__r.Name
            FROM Visit__c WHERE Id = :visit.Id
        ]);
        Test.stopTest();

        Notification__c saved = [
            SELECT User__c, Title__c, Body__c, Status__c, Notification_For__c, Related_Record_Id__c
            FROM Notification__c WHERE Notification_Type__c = :PartnerPortalNotifier.TYPE_VISIT_APPROVED
        ];
        System.assertEquals(partner.Id, saved.User__c, 'The partner who asked for the visit');
        System.assertEquals(PartnerPortalNotifier.CP_WEB, saved.Notification_For__c);
        System.assertEquals('Unread', saved.Status__c);
        System.assertEquals(visit.Id, saved.Related_Record_Id__c);
        System.assert(saved.Title__c.contains(record.Name), 'The customer is named: ' + saved.Title__c);
        System.assert(saved.Body__c.contains('confirmed'), 'It says the visit is confirmed: ' + saved.Body__c);
    }

    // A site visit that will not happen: the partner who asked is told, with the reason and a link to Site Visits
    @isTest
    static void aVisitNotApprovedNotifiesTheAgent() {
        useSetting();
        User partner = PartnerPortalTestUser.create();
        Project__c project = TestRecordDefaults.project('Notice Project', true);
        insert project;
        Lead record = leadOf(accountOf(partner), partner.Id, project.Id);
        Visit__c visit = new Visit__c(Lead__c = record.Id, Project__c = project.Id, Visit_Date__c = Date.today().addDays(3),
            Status__c = 'Rejected', OwnerId = partner.Id);
        insert visit;
        List<Visit__c> visits = [SELECT Id, OwnerId, Visit_Date__c, Lead__r.Name, Project__r.Name FROM Visit__c WHERE Id = :visit.Id];

        Test.startTest();
        PartnerPortalNotifier.visitsCancelled(visits, new Map<Id, String>{ visit.Id => 'The slot was full' });
        Test.stopTest();

        Notification__c saved = [
            SELECT User__c, Title__c, Body__c, Status__c, Notification_For__c, Notification_Type__c, Related_Record_Id__c
            FROM Notification__c WHERE Notification_Type__c = :PartnerPortalNotifier.TYPE_VISIT_CANCELLED
        ];
        System.assertEquals(partner.Id, saved.User__c, 'The partner who asked for the visit');
        System.assertEquals(PartnerPortalNotifier.CP_WEB, saved.Notification_For__c);
        System.assertEquals('Unread', saved.Status__c);
        System.assertEquals(visit.Id, saved.Related_Record_Id__c);
        System.assert(saved.Title__c.contains(record.Name), 'The customer is named: ' + saved.Title__c);
        System.assert(saved.Body__c.contains('The slot was full'), 'The reason is given: ' + saved.Body__c);

        PartnerPortalNotifier.Notices notices;
        System.runAs(partner) {
            notices = PartnerPortalNotifier.getNotifications();
        }
        System.assertEquals(1, notices.items.size());
        System.assertEquals('siteVisits', notices.items[0].page, 'It opens the Site Visits page');
    }

    // The CP Lead Approval decision reaches the agent who submitted the lead, and the same decision twice shows once
    @isTest
    static void theLeadDecisionNotifiesTheAgentOnce() {
        useSetting();
        User partner = PartnerPortalTestUser.create();
        Project__c project = TestRecordDefaults.project('Notice Project', true);
        insert project;
        Lead approved = leadOf(accountOf(partner), partner.Id, project.Id);
        Lead rejected = leadOf(accountOf(partner), partner.Id, project.Id);

        Test.startTest();
        PartnerPortalNotifier.leadDecided(new Set<Id>{ approved.Id }, true);
        PartnerPortalNotifier.leadDecided(new Set<Id>{ rejected.Id }, false);
        // The approval saved again must not notify again
        PartnerPortalNotifier.leadDecided(new Set<Id>{ approved.Id }, true);
        Test.stopTest();

        System.assertEquals(1, [SELECT COUNT() FROM Notification__c WHERE Notification_Type__c = :PartnerPortalNotifier.TYPE_LEAD_APPROVED],
            'An approval saved twice is notified once');
        Notification__c no = [SELECT User__c, Title__c, Related_Record_Id__c FROM Notification__c
            WHERE Notification_Type__c = :PartnerPortalNotifier.TYPE_LEAD_REJECTED];
        System.assertEquals(partner.Id, no.User__c);
        System.assertEquals(rejected.Id, no.Related_Record_Id__c);

        PartnerPortalNotifier.Notices notices;
        System.runAs(partner) {
            notices = PartnerPortalNotifier.getNotifications();
        }
        System.assertEquals(2, notices.unreadCount);
        System.assertEquals('leads', notices.items[0].page, 'It opens the Leads page');
    }

    // A lead lost because another channel partner completed the first site visit
    @isTest
    static void aLeadLostToAnotherPartnerNotifiesItsAgent() {
        useSetting();
        User partner = PartnerPortalTestUser.create();
        Project__c project = TestRecordDefaults.project('Notice Project', true);
        insert project;
        Lead record = leadOf(accountOf(partner), partner.Id, project.Id);

        Test.startTest();
        PartnerPortalNotifier.leadsLostToOtherPartner(new Set<Id>{ record.Id });
        Test.stopTest();

        Notification__c saved = [SELECT User__c, Title__c, Related_Record_Id__c FROM Notification__c
            WHERE Notification_Type__c = :PartnerPortalNotifier.TYPE_LEAD_LOST];
        System.assertEquals(partner.Id, saved.User__c);
        System.assertEquals(record.Id, saved.Related_Record_Id__c);
        System.assert(saved.Title__c.contains(record.Name), 'The customer is named');
    }

    // An executive decided on: their channel head is told. A partner without a channel head notifies nobody.
    @isTest
    static void anExecutiveDecisionNotifiesTheChannelHead() {
        User head = PartnerPortalTestUser.create();
        Id headAccountId = accountOf(head);
        Account executive = new Account(Name = 'Notice Executive', Channel_Head__c = headAccountId,
            RecordTypeId = partnerPortalRegistrationController.partnerRecordTypeId());
        Account onItsOwn = new Account(Name = 'Notice Direct Partner',
            RecordTypeId = partnerPortalRegistrationController.partnerRecordTypeId());
        insert new List<Account>{ executive, onItsOwn };

        Test.startTest();
        PartnerPortalNotifier.executiveDecided(new Set<Id>{ executive.Id }, true);
        PartnerPortalNotifier.executiveDecided(new Set<Id>{ onItsOwn.Id }, false);
        Test.stopTest();

        List<Notification__c> saved = [SELECT User__c, Title__c, Notification_Type__c, Related_Record_Id__c FROM Notification__c];
        System.assertEquals(1, saved.size(), 'Only the executive has a channel head to tell');
        System.assertEquals(head.Id, saved[0].User__c, 'The CP Master is told');
        System.assertEquals(PartnerPortalNotifier.TYPE_EXECUTIVE_APPROVED, saved[0].Notification_Type__c);
        System.assertEquals(executive.Id, saved[0].Related_Record_Id__c);
        System.assert(saved[0].Title__c.contains('Notice Executive'), 'The executive is named');
    }

    // A decided Partner Access Request: the access extension, and a lead's grace period
    @isTest
    static void theAccessRequestDecisionNotifiesWhoAsked() {
        useSetting();
        User partner = PartnerPortalTestUser.create();
        Id partnerAccountId = accountOf(partner);
        Project__c project = TestRecordDefaults.project('Notice Project', true);
        insert project;
        Lead record = leadOf(partnerAccountId, partner.Id, project.Id);
        Date newEnd = Date.today().addDays(30);
        Partner_Access_Request__c extension = new Partner_Access_Request__c(Account__c = partnerAccountId,
            Type__c = PartnerAccessRequestService.EXTENSION, Status__c = PartnerAccessRequestService.APPROVED,
            Requested_By__c = partner.Id, Extension_Days__c = 30, New_End_Date__c = newEnd, Reason__c = 'More time');
        Partner_Access_Request__c grace = new Partner_Access_Request__c(Account__c = partnerAccountId,
            Type__c = PartnerLeadFreeze.GRACE, Status__c = PartnerAccessRequestService.REJECTED,
            Requested_By__c = partner.Id, Extension_Days__c = 15, Lead__c = record.Id, Reason__c = 'Customer travelling');
        insert new List<Partner_Access_Request__c>{ extension, grace };

        Test.startTest();
        PartnerPortalNotifier.accessRequestDecided([
            SELECT Id, Type__c, Status__c, Requested_By__c, Account__c, Lead__c, Lead__r.Name, Extension_Days__c, New_End_Date__c
            FROM Partner_Access_Request__c WHERE Id IN :new List<Id>{ extension.Id, grace.Id }
        ]);
        Test.stopTest();

        Notification__c extended = [SELECT User__c, Body__c, Related_Record_Id__c FROM Notification__c
            WHERE Notification_Type__c = :PartnerPortalNotifier.TYPE_EXTENSION_APPROVED];
        System.assertEquals(partner.Id, extended.User__c);
        System.assertEquals(partnerAccountId, extended.Related_Record_Id__c, 'The extension is about the partner account');
        Notification__c refused = [SELECT User__c, Title__c, Related_Record_Id__c FROM Notification__c
            WHERE Notification_Type__c = :PartnerPortalNotifier.TYPE_GRACE_REJECTED];
        System.assertEquals(record.Id, refused.Related_Record_Id__c, 'The grace period is about the lead');
        System.assert(refused.Title__c.contains(record.Name), 'The customer is named');
    }

    // Internal users get no portal notification: the bell belongs to the partners
    @isTest
    static void anInternalUserIsNotNotified() {
        Test.startTest();
        PartnerPortalNotifier.notify(new List<PartnerPortalNotifier.Item>{
            new PartnerPortalNotifier.Item(UserInfo.getUserId(), PartnerPortalNotifier.TYPE_LEAD_APPROVED, 'A title', 'A body', null),
            new PartnerPortalNotifier.Item(null, PartnerPortalNotifier.TYPE_LEAD_APPROVED, 'No recipient', 'A body', null)
        });
        Test.stopTest();
        System.assertEquals(0, [SELECT COUNT() FROM Notification__c], 'Nothing is written for an internal user');
    }
}