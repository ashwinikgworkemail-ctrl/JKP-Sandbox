// What a lead hands over when it is converted (the standard lead field mapping, plus the email and phone it cannot map)
// and the lead's own tasks: one contact task per lead, closed by the call, the visit or the conversion.
@isTest
private class LeadConversionAndTasksTest {

    // Refuses the SharePoint folder call, so the folder jobs of the test projects end quietly
    private class SharePointMock implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest req) {
            HttpResponse res = new HttpResponse();
            res.setHeader('Content-Type', 'application/json');
            res.setStatusCode(503);
            res.setBody('{"error":{"code":"serviceNotAvailable"}}');
            return res;
        }
    }

    private static Integer leadCount = 0;

    private static Id newProject(String name) {
        SharePointService.testDriveId = 'test-drive';
        Test.setMock(HttpCalloutMock.class, new SharePointMock());
        Project__c project = TestRecordDefaults.project(name, true);
        insert project;
        return project.Id;
    }

    // A Manual Warm lead of its own customer (company, email and phone)
    private static Lead manualLead(String name, Id projectId) {
        leadCount++;
        return new Lead(LastName = name, Company = name + ' Holdings ' + leadCount,
            Phone = '+94 77 ' + String.valueOf(1000000 + leadCount * 6151),
            Email = 'buyer' + leadCount + '@lead-conv-test.example.com', Project__c = projectId,
            Status = 'New', LeadSource = 'Manual', Lead_Sub_Source__c = 'Direct Lead', Lead_Classification__c = 'Warm');
    }

    private static User advisor(String alias) {
        Id profileId = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1].Id;
        User u = new User(ProfileId = profileId, LastName = 'Lead Conv ' + alias, Alias = alias,
            Email = alias + '@lead-conv-test.example.com',
            Username = alias + '.' + UserInfo.getOrganizationId() + '@lead-conv-test.example.com',
            TimeZoneSidKey = 'Asia/Colombo', LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        return u;
    }

    private static Database.LeadConvertResult convert(Id leadId) {
        Database.LeadConvert lc = new Database.LeadConvert();
        lc.setLeadId(leadId);
        lc.setConvertedStatus([SELECT MasterLabel FROM LeadStatus WHERE IsConverted = true LIMIT 1].MasterLabel);
        Database.LeadConvertResult result = Database.convertLead(lc);
        System.assert(result.isSuccess());
        return result;
    }

    @isTest
    static void aConvertedLeadHandsItsDetailsToTheOpportunity() {
        Id projectId = newProject('Lead Conv Convert Project');
        Account referrer = new Account(Name = 'Referrer');
        insert referrer;
        Lead lead = manualLead('Converts', projectId);
        lead.Customer_Type__c = 'Individual';
        lead.Referred_By__c = referrer.Id;
        insert lead;
        System.assertEquals(1, openLeadTasks(lead.Id));

        Test.startTest();
        Database.LeadConvertResult result = convert(lead.Id);
        Test.stopTest();

        Lead saved = [SELECT Email, Phone, LeadSource, Lead_Sub_Source__c FROM Lead WHERE Id = :lead.Id];
        Opportunity booking = [SELECT Project__c, Email__c, Phone__c, LeadSource, Lead_Type__c, Referred_By__c,
            Account.Email__c, Account.Customer_Type__c FROM Opportunity WHERE Id = :result.getOpportunityId()];
        // Project, Lead Sub Source, Customer Type and Referred By come from the standard lead field mapping; Email
        // and Phone, which it cannot map, from Apex.
        System.assertEquals(referrer.Id, booking.Referred_By__c);
        System.assertEquals('Individual', booking.Account.Customer_Type__c);
        System.assertEquals(saved.Email, booking.Account.Email__c);
        System.assertEquals(projectId, booking.Project__c);
        System.assertEquals(saved.Email, booking.Email__c);
        System.assertEquals(saved.Phone, booking.Phone__c);
        System.assertEquals(saved.LeadSource, booking.LeadSource);
        System.assertNotEquals(null, saved.Lead_Sub_Source__c);
        System.assertEquals(saved.Lead_Sub_Source__c, booking.Lead_Type__c);
        System.assertEquals(0, [SELECT COUNT() FROM Task WHERE IsClosed = false
            AND (WhoId = :result.getContactId() OR WhoId = :lead.Id)], 'No lead task is left on the booking');
    }

    private static Integer openLeadTasks(Id leadId) {
        return [SELECT COUNT() FROM Task WHERE WhoId = :leadId AND IsClosed = false];
    }

    @isTest
    static void aNewOwnerTakesOverTheContactTaskAndTheCallClosesIt() {
        User first = advisor('lfxo');
        User second = advisor('lfxp');
        Lead lead = manualLead('One Task', newProject('Lead Conv Task Project'));
        lead.OwnerId = first.Id;
        insert lead;

        Test.startTest();
        update new Lead(Id = lead.Id, OwnerId = second.Id);
        List<Task> contact = [SELECT OwnerId FROM Task WHERE WhoId = :lead.Id AND Subject LIKE 'Contact the lead within%'];
        System.assertEquals(1, contact.size(), 'The task moves to the new owner, no second one');
        System.assertEquals(second.Id, contact[0].OwnerId);

        try {
            LeadDispositionController.saveDisposition(lead.Id, 'Later', 'Not made yet', 'In Discussion',
                System.now().addDays(1), System.now().addDays(2), null, null, null, null, null, null, null, null);
            System.assert(false, 'A call cannot be recorded before it was made');
        } catch (AuraHandledException e) {
            System.assert(e.getMessage().contains('future'), e.getMessage());
        }
        LeadDispositionController.saveDisposition(lead.Id, 'Call 1', 'Spoke', 'In Discussion', System.now(),
            System.now().addDays(2), null, null, null, null, null, null, null, null);
        Test.stopTest();

        List<Task> open = [SELECT Subject FROM Task WHERE WhoId = :lead.Id AND IsClosed = false];
        System.assertEquals(1, open.size());
        System.assertEquals('Lead Follow Up Call', open[0].Subject);
    }

    @isTest
    static void bookingAVisitClosesTheScheduleAVisitTask() {
        Id projectId = newProject('Lead Conv Visit Project');
        Lead lead = manualLead('Visits', projectId);
        insert lead;
        insert new Task(WhoId = lead.Id, Subject = 'Schedule a visit', Status = 'Not Started');

        Test.startTest();
        insert new Visit__c(Lead__c = lead.Id);
        Test.stopTest();

        System.assertEquals(0, [SELECT COUNT() FROM Task WHERE WhoId = :lead.Id AND Subject = 'Schedule a visit' AND IsClosed = false]);
    }
}