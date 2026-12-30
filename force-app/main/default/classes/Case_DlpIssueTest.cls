/**
 * The DLP lane (BRD QC 13 - QC 18, QC 20): intake inside the window only, triage, the SLA clock and
 * its escalations, the resolution, both closure paths and the dispute, the booking's stage, the
 * activation at handover, the expiry reminders, and the APIs and portal methods that sit on top.
 */
@IsTest
private class Case_DlpIssueTest {

    private static final String TEAM = 'Test Civil';

    // =================================================================== the world
    private static Unit__c unit(String code, Date startDate, Date endDate) {
        Unit__c home = new Unit__c(Unit_Name_Code__c = code, DLP_Start_Date__c = startDate, DLP_End_Date__c = endDate);
        insert home;
        return home;
    }

    private static Opportunity booking(Unit__c home, String stage) {
        // One customer per unit: QA's duplicate rules refuse a second "Ruwan Silva" with the same email
        String tag = home.Unit_Name_Code__c.replaceAll('[^A-Za-z0-9]', '').toLowerCase();
        Account buyer = new Account(Name = 'Ruwan Silva ' + home.Unit_Name_Code__c);
        insert buyer;
        Contact person = new Contact(AccountId = buyer.Id, FirstName = 'Ruwan', LastName = 'Silva ' + tag,
                                     Email = 'ruwan.silva.' + tag + '@example.com');
        insert person;
        Opportunity sale = new Opportunity(Name = 'DLP booking ' + home.Unit_Name_Code__c,
            AccountId = buyer.Id, ContactId = person.Id, Unit__c = home.Id,
            StageName = stage, CloseDate = Date.today().addDays(30));
        insert sale;
        return sale;
    }

    /** A unit inside its DLP, its booking at DLP-Active. */
    private static Opportunity activeBooking(String code) {
        return booking(unit(code, Date.today().addMonths(-2), Date.today().addMonths(10)), Case_DlpIssue.STAGE_ACTIVE);
    }

    private static Case newTicket(Opportunity sale, String origin) {
        return new Case(
            Type = Case_DlpIssue.CASE_TYPE,
            Unit__c = sale.Unit__c,
            AccountId = sale.AccountId,
            ContactId = sale.ContactId,
            Origin = origin,
            Location__c = 'Kitchen',
            Master_Category__c = 'Plumbing & Sanitary',
            Sub_category__c = 'Mixer Tap',
            Description = 'The sink mixer leaks under the counter.'
        );
    }

    private static Case raise(Opportunity sale) {
        Case ticket = newTicket(sale, 'Phone');
        insert ticket;
        return ticket;
    }

    private static String refusalOf(SObject record) {
        try {
            if (record.Id == null) {
                insert record;
            } else {
                update record;
            }
        } catch (DmlException refused) {
            return refused.getDmlMessage(0);
        }
        return null;
    }

    private static Case reread(Id caseId) {
        return [
            SELECT Id, Status, OwnerId, Origin, Opportunity__c, AccountId, DLP_Severity__c, DLP_Team__c,
                   DLP_SLA_Start__c, DLP_Target_By__c, DLP_Next_Escalation__c, DLP_Escalation_Count__c,
                   DLP_SLA_Stopped_On__c, DLP_SLA_Outcome__c, DLP_Resolution_Details__c, DLP_Closure_Method__c,
                   DLP_Confirmation_Reference__c, DLP_Closed_By__c, DLP_Target_Window__c
            FROM Case WHERE Id = :caseId
        ];
    }

    private static String stageOf(Id bookingId) {
        return [SELECT StageName FROM Opportunity WHERE Id = :bookingId].StageName;
    }

