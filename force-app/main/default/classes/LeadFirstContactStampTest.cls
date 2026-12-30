// The flow "Lead - First Contact Stamp": First Contacted On is set the first time the lead's owner moves the lead on
// from New / Assigned, never by another user, and never changed after; Hours to First Contact follows from it.
@isTest
private class LeadFirstContactStampTest {

    // Refuses the SharePoint folder call, so the folder jobs of the test project end quietly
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

    private static User newUser(String alias) {
        Id profileId = [SELECT Id FROM Profile WHERE Name = 'System Administrator' LIMIT 1].Id;
        User u = new User(ProfileId = profileId, LastName = 'First Contact ' + alias, Alias = alias,
            Email = alias + '@first-contact-test.example.com',
            Username = alias + '.' + UserInfo.getOrganizationId() + '@first-contact-test.example.com',
            TimeZoneSidKey = 'Asia/Colombo', LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        return u;
    }

    // A Manual Warm lead owned by the given user (the lead trigger moves it to Assigned and sets the assigned time)
    private static Lead ownedLead(String name, Id projectId, Id ownerId) {
        leadCount++;
        Lead record = new Lead(LastName = name, Company = name + ' Holdings ' + leadCount,
            Phone = '+94 77 ' + String.valueOf(2000000 + leadCount * 7919),
            Email = 'buyer' + leadCount + '@first-contact-test.example.com', Project__c = projectId,
            Status = 'New', LeadSource = 'Manual', Lead_Sub_Source__c = 'Direct Lead', Lead_Classification__c = 'Warm',
            OwnerId = ownerId);
        insert record;
        return record;
    }

    private static Lead reload(Id leadId) {
        return [SELECT Status, Lead_Assigned_Date_Time__c, First_Contacted_On__c, Hours_to_First_Contact__c
                FROM Lead WHERE Id = :leadId];
    }

    @isTest
    static void firstContactIsStampedOnlyByTheOwnerAndOnlyOnce() {
        SharePointService.testDriveId = 'test-drive';
        Test.setMock(HttpCalloutMock.class, new SharePointMock());
        Project__c project = TestRecordDefaults.project('First Contact Project', true);
        insert project;
        User owner = newUser('fcown');
        User other = newUser('fcoth');
        Lead ownersLead = ownedLead('Owner Contact', project.Id, owner.Id);
        Lead othersLead = ownedLead('Other Contact', project.Id, owner.Id);

        Lead before = reload(ownersLead.Id);
        System.assertEquals('Assigned', before.Status, 'a lead given to a user starts at Assigned');
        System.assertEquals(null, before.First_Contacted_On__c, 'no contact before the owner acts');

        Test.startTest();
        System.runAs(owner) {
            update new Lead(Id = ownersLead.Id, Status = 'Contacted');
        }
        Lead contacted = reload(ownersLead.Id);
        System.runAs(other) {
            update new Lead(Id = othersLead.Id, Status = 'Contacted');
        }
        Datetime firstTime = contacted.First_Contacted_On__c;
        System.runAs(owner) {
            update new Lead(Id = ownersLead.Id, Status = 'In-Discussion');
        }
        Test.stopTest();

        System.assertNotEquals(null, firstTime, 'the owner moving the lead on is the first contact');
        System.assertNotEquals(null, contacted.Hours_to_First_Contact__c, 'hours follow from the assigned time');
        System.assert(contacted.Hours_to_First_Contact__c >= 0, 'contact comes after assignment');
        System.assertEquals(firstTime, reload(ownersLead.Id).First_Contacted_On__c, 'a later change keeps the first time');
        System.assertEquals(null, reload(othersLead.Id).First_Contacted_On__c, 'another user moving the lead is not a contact');
    }

    // The real path: the lead's owner logs calls from the lead page (LeadDispositionController). A Good Response call
    // (Contacted) and a Not Interested call (which hands the lead to the Re-Marketing Queue in the same save) are both
    // the first contact. Run as a test user: on 2026-12-29 the JKP - Sales profile (Investment Advisor) had no access
    // to Call_Disposition__c in dev, and the controller runs in user mode.
    @isTest
    static void loggingTheFirstCallStampsTheContactForTheAdvisor() {
        SharePointService.testDriveId = 'test-drive';
        Test.setMock(HttpCalloutMock.class, new SharePointMock());
        Project__c project = TestRecordDefaults.project('First Call Project', true);
        insert project;
        List<User> advisors = new List<User>{ newUser('fcadv') };
        Lead goodCall = ownedLead('Good Call', project.Id, advisors[0].Id);
        Lead notInterested = ownedLead('Not Interested Call', project.Id, advisors[0].Id);

        Test.startTest();
        System.runAs(advisors[0]) {
            LeadDispositionController.saveDisposition(goodCall.Id, 'First call', 'Spoke to the customer', 'Good Response',
                Datetime.now(), null, null, null, null, null, null, null, null, null);
            LeadDispositionController.saveDisposition(notInterested.Id, 'First call', 'Not looking now', 'Not Interested',
                Datetime.now(), null, 'Price', null, null, null, null, null, null, null);
        }
        Test.stopTest();

        Lead contacted = reload(goodCall.Id);
        System.assertEquals('Contacted', contacted.Status, 'a Good Response call moves the lead to Contacted');
        System.assertNotEquals(null, contacted.First_Contacted_On__c, 'the first logged call is the first contact');
        Lead lost = reload(notInterested.Id);
        System.assertEquals('Not Interested', lost.Status, 'a Not Interested call closes the lead');
        System.assertNotEquals(null, lost.First_Contacted_On__c, 'a Not Interested call is still a contact');
    }
}