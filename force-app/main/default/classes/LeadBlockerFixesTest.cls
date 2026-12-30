// The Lead blocker fixes of the 2026-12-21 Lead E2E test: the Meta form project and its fallback
// (LeadCaptureToTagProject), Assign via Queue, the manual Hot/Warm rule, the phone check, the round robin with nobody
// checked in, SLA-1 redistribution, the 5th Not Reachable call, a re-enquiry on a converted lead, and the lead details a
// converted lead hands to its opportunity.
@isTest
private class LeadBlockerFixesTest {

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
            Phone = '+94 77 ' + String.valueOf(1000000 + leadCount * 7919),
            Email = 'buyer' + leadCount + '@lead-fixes-test.example.com', Project__c = projectId,
            Status = 'New', LeadSource = 'Manual', Lead_Sub_Source__c = 'Direct Lead', Lead_Classification__c = 'Warm');
    }

    private static Lead metaFormLead(String name, String formProject) {
        Lead record = manualLead(name, null);
        record.LeadSource = 'Digital';
        record.Lead_Sub_Source__c = 'Meta Form Ads';
        record.Lead_Classification__c = null;
        record.Facebook_Form_Project__c = formProject;
        record.Budget_Range__c = 'LKR 60Mn - LKR 80Mn';
        record.Unit_Type__c = '2 Bedroom';
        return record;
    }

    private static Id queueId(String developerName) {
        return [SELECT Id FROM Group WHERE Type = 'Queue' AND DeveloperName = :developerName].Id;
    }

    private static User advisor(String alias) {
        Id profileId = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1].Id;
        User u = new User(ProfileId = profileId, LastName = 'Lead Fix ' + alias, Alias = alias,
            Email = alias + '@lead-fixes-test.example.com',
            Username = alias + '.' + UserInfo.getOrganizationId() + '@lead-fixes-test.example.com',
            TimeZoneSidKey = 'Asia/Colombo', LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        return u;
    }

    // ---------------------------------------------------------------------------------------------- capture and queue

    @isTest
    static void aMetaFormLeadTakesItsFormProjectOrTheFallbackProject() {
        Id formProject = newProject('Lead Fix Form Project');
        Id fallback = newProject(System.Label.Lead_Fallback_Project);
        Lead named = metaFormLead('Form Named', 'Lead Fix Form Project');
        Lead unknown = metaFormLead('Form Unknown', 'No Such Project');

        Test.startTest();
        insert new List<Lead>{ named, unknown };
        Test.stopTest();

        Map<Id, Lead> saved = new Map<Id, Lead>([SELECT Project__c, OwnerId, Status, Assign_Via_Queue__c, Is_User_Assigned__c
            FROM Lead WHERE Id IN :new List<Id>{ named.Id, unknown.Id }]);
        System.assertEquals(formProject, saved.get(named.Id).Project__c, 'The project the form names');
        System.assertEquals(fallback, saved.get(unknown.Id).Project__c, 'The fallback project');
        for (Lead l : saved.values()) {
            System.assert(l.Assign_Via_Queue__c, 'Facebook leads are assigned via the queue');
            System.assertEquals(queueId('Lead_Assignment_Queue'), l.OwnerId);
            System.assertEquals('New', l.Status);
            System.assertEquals(false, l.Is_User_Assigned__c);
        }
    }

    @isTest
    static void otherLeadsKeepTheirProject() {
        Id projectId = newProject('Lead Fix Own Project');
        Lead manual = manualLead('Own Project', projectId);
        Lead linkedIn = manualLead('LinkedIn Own Project', projectId);
        linkedIn.LeadSource = 'Digital';
        linkedIn.Lead_Sub_Source__c = 'LinkedIn Ads';

        Test.startTest();
        insert new List<Lead>{ manual, linkedIn };
        Test.stopTest();

        Map<Id, Lead> saved = new Map<Id, Lead>([SELECT Project__c, OwnerId, Status, Assign_Via_Queue__c
            FROM Lead WHERE Id IN :new List<Id>{ manual.Id, linkedIn.Id }]);
        System.assertEquals(projectId, saved.get(manual.Id).Project__c);
        System.assertEquals(projectId, saved.get(linkedIn.Id).Project__c);
        System.assertEquals(false, saved.get(manual.Id).Assign_Via_Queue__c);
        System.assertEquals(UserInfo.getUserId(), saved.get(manual.Id).OwnerId, 'A manual lead stays with its creator');
        System.assertEquals('Assigned', saved.get(manual.Id).Status);
        System.assert(saved.get(linkedIn.Id).Assign_Via_Queue__c);
        System.assertEquals(queueId('Lead_Assignment_Queue'), saved.get(linkedIn.Id).OwnerId);
    }

    @isTest
    static void aLeadTickedAssignViaQueueGoesToTheQueue() {
        Id projectId = newProject('Lead Fix Ticked Project');
        Lead ticked = manualLead('Ticked On Create', projectId);
        ticked.Assign_Via_Queue__c = true;
        Lead later = manualLead('Ticked Later', projectId);
        insert new List<Lead>{ ticked, later };

        Test.startTest();
        update new Lead(Id = later.Id, Assign_Via_Queue__c = true);
        Test.stopTest();

        Id queue = queueId('Lead_Assignment_Queue');
        for (Lead l : [SELECT OwnerId, Is_User_Assigned__c FROM Lead WHERE Id IN :new List<Id>{ ticked.Id, later.Id }]) {
            System.assertEquals(queue, l.OwnerId);
            System.assertEquals(false, l.Is_User_Assigned__c);
        }
    }

    // ---------------------------------------------------------------------------------------------- validation

    @isTest
    static void aManualLeadNeedsHotOrWarm() {
        Lead unclassified = manualLead('No Class', null);
        unclassified.Lead_Classification__c = null;

        Database.SaveResult result = Database.insert(unclassified, false);

        System.assert(!result.isSuccess());
        System.assert(result.getErrors()[0].getMessage().contains('Hot or Warm'), result.getErrors()[0].getMessage());
    }

    @isTest
    static void aPhoneThatIsNotANumberIsRefused() {
        Lead text = manualLead('Phone Text', null);
        text.Phone = 'call me';
        Lead shortNumber = manualLead('Phone Short', null);
        shortNumber.Phone = '12345';
        Lead good = manualLead('Phone Good', null);
        good.Phone = '077 123 4567';

        List<Database.SaveResult> results = Database.insert(new List<Lead>{ text, shortNumber, good }, false);

        System.assertEquals(LeadLogicController.PHONE_INVALID, results[0].getErrors()[0].getMessage());
        System.assertEquals(LeadLogicController.PHONE_INVALID, results[1].getErrors()[0].getMessage());
        System.assert(results[2].isSuccess());
        Database.SaveResult edited = Database.update(new Lead(Id = good.Id, Phone = 'none'), false);
        System.assertEquals(LeadLogicController.PHONE_INVALID, edited.getErrors()[0].getMessage(), 'Checked on edit too');
    }

    // ---------------------------------------------------------------------------------------------- round robin

    // A group whose Execution SOQL picks the leads of the given project waiting for the round robin
    private static Assignment_Group__c leadGroup(Id projectId, String projectName, List<User> members) {
        Assignment_Group__c grp = new Assignment_Group__c(Name = 'Lead Fix Group', IsActive__c = true, Type__c = 'Pre Sales',
            Supported_Sobject__c = 'Lead', Project__c = projectId,
            Round_Robin_Queue_Name__c = 'Lead Assignment Queue', Max_Sobject_Assignment_Count__c = 100,
            Execution_SOQL__c = 'SELECT Id, Project__c, Is_User_Assigned__c, OwnerId, Status, Lead_Classification__c, Lead_Score__c FROM Lead'
                + ' WHERE (Is_User_Assigned__c = false OR Is_Re_Distributin_Queue_Assigned__c = true) AND Project__c = \'' + projectId + '\'');
        insert grp;
        List<Assignment_Group_Member__c> agms = new List<Assignment_Group_Member__c>();
        Integer rr = 0;
        for (User member : members) {
            rr++;
            agms.add(new Assignment_Group_Member__c(Assignment_Group__c = grp.Id, Group_Member__c = member.Id,
                Assignment_Id__c = rr, Active__c = true, Out_Of_Office__c = false, Max_Sobject_Assignment_Count__c = 50));
        }
        insert agms;
        return grp;
    }

    private static Boolean withinBusinessHours() {
        BusinessHours hours = [SELECT Id FROM BusinessHours WHERE IsDefault = true LIMIT 1];
        return BusinessHours.isWithin(hours.Id, System.now());
    }

    @isTest
    static void withNobodyCheckedInTheLeadsStayInTheQueue() {
        Id projectId = newProject('Lead Fix RR Empty');
        User a = advisor('lfxa');
        Assignment_Group__c grp = leadGroup(projectId, 'Lead Fix RR Empty', new List<User>{ a });
        update new Assignment_Group_Member__c(Id = [SELECT Id FROM Assignment_Group_Member__c WHERE Assignment_Group__c = :grp.Id].Id,
            Out_Of_Office__c = true);
        Lead website = manualLead('Waiting', projectId);
        website.LeadSource = 'Digital';
        website.Lead_Sub_Source__c = 'Website Forms';
        insert website;

        Test.startTest();
        SobjectLoadAssignment.ExecuteLoadAssignment(0);
        Test.stopTest();

        System.assertEquals(queueId('Lead_Assignment_Queue'), [SELECT OwnerId FROM Lead WHERE Id = :website.Id].OwnerId);
    }

    @isTest
    static void aRedistributedLeadGoesToAnotherAdvisor() {
        Id projectId = newProject('Lead Fix RR Redistribute');
        User missed = advisor('lfxm');
        User next = advisor('lfxn');
        leadGroup(projectId, 'Lead Fix RR Redistribute', new List<User>{ missed, next });
        Lead warm = manualLead('Missed SLA', projectId);
        warm.OwnerId = missed.Id;
        insert warm;
        Task contact = [SELECT Id FROM Task WHERE WhoId = :warm.Id AND Subject LIKE 'Contact the lead within%'];

        Test.startTest();
        LeadEscalationHelper.sendWarmLeadEscalation(warm.Id);
        Lead taken = [SELECT OwnerId, Is_Re_Distributin_Queue_Assigned__c FROM Lead WHERE Id = :warm.Id];
        SobjectLoadAssignment.ExecuteLoadAssignment(0);
        Test.stopTest();

        System.assertEquals(queueId('Re_Distributin_Queue'), taken.OwnerId);
        System.assert(taken.Is_Re_Distributin_Queue_Assigned__c);
        System.assertEquals('Completed', [SELECT Status FROM Task WHERE Id = :contact.Id].Status, 'The missed task is closed');
        Lead after = [SELECT OwnerId, Is_Re_Distributin_Queue_Assigned__c FROM Lead WHERE Id = :warm.Id];
        if (withinBusinessHours()) {
            System.assertEquals(next.Id, after.OwnerId, 'Never back to the advisor who missed SLA-1');
            System.assertEquals(false, after.Is_Re_Distributin_Queue_Assigned__c, 'No longer waiting for the round robin');
        } else {
            System.assertEquals(queueId('Re_Distributin_Queue'), after.OwnerId, 'No assignment outside business hours');
        }
    }

    // ---------------------------------------------------------------------------------------------- call logging

    @isTest
    static void theFifthNotReachableCallMovesTheLeadToReMarketing() {
        Lead lead = manualLead('Not Reachable', null);
        insert lead;
        update new Lead(Id = lead.Id, Follow_Up_count__c = 4, Lead_Follow_Up_DateTime__c = System.now());

        Test.startTest();
        LeadDispositionController.saveDisposition(lead.Id, 'Call 5', 'No answer', 'Not Reachable', System.now(), null,
            null, null, null, null, null, null, null, null);
        Test.stopTest();

        Lead saved = [SELECT OwnerId, Status FROM Lead WHERE Id = :lead.Id];
        System.assertEquals(queueId('Re_Marketing_Queue'), saved.OwnerId);
        System.assertEquals('Not Reachable', saved.Status);
    }

    // ---------------------------------------------------------------------------------------------- conversion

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
        Id projectId = newProject('Lead Fix Convert Project');
        Lead lead = manualLead('Converts', projectId);
        insert lead;

        Test.startTest();
        Database.LeadConvertResult result = convert(lead.Id);
        Test.stopTest();

        Lead saved = [SELECT Email, Phone, LeadSource, Lead_Sub_Source__c FROM Lead WHERE Id = :lead.Id];
        Opportunity booking = [SELECT Project__c, Email__c, Phone__c, LeadSource, Lead_Type__c FROM Opportunity WHERE Id = :result.getOpportunityId()];
        // Project and Lead Sub Source come from the standard lead field mapping; Email and Phone from Apex.
        System.assertEquals(projectId, booking.Project__c);
        System.assertEquals(saved.Email, booking.Email__c);
        System.assertEquals(saved.Phone, booking.Phone__c);
        System.assertEquals(saved.LeadSource, booking.LeadSource);
        System.assertNotEquals(null, saved.Lead_Sub_Source__c);
        System.assertEquals(saved.Lead_Sub_Source__c, booking.Lead_Type__c);
    }

    @isTest
    static void aReEnquiryOnAConvertedLeadIsTaggedToItsOpportunity() {
        Id projectId = newProject('Lead Fix ReEnquiry Project');
        Lead lead = manualLead('Converted Customer', projectId);
        insert lead;
        Database.LeadConvertResult result = convert(lead.Id);

        Test.startTest();
        EventTriggerController.handleDuplicateEvents(new List<Lead_Duplicate_Event__e>{ new Lead_Duplicate_Event__e(
            Existing_Lead_Id__c = lead.Id, Existing_Opportunity_Id__c = result.getOpportunityId(),
            New_Lead_Source__c = 'Digital', New_Lead_Sub_Source__c = 'LinkedIn Ads') });
        Test.stopTest();

        Re_Enquiry__c enquiry = [SELECT Lead__c, Opportunity__c, OwnerId, Source_Match__c FROM Re_Enquiry__c WHERE Lead__c = :lead.Id];
        Opportunity booking = [SELECT OwnerId FROM Opportunity WHERE Id = :result.getOpportunityId()];
        System.assertEquals(result.getOpportunityId(), enquiry.Opportunity__c);
        System.assertEquals(booking.OwnerId, enquiry.OwnerId);
        System.assertEquals('New Source', enquiry.Source_Match__c);
        Task followUp = [SELECT WhoId, WhatId, OwnerId FROM Task WHERE Subject = 'Re-Enquiry Lead is created' AND WhatId = :result.getOpportunityId()];
        System.assertEquals(result.getContactId(), followUp.WhoId);
        System.assertEquals(booking.OwnerId, followUp.OwnerId);
    }
}