    private static Task openTask(Id caseId, String subject) {
        List<Task> found = [
            SELECT Id, Subject, Status, OwnerId, Description FROM Task
            WHERE WhatId = :caseId AND Subject = :subject AND IsClosed = false ORDER BY CreatedDate DESC LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    private static Integer tasks(Id caseId, String subject) {
        return [SELECT COUNT() FROM Task WHERE WhatId = :caseId AND Subject = :subject];
    }

    /** The team group, made as the running user so it never mixes with the records above. */
    private static void makeTeam() {
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Group team = new Group(Name = Case_DlpIssue.TEAM_GROUP_PREFIX + TEAM, Type = 'Regular');
            insert team;
            insert new GroupMember(GroupId = team.Id, UserOrGroupId = UserInfo.getUserId());
        }
    }

    /** A ticket the DLP Manager has triaged, set straight onto the record (one lane step per test). */
    private static Case inProgress(Opportunity sale, String severity) {
        Case ticket = raise(sale);
        delete [SELECT Id FROM Task WHERE WhatId = :ticket.Id];
        Case change = new Case(Id = ticket.Id, Status = Case_DlpIssue.STATUS_IN_PROGRESS,
            DLP_Severity__c = severity, DLP_Team__c = TEAM, DLP_Escalation_Count__c = 0);
        Case_DlpIssue.startClock(change, severity, System.now());
        Case_DlpIssue.saveTickets(new List<Case>{ change });
        insert Case_DlpIssue.newTask(ticket.Id, UserInfo.getUserId(), Case_DlpIssue.TASK_RESOLUTION, 'High', 'x');
        return ticket;
    }

    private static Case waiting(Opportunity sale) {
        Case ticket = inProgress(sale, 'P2');
        delete [SELECT Id FROM Task WHERE WhatId = :ticket.Id];
        Case_DlpIssue.saveTickets(new List<Case>{ new Case(Id = ticket.Id, Status = Case_DlpIssue.STATUS_WAITING,
            DLP_SLA_Stopped_On__c = System.now().addHours(-2), DLP_SLA_Outcome__c = 'Met',
            DLP_Resolution_Details__c = 'Mixer replaced', DLP_Resolved_By__c = 'MEP team',
            DLP_Resolved_On__c = Date.today()) });
        insert Case_DlpIssue.newTask(ticket.Id, UserInfo.getUserId(), Case_DlpIssue.TASK_ACK, 'Normal', 'x');
        update new Opportunity(Id = sale.Id, StageName = Case_DlpIssue.STAGE_IN_PROGRESS);
        return ticket;
    }

    // =================================================================== QC 14 - intake
    @IsTest
    static void aTicketInsideTheWindowOpensForTheDlpManagerAndMovesTheStage() {
        Opportunity sale = activeBooking('DLP-101');
        Test.startTest();
        Case ticket = raise(sale);
        Test.stopTest();

        Case saved = reread(ticket.Id);
        Assert.areEqual(Case_DlpIssue.STATUS_NEW, saved.Status);
        Assert.areEqual(sale.Id, saved.Opportunity__c, 'The ticket carries the unit\'s live booking.');
        Id manager = Case_DlpIssue.dlpManagerId();
        if (manager != null) {
            Assert.areEqual(manager, saved.OwnerId, 'The DLP Manager owns every new DLP ticket.');
        }
        Assert.isNotNull(openTask(ticket.Id, Case_DlpIssue.TASK_TRIAGE), 'The triage task is raised.');
        Assert.areEqual(Case_DlpIssue.STAGE_IN_PROGRESS, stageOf(sale.Id), 'QC 14.3');
    }

    @IsTest
    static void noTicketOutsideTheWindowOrBeforeTheHandover() {
        Opportunity ended = booking(unit('DLP-201', Date.today().addYears(-1).addDays(-5), Date.today().addDays(-1)),
            Case_DlpIssue.STAGE_ACTIVE);
        Opportunity notYet = booking(unit('DLP-202', Date.today().addDays(5), Date.today().addYears(1)),
            Case_DlpIssue.STAGE_ACTIVE);
        Opportunity handover = booking(unit('DLP-203', Date.today().addDays(-5), Date.today().addYears(1)),
            Case_DlpIssue.STAGE_HANDOVER);
        Test.startTest();
        String afterEnd = refusalOf(newTicket(ended, 'Phone'));
        String beforeStart = refusalOf(newTicket(notYet, 'Email'));
        String beforeHandover = refusalOf(newTicket(handover, 'Phone'));
        Test.stopTest();
        Assert.isTrue(afterEnd.contains('can no longer be raised'), afterEnd);
        Assert.isTrue(beforeStart.contains('starts on'), beforeStart);
        Assert.isTrue(beforeHandover.contains('has not started'), beforeHandover);
    }

    @IsTest
    static void theQcTeamMustSayHowItWasReportedAndCannotPreTriage() {
        Opportunity sale = activeBooking('DLP-301');
        Case noOrigin = newTicket(sale, null);
        Case preTriaged = newTicket(sale, 'Phone');
        preTriaged.DLP_Severity__c = 'P1';
        Case noDescription = newTicket(sale, 'Phone');
        noDescription.Description = null;
        Case noSub = newTicket(sale, 'Phone');
        noSub.Sub_category__c = null;
        Case wrongSub = newTicket(sale, 'Phone');
        wrongSub.Sub_category__c = 'Main Door';
        Test.startTest();
        String origin = refusalOf(noOrigin);
        String severity = refusalOf(preTriaged);
        String description = refusalOf(noDescription);
        String missing = refusalOf(noSub);
        String mismatch = refusalOf(wrongSub);
        Case good = raise(sale);
        String movedWrong = refusalOf(new Case(Id = good.Id, Sub_category__c = 'Main Door'));
        Test.stopTest();
        Assert.isTrue(origin.contains('Phone or Email'), origin);
        Assert.isTrue(severity.contains('set at triage'), severity);
        Assert.isTrue(description.contains('Describe the defect'), description);
        Assert.isTrue(missing.contains('the location, the category and the sub category'), missing);
        Assert.isTrue(mismatch.contains('Main Door is not a sub category of Plumbing & Sanitary in the Kitchen')
            && mismatch.contains('Mixer Tap'), mismatch);
        Assert.isTrue(movedWrong.contains('is not a sub category'), 'an edit is held to the same list: ' + movedWrong);
    }

    @IsTest
    static void theQcTeamRaisesAPhoneReportOnABookingTheyCannotRead() {
        Opportunity sale = activeBooking('DLP-302');
        User qc;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            Profile qa = [SELECT Id FROM Profile WHERE Name = 'JKP - QA and QC' LIMIT 1];
            qc = new User(Alias = 'dlpqc', Email = 'dlp.qc@example.com', EmailEncodingKey = 'UTF-8',
                LastName = 'Inspector', LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US', ProfileId = qa.Id,
                TimeZoneSidKey = 'Asia/Colombo', UserName = 'dlp.qc.' + System.now().getTime() + '@example.com');
            insert qc;
            insert new PermissionSetAssignment(AssigneeId = qc.Id,
                PermissionSetId = [SELECT Id FROM PermissionSet WHERE Name = 'DLP_Lane' LIMIT 1].Id);
        }
        // as the New Case form sends it: the record type, not Type, and no Account (read-only on the form)
        Case ticket = new Case(
            RecordTypeId = Schema.SObjectType.Case.getRecordTypeInfosByDeveloperName().get('DLP_Issue').getRecordTypeId(),
            Unit__c = sale.Unit__c,
            ContactId = sale.ContactId,
            Origin = 'Phone',
            Location__c = 'Kitchen',
            Master_Category__c = 'Plumbing & Sanitary',
            Sub_category__c = 'Mixer Tap',
            Description = 'The customer phoned: the sink mixer leaks under the counter.'
        );
        Test.startTest();
        System.runAs(qc) {
            // as the UI saves it: the officer's own object, field and sharing access
            Database.insert(ticket, AccessLevel.USER_MODE);
        }
        Test.stopTest();
        Case saved = [SELECT Opportunity__c, OwnerId, Status, AccountId, ContactId FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual(sale.Id, saved.Opportunity__c, 'the booking the QC user cannot read is put on after the insert');
        Assert.areEqual(sale.AccountId, saved.AccountId, 'the customer is on the ticket even where accounts are private');
        Assert.areEqual(sale.ContactId, saved.ContactId, 'so is the contact the notices go to');
        Assert.areEqual(Case_DlpIssue.STATUS_NEW, saved.Status);
        Id manager = Case_DlpIssue.dlpManagerId();
        if (manager != null) {
            Assert.areEqual(manager, saved.OwnerId, 'linking the booking must not hand the ticket to CS');
        }
        Assert.areEqual(Case_DlpIssue.STAGE_IN_PROGRESS, [SELECT StageName FROM Opportunity WHERE Id = :sale.Id].StageName);
        Assert.areEqual(1, [SELECT COUNT() FROM Task WHERE WhatId = :ticket.Id AND Subject = :Case_DlpIssue.TASK_TRIAGE]);
        if (manager != null) {
            Assert.areEqual(manager, [SELECT OwnerId FROM Task WHERE WhatId = :ticket.Id AND Subject = :Case_DlpIssue.TASK_TRIAGE].OwnerId,
                'the triage task goes to the DLP Manager, not to the officer who raised the ticket');
        }
    }

    @IsTest
    static void theStatusAndTheSlaMoveOnlyThroughTheSteps() {
        Opportunity sale = activeBooking('DLP-401');
        Case ticket = raise(sale);
        Test.startTest();
        String status = refusalOf(new Case(Id = ticket.Id, Status = Case_DlpIssue.STATUS_CLOSED));
        String severity = refusalOf(new Case(Id = ticket.Id, DLP_Severity__c = 'P3'));
        Test.stopTest();
        Assert.isTrue(status.contains('moves only through its steps'), status);
        Assert.isTrue(severity.contains('Next Action'), severity);
    }

    // =================================================================== QC 15 - triage
    @IsTest
    static void triageNeedsSeverityAndTeamThenStartsTheClock() {
        makeTeam();
        Opportunity sale = activeBooking('DLP-501');
        Case ticket = raise(sale);
        Task triage = openTask(ticket.Id, Case_DlpIssue.TASK_TRIAGE);
        triage.OwnerId = UserInfo.getUserId();
        update triage;

        Test.startTest();
        triage.Status = 'Completed';
        String bare = refusalOf(triage);
        String noTeam;
        try {
            DlpIssueController.saveTriage(ticket.Id, 'P1', 'Nobody', null);
        } catch (AuraHandledException e) {
            noTeam = e.getMessage();
        }
        DlpIssueController.saveTriage(ticket.Id, 'P1', TEAM, 'Leak under the sink - urgent');
        Test.stopTest();

        Assert.isTrue(bare.contains('severity and the concerned team'), bare);
        Assert.isTrue(noTeam.contains('is not a DLP team'), noTeam);
        Case saved = reread(ticket.Id);
        Assert.areEqual(Case_DlpIssue.STATUS_IN_PROGRESS, saved.Status, 'QC 17.1');
        Assert.isNotNull(saved.DLP_SLA_Start__c);
        Assert.areEqual(saved.DLP_SLA_Start__c.addHours(4), saved.DLP_Target_By__c, 'P1: target 4 hours');
        Assert.areEqual(saved.DLP_Target_By__c, saved.DLP_Next_Escalation__c, 'Escalates after the target');
        Assert.isTrue(saved.DLP_Target_Window__c.contains('2-4 hours'));
        Assert.isNotNull(openTask(ticket.Id, Case_DlpIssue.TASK_RESOLUTION), 'The resolution step follows.');
    }

    @IsTest
    static void regradeAndReassignNeedAReasonAndAreLogged() {
        makeTeam();
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert new Group(Name = Case_DlpIssue.TEAM_GROUP_PREFIX + 'Test MEP', Type = 'Regular');
        }
        Opportunity sale = activeBooking('DLP-601');
        Case ticket = inProgress(sale, 'P3');
        Datetime oldTarget = reread(ticket.Id).DLP_Target_By__c;

        Test.startTest();
        String noReason;
        try {
            DlpIssueController.regrade(ticket.Id, 'P1', ' ');
        } catch (AuraHandledException e) {
            noReason = e.getMessage();
        }
        DlpIssueController.regrade(ticket.Id, 'P1', 'Water is reaching the floor below');
        DlpIssueController.reassign(ticket.Id, 'Test MEP', 'It is the riser, not the finishes');
        DlpIssueController.addNote(ticket.Id, 'Called the MEP supervisor; visit tomorrow 9am');
        Test.stopTest();

        Assert.isTrue(noReason.contains('required'), noReason);
        Case saved = reread(ticket.Id);
        Assert.areEqual('P1', saved.DLP_Severity__c);
        Assert.areEqual('Test MEP', saved.DLP_Team__c);
        Assert.isTrue(saved.DLP_Target_By__c < oldTarget, 'The clock re-baselined on the P1 target.');
        Assert.areEqual(1, tasks(ticket.Id, Case_DlpIssue.LOG_REGRADE));
        Assert.areEqual(1, tasks(ticket.Id, Case_DlpIssue.LOG_REASSIGN));
        Assert.areEqual(1, tasks(ticket.Id, Case_DlpIssue.LOG_FOLLOW_UP));
        DlpIssueController.DlpView view = DlpIssueController.load(ticket.Id);
        Assert.areEqual(3, view.timeline.size());
        Assert.areEqual('running', view.clock);
    }

