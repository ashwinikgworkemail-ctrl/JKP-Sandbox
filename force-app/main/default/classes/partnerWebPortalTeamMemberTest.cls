@isTest
private class partnerWebPortalTeamMemberTest {

    // Refuses the folder, so the folder job of the test project ends quietly
    private class SharePointMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setStatusCode(503);
            res.setBody('{"error":{"code":"serviceNotAvailable"}}');
            return res;
        }
    }

    private static void useSharePoint() {
        SharePointService.testDriveId = 'test-drive';
        Test.setMock(HttpCalloutMock.class, new SharePointMock());
    }

    // Bookings as the org's Default setting counts them: the stages after SPA Signing, except Cancelled
    private static void countBookingsAfterSpaSigning() {
        partnerWebPortalMyTeamController.setting = new Partner_Portal_Setting__mdt(
            Bookings_After_Stage__c = 'SPA Signing', Stages_Not_Counted_As_Bookings__c = 'Cancelled');
    }

    // Whatever the Budget Aligned picklist holds in this org: its values are changed in Setup from time to time
    private static String budgetAligned() {
        for (Schema.PicklistEntry entry : Lead.Budget_Aligned__c.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                return entry.getValue();
            }
        }
        return null;
    }

    private static Integer leadCount = 0;

    // A lead queue, so test leads get no assignment email, task or history
    private static Id leadQueue() {
        Group queue = new Group(Name = 'Team Member Test Leads', Type = 'Queue');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert queue;
            insert new QueueSobject(QueueId = queue.Id, SobjectType = 'Lead');
        }
        return queue.Id;
    }

    // Leads of the channel partner, each with its own phone so none is a duplicate. The project is set on the insert,
    // which one org makes mandatory, and again afterwards, because a before-save flow of the other blanks it on create.
    private static List<Lead> leadsOf(Id channelPartnerId, Integer howMany, Id projectId, Id queueId) {
        List<Lead> leads = new List<Lead>();
        for (Integer i = 0; i < howMany; i++) {
            leadCount++;
            leads.add(new Lead(LastName = 'Buyer ' + leadCount, Company = 'Team Member Test',
                Phone = '07712347' + String.valueOf(leadCount).leftPad(2, '0'), LeadSource = 'Channel Partner',
                Lead_Sub_Source__c = 'Channel Partner', Budget_Aligned__c = budgetAligned(), Channel_Partner__c = channelPartnerId, OwnerId = queueId,
                Project__c = projectId, Email = 'member' + leadCount + '@example.com'));
        }
        insert leads;
        List<Lead> withProject = new List<Lead>();
        for (Lead saved : leads) {
            withProject.add(new Lead(Id = saved.Id, Project__c = projectId));
        }
        update withProject;
        return leads;
    }

    // Converts the lead; its opportunity gets the stage, the project and the lead's Channel Partner
    private static void convert(Lead customer, String stage, Id projectId, Decimal amount) {
        // Salesforce converts only a lead a user owns, and these are created in a queue
        update new Lead(Id = customer.Id, OwnerId = UserInfo.getUserId());
        Database.LeadConvert conversion = new Database.LeadConvert();
        conversion.setLeadId(customer.Id);
        conversion.setConvertedStatus([SELECT MasterLabel FROM LeadStatus WHERE IsConverted = true LIMIT 1].MasterLabel);
        Database.LeadConvertResult result = Database.convertLead(conversion);
        update new Opportunity(Id = result.getOpportunityId(), StageName = stage, Project__c = projectId,
            Total_Amount_Including_Tax__c = amount, Channel_Partner__c = customer.Channel_Partner__c);
    }

    private static Opportunity bookingOf(Id channelPartnerId, String stage, Id projectId) {
        return new Opportunity(Name = 'Team Member ' + stage, StageName = stage, CloseDate = Date.today().addDays(30),
            Channel_Partner__c = channelPartnerId, Project__c = projectId);
    }

    private static Id newProject(String name) {
        Project__c project = TestRecordDefaults.project(name, true);
        insert project;
        return project.Id;
    }

    private static partnerWebPortalTeamMember.MemberDetail detailAs(User head, Id accountId) {
        partnerWebPortalTeamMember.MemberDetail view;
        System.runAs(head) {
            view = partnerWebPortalTeamMember.getTeamMember(accountId);
        }
        return view;
    }

    // The whole page of one executive: who they are, the leads they brought and how many converted, their site visits
    // and their bookings. Another team's figures never reach it.
    @isTest
    static void showsOneExecutivesOwnFigures() {
        useSharePoint();
        countBookingsAfterSpaSigning();
        User head = PartnerPortalTestUser.create();
        Id headAccountId = [SELECT Contact.AccountId FROM User WHERE Id = :head.Id].Contact.AccountId;
        Id channelPartnerType = partnerPortalRegistrationController.partnerRecordTypeId();
        Account amal = new Account(Name = 'Amal Perera', RecordTypeId = channelPartnerType, Channel_Head__c = headAccountId);
        Account other = new Account(Name = 'Other Executive', RecordTypeId = channelPartnerType, Channel_Head__c = headAccountId);
        insert new List<Account>{ amal, other };
        Id projectId = newProject('Team Member Test Project');
        Id queueId = leadQueue();

        List<Lead> theirs = leadsOf(amal.Id, 3, projectId, queueId);
        leadsOf(other.Id, 2, projectId, queueId);
        insert new List<Visit__c>{
            new Visit__c(Channel_Partner__c = amal.Id, Status__c = 'Completed'),
            new Visit__c(Lead__c = theirs[1].Id, Status__c = 'Upcoming'),
            new Visit__c(Channel_Partner__c = other.Id, Status__c = 'Completed')
        };
        insert new List<Opportunity>{
            bookingOf(amal.Id, 'Handover', projectId),
            bookingOf(amal.Id, 'Cancelled', projectId),
            bookingOf(other.Id, 'Handover', projectId)
        };

        Test.startTest();
        partnerWebPortalTeamMember.MemberDetail view = detailAs(head, amal.Id);
        Test.stopTest();

        System.assertNotEquals(null, view, 'The head opens their own executive');
        System.assertEquals('Amal Perera', view.name);
        System.assertEquals('Executive', view.role, 'Every team member is shown as an Executive');
        System.assertEquals('AP', view.initials);
        System.assertEquals(null, view.photoUrl, 'No picture uploaded, so the initials show instead');
        System.assertEquals(3, view.totalLeads, 'Their own leads, not the other executive\'s');
        System.assertEquals(0, view.converted, 'None converted yet');
        System.assertEquals(2, view.siteVisits, 'Their own visit and their lead\'s');
        System.assertEquals(1, view.totalBookings, 'After SPA Signing, without the cancelled one');
    }

    // Converted leads project by project, busiest first, each with its share of the whole
    @isTest
    static void showsConvertedLeadsProjectByProject() {
        useSharePoint();
        countBookingsAfterSpaSigning();
        User head = PartnerPortalTestUser.create();
        Id headAccountId = [SELECT Contact.AccountId FROM User WHERE Id = :head.Id].Contact.AccountId;
        Account amal = new Account(Name = 'Amal Perera',
            RecordTypeId = partnerPortalRegistrationController.partnerRecordTypeId(), Channel_Head__c = headAccountId);
        insert amal;
        Id kingsland = newProject('JK Kingsland');
        Id sleek = newProject('Sleek Residences');
        insert new List<Project_Access__c>{
            new Project_Access__c(Account__c = amal.Id, Project__c = kingsland),
            new Project_Access__c(Account__c = amal.Id, Project__c = sleek)
        };
        Id queueId = leadQueue();
        List<Lead> atKingsland = leadsOf(amal.Id, 3, kingsland, queueId);
        List<Lead> atSleek = leadsOf(amal.Id, 2, sleek, queueId);

        // Each conversion runs the lead, opportunity and task automation (about 25 queries), so half of them go before
        // Test.startTest to keep the page's own queries within one transaction's limit
        convert(atKingsland[0], 'Handover', kingsland, 1000);
        convert(atKingsland[1], 'Handover', kingsland, 1000);

        Test.startTest();
        convert(atKingsland[2], 'Handover', kingsland, 1000);
        convert(atSleek[0], 'Handover', sleek, 1000);
        partnerWebPortalTeamMember.MemberDetail view = detailAs(head, amal.Id);
        Test.stopTest();

        System.assertEquals(5, view.totalLeads, 'Converted leads are still their leads');
        System.assertEquals(4, view.converted);
        System.assertEquals(2, view.projects.size(), 'Both projects they were given: ' + view.projects);
        System.assertEquals('JK Kingsland', view.projects[0].name, 'The busiest project first');
        System.assertEquals(3, view.projects[0].converted);
        System.assertEquals(75, view.projects[0].share);
        System.assertEquals('75% contribution', view.projects[0].shareText);
        System.assertEquals('Sleek Residences', view.projects[1].name);
        System.assertEquals(1, view.projects[1].converted);
        System.assertEquals(25, view.projects[1].share);
    }

    // The executive's own portal notifications, newest first and never more than five
    @isTest
    static void showsTheExecutivesLatestNotifications() {
        useSharePoint();
        countBookingsAfterSpaSigning();
        User head = PartnerPortalTestUser.create();
        Id headAccountId = [SELECT Contact.AccountId FROM User WHERE Id = :head.Id].Contact.AccountId;
        User executive = PartnerPortalTestUser.createExecutiveOf(headAccountId);
        Id executiveAccountId = [SELECT Contact.AccountId FROM User WHERE Id = :executive.Id].Contact.AccountId;

        List<Notification__c> notes = new List<Notification__c>();
        for (Integer i = 0; i < 7; i++) {
            notes.add(new Notification__c(User__c = executive.Id, Notification_For__c = PartnerPortalNotifier.CP_WEB,
                Title__c = 'Booking Confirmed ' + i, Body__c = 'Lead: Mr. Adish Jain',
                Notification_Fired_Date_Time__c = Datetime.now().addHours(-i)));
        }
        // One of the head's own, which is not this executive's activity
        notes.add(new Notification__c(User__c = head.Id, Notification_For__c = PartnerPortalNotifier.CP_WEB,
            Title__c = 'The head\'s own', Body__c = 'Not the executive\'s'));
        insert notes;

        Test.startTest();
        partnerWebPortalTeamMember.MemberDetail view = detailAs(head, executiveAccountId);
        Test.stopTest();

        System.assertEquals(5, view.activity.size(), 'The latest five: ' + view.activity);
        System.assertEquals('Booking Confirmed 0', view.activity[0].title, 'Newest first');
        System.assertEquals('Lead: Mr. Adish Jain', view.activity[0].body);
        System.assertEquals('Just now', view.activity[0].ago);
        System.assertEquals('1h Ago', view.activity[1].ago);
        for (partnerWebPortalTeamMember.ActivityRow note : view.activity) {
            System.assertNotEquals('The head\'s own', note.title, 'Only the executive\'s notifications');
        }
    }

    // Short of the project's target, the box shows the rung they are on and what is left to the better rate
    @isTest
    static void showsHowFarTheExecutiveIsFromTheProjectsTarget() {
        useSharePoint();
        countBookingsAfterSpaSigning();
        CommissionTestData.useCatalog();
        User head = PartnerPortalTestUser.create();
        Id headAccountId = [SELECT Contact.AccountId FROM User WHERE Id = :head.Id].Contact.AccountId;
        Account amal = new Account(Name = 'Amal Perera',
            RecordTypeId = partnerPortalRegistrationController.partnerRecordTypeId(), Channel_Head__c = headAccountId);
        insert amal;
        Id projectId = newProject('Skyline Heights');
        insert new Project_Access__c(Account__c = amal.Id, Project__c = projectId);
        targetOf(projectId, 10, 'Units', 3, 4);
        insert new List<Opportunity>{
            bookingOf(amal.Id, 'Handover', projectId),
            bookingOf(amal.Id, 'Handover', projectId),
            bookingOf(amal.Id, 'Handover', projectId)
        };

        Test.startTest();
        partnerWebPortalTeamMember.MemberDetail view = detailAs(head, amal.Id);
        Test.stopTest();

        System.assertEquals(true, view.incentive.available, 'The box found a target: ' + view.incentive.message);
        System.assertEquals(3, view.incentive.bookings);
        System.assertEquals('Slab 1 of 2 reached', view.incentive.headline, 'A project has two rates, not four');
        System.assertEquals('Skyline Heights', view.incentive.projectName);
        System.assertEquals('3% base commission', view.incentive.rateText);
        System.assertEquals('PROGRESS TO 4%', view.incentive.progressLabel);
        System.assertEquals(30, view.incentive.progress);
        System.assertEquals('7 more bookings to reach 4%', view.incentive.footer);
    }

    // At the target the executive is on the exceed rate, and the bar is full
    @isTest
    static void saysTheTargetIsMetOnceTheExecutiveReachesIt() {
        useSharePoint();
        countBookingsAfterSpaSigning();
        CommissionTestData.useCatalog();
        User head = PartnerPortalTestUser.create();
        Id headAccountId = [SELECT Contact.AccountId FROM User WHERE Id = :head.Id].Contact.AccountId;
        Account amal = new Account(Name = 'Amal Perera',
            RecordTypeId = partnerPortalRegistrationController.partnerRecordTypeId(), Channel_Head__c = headAccountId);
        insert amal;
        Id projectId = newProject('Skyline Heights');
        insert new Project_Access__c(Account__c = amal.Id, Project__c = projectId);
        targetOf(projectId, 2, 'Units', 3, 4);
        insert new List<Opportunity>{
            bookingOf(amal.Id, 'Handover', projectId),
            bookingOf(amal.Id, 'Handover', projectId)
        };

        Test.startTest();
        partnerWebPortalTeamMember.MemberDetail view = detailAs(head, amal.Id);
        Test.stopTest();

        System.assertEquals(true, view.incentive.available, 'The box found a target: ' + view.incentive.message);
        System.assertEquals('Slab 2 of 2 reached', view.incentive.headline);
        System.assertEquals('4% exceed commission', view.incentive.rateText);
        System.assertEquals(100, view.incentive.progress);
        System.assertEquals('TARGET OF 2 MET', view.incentive.progressLabel);
        System.assertEquals('Every sale from here earns 4%', view.incentive.footer);
    }

    // The channel partner's completed contract for the project names both rates: the executive is shown those, as the
    // commission engine prices them. A contract for another project changes nothing here.
    @isTest
    static void thePartnersOwnContractRatesOutrankTheProjects() {
        useSharePoint();
        countBookingsAfterSpaSigning();
        CommissionTestData.useCatalog();
        User head = PartnerPortalTestUser.create();
        Id headAccountId = [SELECT Contact.AccountId FROM User WHERE Id = :head.Id].Contact.AccountId;
        Account amal = new Account(Name = 'Amal Perera',
            RecordTypeId = partnerPortalRegistrationController.partnerRecordTypeId(), Channel_Head__c = headAccountId);
        insert amal;
        Id projectId = newProject('Skyline Heights');
        insert new Project_Access__c(Account__c = amal.Id, Project__c = projectId);
        targetOf(projectId, 10, 'Units', 3, 4);
        Id otherProjectId = newProject('Other Heights');
        insert new List<Contract>{
            new Contract(AccountId = headAccountId, Project__c = projectId, Status = 'Draft', StartDate = Date.today().addDays(-30),
                ContractTerm = 12, Contract_Stage__c = 'Completed', Signed_On__c = Date.today().addDays(-20),
                Contract_Start__c = Date.today().addDays(-30), Contract_End__c = Date.today().addDays(335),
                Commission_Current_Rate__c = 5, Commission_Exceed_Rate__c = 6),
            new Contract(AccountId = headAccountId, Project__c = otherProjectId, Status = 'Draft', StartDate = Date.today().addDays(-10),
                ContractTerm = 12, Contract_Stage__c = 'Completed', Signed_On__c = Date.today().addDays(-5),
                Contract_Start__c = Date.today().addDays(-10), Contract_End__c = Date.today().addDays(355),
                Commission_Current_Rate__c = 9, Commission_Exceed_Rate__c = 9)
        };

        Test.startTest();
        partnerWebPortalTeamMember.MemberDetail view = detailAs(head, amal.Id);
        Test.stopTest();

        System.assertEquals(true, view.incentive.available, 'The box found a target: ' + view.incentive.message);
        System.assertEquals('5% base commission', view.incentive.rateText, 'The contract\'s rate, not the project\'s 3%');
        System.assertEquals('10 more bookings to reach 6%', view.incentive.footer);
    }

    // Without projects, or with projects that have no channel partner target, the box says so rather than guessing
    @isTest
    static void saysWhenThereIsNoTargetToShow() {
        useSharePoint();
        countBookingsAfterSpaSigning();
        User head = PartnerPortalTestUser.create();
        Id headAccountId = [SELECT Contact.AccountId FROM User WHERE Id = :head.Id].Contact.AccountId;
        Id channelPartnerType = partnerPortalRegistrationController.partnerRecordTypeId();
        Account noProjects = new Account(Name = 'No Projects', RecordTypeId = channelPartnerType, Channel_Head__c = headAccountId);
        Account noTarget = new Account(Name = 'No Target', RecordTypeId = channelPartnerType, Channel_Head__c = headAccountId);
        insert new List<Account>{ noProjects, noTarget };
        Id projectId = newProject('Project Without Commission');
        insert new Project_Access__c(Account__c = noTarget.Id, Project__c = projectId);

        Test.startTest();
        partnerWebPortalTeamMember.MemberDetail without = detailAs(head, noProjects.Id);
        partnerWebPortalTeamMember.MemberDetail unset = detailAs(head, noTarget.Id);
        Test.stopTest();

        System.assertEquals(false, without.incentive.available);
        System.assertEquals(partnerWebPortalTeamMember.NO_PROJECTS, without.incentive.message);
        System.assertEquals(0, without.incentive.bookings);
        System.assertEquals(false, unset.incentive.available);
        System.assertEquals(partnerWebPortalTeamMember.NO_TARGET, unset.incentive.message);
        System.assertEquals(1, unset.projects.size(), 'The project they were given, waiting for its first conversion');
        System.assertEquals(0, unset.projects[0].converted);
        System.assertEquals(0, unset.activity.size(), 'The executive has no portal user yet');
    }

    // Nobody can open a team member who is not theirs: another head's executive, the head themselves, an account that
    // is not a channel partner, or an executive asking for anyone at all
    @isTest
    static void refusesAnAccountThatIsNotOnTheHeadsTeam() {
        useSharePoint();
        countBookingsAfterSpaSigning();
        User head = PartnerPortalTestUser.create();
        Id headAccountId = [SELECT Contact.AccountId FROM User WHERE Id = :head.Id].Contact.AccountId;
        Id channelPartnerType = partnerPortalRegistrationController.partnerRecordTypeId();
        Account otherHead = new Account(Name = 'Other Head', RecordTypeId = channelPartnerType);
        insert otherHead;
        Account outsider = new Account(Name = 'Another Teams Executive', RecordTypeId = channelPartnerType,
            Channel_Head__c = otherHead.Id);
        insert outsider;
        User executive = PartnerPortalTestUser.createExecutiveOf(headAccountId);
        Id executiveAccountId = [SELECT Contact.AccountId FROM User WHERE Id = :executive.Id].Contact.AccountId;

        Test.startTest();
        partnerWebPortalTeamMember.MemberDetail anotherTeams = detailAs(head, outsider.Id);
        partnerWebPortalTeamMember.MemberDetail themselves = detailAs(head, headAccountId);
        partnerWebPortalTeamMember.MemberDetail nothing = detailAs(head, null);
        partnerWebPortalTeamMember.MemberDetail asExecutive = detailAs(executive, executiveAccountId);
        Test.stopTest();

        System.assertEquals(null, anotherTeams, 'A member of another head\'s team is never opened');
        System.assertEquals(null, themselves, 'The head is not their own team member');
        System.assertEquals(null, nothing);
        System.assertEquals(null, asExecutive, 'An executive has no team of their own');
    }

    // The project's channel partner rate, given a target and an exceed rate (the Commission Setup screen writes these)
    private static void targetOf(Id projectId, Decimal target, String basis, Decimal currentRate, Decimal exceedRate) {
        Commission_Config__c config = CommissionTestData.insertApproved(projectId, Date.today().addDays(-30), Date.today().addDays(300));
        List<Commission_Rate__c> external = [
            SELECT Id FROM Commission_Rate__c WHERE Config__c = :config.Id AND Designation__c = 'CP_External'
        ];
        Boolean bypassBefore = CommissionTriggerHandler.bypass;
        CommissionTriggerHandler.bypass = true;
        try {
            update new Commission_Rate__c(Id = external[0].Id, Target__c = target, Target_Basis__c = basis,
                Target_Period__c = 'Configuration Period', Current_Rate__c = currentRate, Exceed_Rate__c = exceedRate,
                Rate_Type__c = 'Percent', Exceed_Mode__c = 'Marginal', Active__c = true);
        } finally {
            CommissionTriggerHandler.bypass = bypassBefore;
        }
    }
}