    // =================================================================== QC 16 - escalations
    @IsTest
    static void aTicketPastItsTargetIsEscalatedEverySecondDay() {
        Opportunity sale = activeBooking('DLP-701');
        Case ticket = inProgress(sale, 'P1');
        Case_DlpIssue.saveTickets(new List<Case>{ new Case(Id = ticket.Id,
            DLP_SLA_Start__c = System.now().addHours(-5), DLP_Target_By__c = System.now().addHours(-1),
            DLP_Next_Escalation__c = System.now().addMinutes(-1)) });

        Test.startTest();
        Integer escalated = (Integer) new DlpJobs().call(DlpJobs.SLA_WATCH, null);
        Integer again = Case_DlpIssue.runSlaWatch();
        Test.stopTest();

        Assert.areEqual(1, escalated);
        Assert.areEqual(0, again, 'Nothing fires again until two days later.');
        Case saved = reread(ticket.Id);
        Assert.areEqual(1, saved.DLP_Escalation_Count__c);
        Assert.isTrue(saved.DLP_Next_Escalation__c > System.now().addHours(47));
        Assert.areEqual(Case_DlpIssue.STATUS_IN_PROGRESS, saved.Status, 'QC 16.6: the status never changes.');
        Assert.areEqual(1, tasks(ticket.Id, Case_DlpIssue.LOG_ESCALATION));
    }

    // =================================================================== QC 17 - resolution
    @IsTest
    static void theResolutionIsRequiredAndStopsTheClock() {
        Opportunity sale = activeBooking('DLP-801');
        Case ticket = inProgress(sale, 'P2');

        Test.startTest();
        Task resolution = openTask(ticket.Id, Case_DlpIssue.TASK_RESOLUTION);
        resolution.Status = 'Completed';
        String bare = refusalOf(resolution);
        DlpIssueController.resolve(ticket.Id, 'Mixer cartridge replaced and tested', 'MEP - Kasun', String.valueOf(Date.today()));
        Test.stopTest();

        Assert.isTrue(bare.contains('Record the resolution first'), bare);
        Case saved = reread(ticket.Id);
        Assert.areEqual(Case_DlpIssue.STATUS_WAITING, saved.Status);
        Assert.isNotNull(saved.DLP_SLA_Stopped_On__c, 'D-10: the clock stops here.');
        Assert.areEqual('Met', saved.DLP_SLA_Outcome__c);
        Assert.isNotNull(openTask(ticket.Id, Case_DlpIssue.TASK_ACK));
    }

    // =================================================================== QC 18 - closure
    @IsTest
    static void pathBNeedsTheReferenceThenClosesAndTheStageReturns() {
        Opportunity sale = activeBooking('DLP-901');
        Case ticket = waiting(sale);

        Test.startTest();
        String noReference;
        try {
            DlpIssueController.confirmClosure(ticket.Id, Case_DlpIssue.CLOSE_CALL, '', String.valueOf(Date.today()));
        } catch (AuraHandledException e) {
            noReference = e.getMessage();
        }
        DlpIssueController.confirmClosure(ticket.Id, Case_DlpIssue.CLOSE_CALL,
            'Call with Mr Silva 10:15 - confirmed the leak has stopped', String.valueOf(Date.today()));
        Test.stopTest();

        Assert.isTrue(noReference.contains('required'), noReference);
        Case saved = reread(ticket.Id);
        Assert.areEqual(Case_DlpIssue.STATUS_CLOSED, saved.Status);
        Assert.areEqual(UserInfo.getUserId(), saved.DLP_Closed_By__c);
        Assert.areEqual(Case_DlpIssue.STAGE_ACTIVE, stageOf(sale.Id), 'QC 18.4: the last open ticket closed.');
        String readOnly = refusalOf(new Case(Id = ticket.Id, Subject = 'changed'));
        Assert.isTrue(readOnly.contains('closed and can no longer be changed'), readOnly);
    }

    @IsTest
    static void theStageStaysInProgressWhileAnotherTicketIsOpen() {
        Opportunity sale = activeBooking('DLP-902');
        Case first = waiting(sale);
        Case second = raise(sale);
        Test.startTest();
        DlpIssueController.confirmClosure(first.Id, Case_DlpIssue.CLOSE_EMAIL, 'Email of 12 Dec', String.valueOf(Date.today()));
        Test.stopTest();
        Assert.areEqual(Case_DlpIssue.STATUS_CLOSED, reread(first.Id).Status);
        Assert.areEqual(Case_DlpIssue.STAGE_IN_PROGRESS, stageOf(sale.Id), 'QC 18.6');
    }

    @IsTest
    static void aDisputeReturnsTheTicketAndTheClockResumes() {
        Opportunity sale = activeBooking('DLP-903');
        Case ticket = waiting(sale);
        Datetime targetBefore = reread(ticket.Id).DLP_Target_By__c;

        Test.startTest();
        DlpIssueController.dispute(ticket.Id, 'Still dripping when the tap is fully open');
        Test.stopTest();

        Case saved = reread(ticket.Id);
        Assert.areEqual(Case_DlpIssue.STATUS_IN_PROGRESS, saved.Status);
        Assert.isNull(saved.DLP_SLA_Stopped_On__c);
        Assert.isNull(saved.DLP_Resolution_Details__c, 'A new resolution must be recorded.');
        Assert.isTrue(saved.DLP_Target_By__c > targetBefore.addMinutes(110), 'Shifted by the ~2 hours it waited.');
        Assert.isNotNull(openTask(ticket.Id, Case_DlpIssue.TASK_RESOLUTION));
        Assert.areEqual(1, tasks(ticket.Id, Case_DlpIssue.LOG_DISPUTE));
    }

    @IsTest
    static void pathAClosesOnTheCustomersResolvedClick() {
        Opportunity sale = activeBooking('DLP-904');
        Contact person = [SELECT Id, AccountId FROM Contact WHERE Id = :sale.ContactId];
        User customer = customerLogin(person.Id);
        Case ticket = waiting(sale);

        Test.startTest();
        String notTheirs = Case_DlpIssue.resolveByCustomer(ticket.Id, UserInfo.getUserId());
        System.runAs(customer) {
            CustomerPortalController.SupportActionResponse done = CustomerPortalController.resolveServiceRequest(ticket.Id);
            Assert.isTrue(done.success);
        }
        Test.stopTest();

        Assert.isTrue(notTheirs.contains('Only the customer'), notTheirs);
        Case saved = reread(ticket.Id);
        Assert.areEqual(Case_DlpIssue.STATUS_CLOSED, saved.Status);
        Assert.areEqual(Case_DlpIssue.CLOSE_APP, saved.DLP_Closure_Method__c);
        Assert.areEqual(customer.Id, saved.DLP_Closed_By__c);
        Assert.areEqual(Case_DlpIssue.STAGE_ACTIVE, stageOf(sale.Id));
        Assert.isNull(openTask(ticket.Id, Case_DlpIssue.TASK_ACK), 'The acknowledgement task completed itself.');
    }

    @IsTest
    static void theCustomerSeesResolvedAndGetsTheAppNotification() {
        Opportunity sale = activeBooking('DLP-905');
        User customer = customerLogin(sale.ContactId);
        Case ticket = inProgress(sale, 'P3');
        Test.startTest();
        DlpIssueController.resolve(ticket.Id, 'Grout redone', 'Civil - Nimal', String.valueOf(Date.today()));
        Test.stopTest();
        Assert.areEqual(1, [SELECT COUNT() FROM Notification__c WHERE User__c = :customer.Id
            AND Notification_For__c = 'Mobile App' AND Related_Record_Id__c = :ticket.Id], 'QC 17.5: the app channel');
        System.runAs(customer) {
            CustomerPortalController.SupportPageData page = CustomerPortalController.getSupportPageData();
            Assert.areEqual(1, page.serviceRequests.size());
            Assert.isTrue(page.serviceRequests[0].canResolve);
            Assert.isFalse(page.dlpPeriods.isEmpty(), 'The running window shows on the portal.');
            Assert.isFalse(page.dlpLocations.isEmpty(), 'The real picklists feed the form.');
        }
    }

    @IsTest
    static void theCustomerRaisesTheirOwnTicketOnThePortal() {
        Opportunity sale = activeBooking('DLP-906');
        User customer = customerLogin(sale.ContactId);
        CustomerPortalController.SupportActionResponse raised;
        Test.startTest();
        System.runAs(customer) {
            raised = CustomerPortalController.createServiceRequest(Case_DlpIssue.CASE_TYPE, 'any', String.valueOf(sale.Unit__c),
                null, 'Crack above the kitchen window', 'Kitchen', 'Civil & Finishes', 'Wall', 'Phone');
        }
        Test.stopTest();
        Case saved = [SELECT Id, Origin, Status, AccountId, ContactId, DLP_Contact_Preference__c, Opportunity__c
                      FROM Case WHERE Id = :raised.caseId];
        Assert.areEqual(Case_DlpIssue.ORIGIN_APP, saved.Origin, 'QC 14.5: raised by the customer themselves');
        Assert.areEqual(Case_DlpIssue.STATUS_NEW, saved.Status);
        Assert.areEqual(sale.AccountId, saved.AccountId);
        Assert.areEqual('Phone', saved.DLP_Contact_Preference__c);
        Assert.isNotNull(openTask(saved.Id, Case_DlpIssue.TASK_TRIAGE));
        Assert.areEqual(Case_DlpIssue.STAGE_IN_PROGRESS, stageOf(sale.Id));
    }

    private static User customerLogin(Id contactId) {
        Profile p = [SELECT Id FROM Profile WHERE UserType = 'PowerCustomerSuccess' LIMIT 1];
        User u = new User(ContactId = contactId, ProfileId = p.Id, Alias = 'dlpcu', Email = 'dlp.customer@example.com',
            Username = 'dlp.customer.' + System.currentTimeMillis() + '@example.com', LastName = 'Customer',
            EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US',
            TimeZoneSidKey = 'Asia/Colombo');
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert u;
        }
        return u;
    }

    // =================================================================== QC 13 - activation
    @IsTest
    static void theHandoverActivatesTheDlpOnTheUnitsDates() {
        Opportunity dated = booking(unit('DLP-A01', Date.today(), Date.today().addYears(1)), Case_DlpIssue.STAGE_HANDOVER);
        Opportunity undated = booking(unit('DLP-A02', null, null), Case_DlpIssue.STAGE_HANDOVER);
        List<Task> deeds = new List<Task>{
            new Task(Subject = Case_DlpIssue.SALES_DEED_TASK, WhatId = dated.Id, OwnerId = UserInfo.getUserId(), Status = 'Not Started'),
            new Task(Subject = Case_DlpIssue.SALES_DEED_TASK, WhatId = undated.Id, OwnerId = UserInfo.getUserId(), Status = 'Not Started')
        };
        insert deeds;

        Test.startTest();
        for (Task t : deeds) {
            t.Status = 'Completed';
        }
        update deeds;
        Assert.areEqual(Case_DlpIssue.STAGE_ACTIVE, stageOf(dated.Id), 'QC 13.1');
        Assert.areEqual(Case_DlpIssue.STAGE_HANDOVER, stageOf(undated.Id), 'QC 13.3: blocked without dates');
        update new Unit__c(Id = undated.Unit__c, DLP_Start_Date__c = Date.today(), DLP_End_Date__c = Date.today().addYears(1));
        Test.stopTest();
        Assert.areEqual(Case_DlpIssue.STAGE_ACTIVE, stageOf(undated.Id), 'Activated once the dates are entered.');
    }

    @IsTest
    static void changingSetDatesNeedsAReason() {
        Unit__c home = unit('DLP-A03', Date.today(), Date.today().addYears(1));
        String refused = refusalOf(new Unit__c(Id = home.Id, DLP_End_Date__c = Date.today().addMonths(18)));
        Assert.isNotNull(refused, 'An override without a reason is refused.');
        update new Unit__c(Id = home.Id, DLP_End_Date__c = Date.today().addMonths(18),
            DLP_Override_Reason__c = 'Handover delayed by External QC');
    }

    // =================================================================== QC 20 - reminders
    @IsTest
    static void theRightReminderIsDueOnTheRightDay() {
        Date endDate = Date.newInstance(2027, 10, 19);
        Date startDate = Date.newInstance(2026, 10, 19);
        Assert.isNull(DlpReminderRun.dueReminder(startDate, endDate, Date.newInstance(2027, 7, 18)));
        Assert.areEqual(DlpReminderRun.R1, DlpReminderRun.dueReminder(startDate, endDate, Date.newInstance(2027, 7, 19)));
        Assert.areEqual(DlpReminderRun.R2, DlpReminderRun.dueReminder(startDate, endDate, Date.newInstance(2027, 9, 19)));
        Assert.areEqual(DlpReminderRun.R2, DlpReminderRun.dueReminder(startDate, endDate, endDate));
        Assert.areEqual(DlpReminderRun.R3, DlpReminderRun.dueReminder(startDate, endDate, endDate.addDays(1)));
        Assert.isNull(DlpReminderRun.dueReminder(startDate, endDate, endDate.addDays(31)));
        Assert.areEqual('suppress ' + DlpReminderRun.R1,
            DlpReminderRun.dueReminder(Date.newInstance(2027, 8, 1), endDate, Date.newInstance(2027, 8, 2)), 'QC 20.8');
        Assert.areEqual('about 3 months (92 days)', DlpReminderRun.timeLeft(Date.newInstance(2027, 7, 19), endDate));
    }

    @IsTest
    static void eachReminderGoesOnBothChannelsOnce() {
        Opportunity sale = booking(unit('DLP-R01', Date.today().addMonths(-11), Date.today().addDays(20)), Case_DlpIssue.STAGE_ACTIVE);
        User customer = customerLogin(sale.ContactId);
        Opportunity shortOne = booking(unit('DLP-R02', Date.today().addDays(-10), Date.today().addDays(70)), Case_DlpIssue.STAGE_ACTIVE);

        Test.startTest();
        Database.executeBatch(new DlpReminderRun(new Set<Id>{ sale.Id, shortOne.Id }, Date.today()), 50);
        Test.stopTest();
        List<DLP_Reminder__c> rows = DlpReminderRun.run(new Set<Id>{ sale.Id, shortOne.Id }, Date.today());

        Assert.isTrue(rows.isEmpty(), 'QC 20.9: never sent twice.');
        Map<String, DLP_Reminder__c> byChannel = new Map<String, DLP_Reminder__c>();
        for (DLP_Reminder__c row : [SELECT Channel__c, Reminder__c, Delivery_Status__c, Opportunity__c FROM DLP_Reminder__c]) {
            byChannel.put(row.Opportunity__c + row.Channel__c, row);
        }
        Assert.areEqual(DlpReminderRun.R2, byChannel.get(sale.Id + 'Email').Reminder__c);
        Assert.areEqual('Sent', byChannel.get(sale.Id + 'Customer App').Delivery_Status__c);
        Assert.areEqual('Suppressed', byChannel.get(shortOne.Id + 'Email').Delivery_Status__c, 'QC 20.8');
        Assert.areEqual(1, [SELECT COUNT() FROM Notification__c WHERE User__c = :customer.Id]);

        // An overridden end date is a new window: its reminder is due again, once
        update new Unit__c(Id = sale.Unit__c, DLP_End_Date__c = Date.today().addDays(25),
            DLP_Override_Reason__c = 'Handover re-dated');
        List<DLP_Reminder__c> again = DlpReminderRun.run(new Set<Id>{ sale.Id }, Date.today());
        Assert.areEqual(2, again.size(), 'Reminder 2 of the new end date, on both channels: ' + again);
        Assert.isTrue(DlpReminderRun.run(new Set<Id>{ sale.Id }, Date.today()).isEmpty(), 'and only once');
    }

    @IsTest
    static void theScheduleCallsItsJobsByName() {
        Test.startTest();
        System.schedule('DLP test watch', '0 0 0 1 1 ? 2099', new DlpScheduler(DlpJobs.SLA_WATCH));
        new DlpScheduler(DlpJobs.REMINDERS).execute(null);
        Test.stopTest();
        Assert.areEqual(1, [SELECT COUNT() FROM CronTrigger WHERE CronJobDetail.Name = 'DLP test watch']);
    }

    // =================================================================== the APIs
    @IsTest
    static void theAppEndpointsAnswerPlainly() {
        Opportunity sale = activeBooking('DLP-API');
        Case ticket = waiting(sale);
        RestContext.response = new RestResponse();
        RestContext.request = new RestRequest();
        RestContext.request.requestBody = Blob.valueOf('{"ticket_id":"nonsense"}');
        API_ResolveSupportTicket.resolveTicket();
        Assert.areEqual(400, RestContext.response.statusCode);

        RestContext.response = new RestResponse();
        RestContext.request.requestBody = Blob.valueOf('{"ticket_id":"' + ticket.Id + '"}');
        API_ResolveSupportTicket.resolveTicket();
        Assert.areEqual(409, RestContext.response.statusCode, 'Only the customer may press Resolved.');

        DlpIssueController.DlpView view = DlpIssueController.load(ticket.Id);
        Assert.areEqual(Case_DlpIssue.TASK_ACK, view.openStep);
        Assert.areEqual('stopped', view.clock);
    }

    @IsTest
    static void theAppListsTicketsAndRefusesAClosedWindow() {
        Opportunity sale = activeBooking('DLP-APP');
        User customer = customerLogin(sale.ContactId);
        Case ticket = waiting(sale);
        // A second unit of the same customer, in a real tower, whose window has closed
        Project__c project = new Project__c(Name = 'DLP Test Project', Email__c = 'projects@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
        insert project;
        Block__c tower = new Block__c(Name = 'Tower DLP', Project__c = project.Id);
        insert tower;
        Floor__c floor = new Floor__c(Floor_No__c = 1, Block__c = tower.Id, Project__c = project.Id);
        insert floor;
        Unit__c closedUnit = new Unit__c(Unit_Name_Code__c = 'DLP-APP2', Floor__c = floor.Id,
            DLP_Start_Date__c = Date.today().addYears(-1), DLP_End_Date__c = Date.today().addDays(-3));
        insert closedUnit;
        insert new Opportunity(Name = 'DLP booking closed', AccountId = sale.AccountId, ContactId = sale.ContactId,
            Unit__c = closedUnit.Id, StageName = Case_DlpIssue.STAGE_ACTIVE, CloseDate = Date.today().addDays(30));
        Test.startTest();
        System.runAs(customer) {
            RestContext.response = new RestResponse();
            RestContext.request = new RestRequest();
            RestContext.request.params.put('unitId', sale.Unit__c);
            API_SupportTickets.getSupportTickets();
            String listed = RestContext.response.responseBody.toString();
            Assert.areEqual(200, RestContext.response.statusCode, listed);
            Assert.isTrue(listed.contains('"can_resolve":true'), listed);
            Assert.isTrue(listed.contains('"is_active":true'), listed);

            RestContext.response = new RestResponse();
            RestContext.request = new RestRequest();
            RestContext.request.params.put('unitId', closedUnit.Id);
            API_SupportTickets.getSupportTickets();
            listed = RestContext.response.responseBody.toString();
            Assert.isTrue(listed.contains('DLP is expired'), listed);

            RestContext.response = new RestResponse();
            RestContext.request = new RestRequest();
            RestContext.request.requestBody = Blob.valueOf(JSON.serialize(new Map<String, Object>{
                'issue_type' => Case_DlpIssue.CASE_TYPE, 'property_id' => String.valueOf(project.Id),
                'unit_number' => 'DLP-APP2', 'description' => 'Door will not close'
            }));
            API_CreateSupportTicket.createSupportTicket();
        }
        Test.stopTest();
        String answer = RestContext.response.responseBody.toString();
        Assert.areEqual(422, RestContext.response.statusCode, answer);
        Assert.isTrue(answer.contains('can no longer be raised'), 'D-25 at the service layer: ' + answer);
    }

    @IsTest
    static void theScreenRefusesWhatItShould() {
        makeTeam();
        Opportunity sale = activeBooking('DLP-SCR');
        Case ticket = inProgress(sale, 'P2');
        Test.startTest();
        List<String> refusals = new List<String>();
        for (Integer i = 0; i < 8; i++) {
            try {
                switch on i {
                    when 0 { DlpIssueController.saveTriage(ticket.Id, 'P9', TEAM, null); }
                    when 1 { DlpIssueController.regrade(ticket.Id, 'P2', 'same'); }
                    when 2 { DlpIssueController.reassign(ticket.Id, TEAM, 'same'); }
                    when 3 { DlpIssueController.resolve(ticket.Id, 'x', 'y', String.valueOf(Date.today().addDays(3))); }
                    when 4 { DlpIssueController.confirmClosure(ticket.Id, 'Fax', 'r', String.valueOf(Date.today())); }
                    when 5 { DlpIssueController.dispute(ticket.Id, ''); }
                    when 6 { DlpIssueController.addNote(ticket.Id, ''); }
                    when else { DlpIssueController.getFileLink(ticket.Id, ticket.Id); }
                }
            } catch (AuraHandledException e) {
                refusals.add(e.getMessage());
            }
        }
        Assert.areEqual(new List<DlpIssueController.Folder>(), DlpIssueController.refreshFolders(ticket.Id));
        DlpIssueController.DlpView view = DlpIssueController.load(openTask(ticket.Id, Case_DlpIssue.TASK_RESOLUTION).Id);
        Test.stopTest();
        Assert.areEqual(8, refusals.size(), String.join(refusals, ' / '));
        Assert.areEqual(Case_DlpIssue.TASK_RESOLUTION, view.openStep);
        Assert.isTrue(view.canAct);
        Assert.areEqual(3, view.severityOptions.size());
    }

    // =================================================================== Change DLP Dates (QC 13.3 / 13.5)
    @IsTest
    static void theQcTeamChangesTheDatesWithAReason() {
        Unit__c home = unit('DLP-UD1', null, null);
        Opportunity sale = booking(home, Case_DlpIssue.STAGE_HANDOVER);
        insert new Task(Subject = Case_DlpIssue.SALES_DEED_TASK, WhatId = sale.Id, Status = 'Completed');
        Assert.areEqual(Case_DlpIssue.STAGE_HANDOVER, stageOf(sale.Id), 'no dates, no DLP (QC 13.3)');

        Test.startTest();
        DlpUnitDatesController.UnitDates first = DlpUnitDatesController.save(home.Id, Date.today(), Date.today().addYears(1), null);
        Assert.areEqual(Case_DlpIssue.STAGE_ACTIVE, stageOf(sale.Id), 'entering the dates starts the DLP');
        Assert.isFalse(first.firstTime);

        String refused;
        try {
            DlpUnitDatesController.save(home.Id, Date.today(), Date.today().addYears(2), '');
        } catch (AuraHandledException e) {
            refused = e.getMessage();
        }
        Assert.isTrue(refused != null && refused.contains('reason'), 'QC 13.8: ' + refused);
        DlpUnitDatesController.save(home.Id, Date.today(), Date.today().addYears(2), 'Handover delayed by the client');
        Test.stopTest();
        Unit__c saved = [SELECT DLP_End_Date__c, DLP_Override_Reason__c FROM Unit__c WHERE Id = :home.Id];
        Assert.areEqual(Date.today().addYears(2), saved.DLP_End_Date__c);
        Assert.areEqual('Handover delayed by the client', saved.DLP_Override_Reason__c);
    }

    @IsTest
    static void onlyTheQcTeamOrCsManagerMayChangeTheDates() {
        Unit__c home = unit('DLP-UD2', Date.today().addDays(-5), Date.today().addYears(1));
        Profile sales = [SELECT Id FROM Profile WHERE Name = 'JKP - Sales' LIMIT 1];
        User seller = new User(Alias = 'dlpsale', Email = 'dlp.sales@example.com', EmailEncodingKey = 'UTF-8',
            LastName = 'Seller', LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US', ProfileId = sales.Id,
            TimeZoneSidKey = 'Asia/Colombo', UserName = 'dlp.sales.' + System.now().getTime() + '@example.com');
        insert seller;
        String refused;
        DlpUnitDatesController.UnitDates seen;
        Test.startTest();
        System.runAs(seller) {
            seen = DlpUnitDatesController.load(home.Id);
            try {
                DlpUnitDatesController.save(home.Id, Date.today(), Date.today().addYears(3), 'Because');
            } catch (AuraHandledException e) {
                refused = e.getMessage();
            }
        }
        Test.stopTest();
        Assert.isFalse(seen.canChange);
        Assert.isTrue(refused != null && refused.contains('Only the QC team'), refused);
        Assert.areEqual(Date.today().addYears(1), [SELECT DLP_End_Date__c FROM Unit__c WHERE Id = :home.Id].DLP_End_Date__c);
    }
    @IsTest
    static void theCsManagerIsKnownByTheRoleWhateverTheProfile() {
        Unit__c home = unit('DLP-UD3', Date.today().addDays(-5), Date.today().addYears(1));
        List<UserRole> managerRole = [SELECT Id FROM UserRole WHERE Name = :DlpUnitDatesController.CS_MANAGER_ROLE LIMIT 1];
        List<UserRole> executiveRole = [SELECT Id FROM UserRole WHERE Name = 'Executive Customer Service' LIMIT 1];
        if (managerRole.isEmpty() || executiveRole.isEmpty()) {
            return;   // an org without the CS roles has nobody to test this with
        }
        User manager;
        User executive;
        System.runAs(new User(Id = UserInfo.getUserId())) {
            // QA gives the CS Manager the same plain profile as the CS executives
            Profile cs = [SELECT Id FROM Profile WHERE Name = 'JKP - Customer Service' LIMIT 1];
            manager = new User(Alias = 'dlpcsm', Email = 'dlp.csm@example.com', EmailEncodingKey = 'UTF-8',
                LastName = 'CS Manager', LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US', ProfileId = cs.Id,
                UserRoleId = managerRole[0].Id, TimeZoneSidKey = 'Asia/Colombo',
                UserName = 'dlp.csm.' + System.now().getTime() + '@example.com');
            executive = new User(Alias = 'dlpcse', Email = 'dlp.cse@example.com', EmailEncodingKey = 'UTF-8',
                LastName = 'CS Executive', LanguageLocaleKey = 'en_US', LocaleSidKey = 'en_US', ProfileId = cs.Id,
                UserRoleId = executiveRole[0].Id, TimeZoneSidKey = 'Asia/Colombo',
                UserName = 'dlp.cse.' + System.now().getTime() + '@example.com');
            insert new List<User>{ manager, executive };
        }
        String refused;
        DlpUnitDatesController.UnitDates seenByExecutive;
        DlpUnitDatesController.UnitDates seenByManager;
        Test.startTest();
        System.runAs(executive) {
            seenByExecutive = DlpUnitDatesController.load(home.Id);
            try {
                DlpUnitDatesController.save(home.Id, Date.today(), Date.today().addYears(3), 'Because');
            } catch (AuraHandledException e) {
                refused = e.getMessage();
            }
        }
        System.runAs(manager) {
            seenByManager = DlpUnitDatesController.load(home.Id);
            DlpUnitDatesController.save(home.Id, Date.today(), Date.today().addYears(2), 'Handover moved by the client');
        }
        Test.stopTest();
        Assert.isFalse(seenByExecutive.canChange, 'a CS executive may not change the dates');
        Assert.isTrue(refused != null && refused.contains('Only the QC team'), refused);
        Assert.isTrue(seenByManager.canChange, 'the CS Manager may, by role');
        Assert.areEqual(Date.today().addYears(2), [SELECT DLP_End_Date__c FROM Unit__c WHERE Id = :home.Id].DLP_End_Date__c);
    }
}