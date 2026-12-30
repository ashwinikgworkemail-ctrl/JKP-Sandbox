/**
 * The Addendum lane that adds a co-purchaser, end to end (BRD ACP 01 - ACP 08).
 *
 * The real flow emails the customer, assigns tasks to Legal and Compliance and writes a party onto
 * a live booking. None of that may happen while somebody is checking the build, so the rules are
 * proved here rather than by clicking through the sandbox.
 */
@IsTest
private class Case_AddingCoPurchaserTest {

    private static final String VERIFY  = Case_AddingCoPurchaser.TASK_VERIFY_DOCS;
    private static final String CONFIRM = Case_AddingCoPurchaser.TASK_CONFIRM_ADDENDUM;
    private static final String SIGNING = Case_AddingCoPurchaser.TASK_SIGNING;

    /**
     * A checklist for the test to work against. Document Masters are records, not metadata, so a
     * test transaction starts with none at all - without this the mandatory-document rule would
     * have nothing to be missing from and would appear to pass whatever the code did.
     */
    private static void giveTheOrgAChecklist() {
        Document_Master__c master = new Document_Master__c(
            Name = 'Addendum - Adding a Co-purchaser',
            Case_Type__c = 'Addendum',
            Case_Sub_Type__c = 'adding a co-purchaser'
        );
        insert master;
        insert new List<Document_Category__c>{
            new Document_Category__c(Name = 'Customer Due Diligence Form', Document_Master__c = master.Id,
                                     Mandatory__c = true, Sort_Order__c = 1),
            new Document_Category__c(Name = 'National Identity Card', Document_Master__c = master.Id,
                                     Mandatory__c = true, Sort_Order__c = 2),
            new Document_Category__c(Name = 'Dual Citizenship Certification', Document_Master__c = master.Id,
                                     Mandatory__c = true, Condition_Field__c = 'Is_Dual_Citizen__c',
                                     Sort_Order__c = 3),
            new Document_Category__c(Name = 'Confirmed Addendum', Document_Master__c = master.Id,
                                     Mandatory__c = false, Sort_Order__c = 4),
            new Document_Category__c(Name = 'Signed Addendum', Document_Master__c = master.Id,
                                     Mandatory__c = false, Sort_Order__c = 5)
        };
    }

    /** A booking with a customer and a primary applicant already on it, as a real one has. */
    private static Opportunity giveTheOrgABooking() {
        Account buyer = new Account(Name = 'Isha Kakkar');
        insert buyer;
        Contact person = new Contact(AccountId = buyer.Id, FirstName = 'Isha', LastName = 'Kakkar',
                                     Email = 'isha@example.com');
        insert person;
        Opportunity booking = new Opportunity(
            Name = 'Unit A-101 booking', AccountId = buyer.Id, ContactId = person.Id,
            StageName = 'Handover', CloseDate = Date.today().addDays(30)
        );
        insert booking;
        insert new Applicant__c(Opportunity__c = booking.Id, Account__c = buyer.Id,
                                Contact__c = person.Id, IsPrimary__c = true);
        return booking;
    }

    private static Case raise(Opportunity booking) {
        return raise(booking, false);
    }

    private static Case raise(Opportunity booking, Boolean dualCitizen) {
        Case ticket = new Case(
            Subject = 'Adding a co-purchaser',
            Type = 'Addendum',
            Sub_Type__c = 'adding a co-purchaser',
            Status = 'New',
            Opportunity__c = booking == null ? null : booking.Id,
            AccountId = booking == null ? null : booking.AccountId,
            Is_Dual_Citizen__c = dualCitizen,
            Co_Purchaser_Salutation__c = 'Mr.',
            Co_Purchaser_First_Name__c = 'Ruwan',
            Co_Purchaser_Last_Name__c = 'Perera',
            Co_Purchaser_Phone__c = '0771234509',
            Co_Purchaser_Email__c = 'ruwan@example.com',
            Co_Purchaser_NIC__c = '901234567V',
            Co_Purchaser_Permanent_Address__Street__s = '12 Galle Road',
            Co_Purchaser_Permanent_Address__City__s = 'Colombo',
            Co_Purchaser_Permanent_Address__CountryCode__s = 'LK',
            Co_Purchaser_Permanent_Address__StateCode__s = '11',
            Co_Purchaser_Permanent_Address__PostalCode__s = '00300',
            Co_Purchaser_Same_Address__c = true,
            Signing_Date__c = Date.today(),
            Upload_Date__c = Date.today()
        );
        insert ticket;
        return ticket;
    }

    private static Task taskOn(Id caseId, String subject) {
        List<Task> found = [
            SELECT Id, Subject, Status, OwnerId, Description FROM Task
            WHERE WhatId = :caseId AND Subject = :subject AND IsClosed = false
            ORDER BY CreatedDate DESC LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    // "Completed" is the only Task status this org flags as closed, so it is the only one a person
    // can pick to finish a task. Closing them any other way would not test what really happens.
    private static void close(Task record) {
        record.Status = 'Completed';
        update record;
    }

    private static String errorFrom(Task record) {
        try {
            close(record);
        } catch (DmlException refused) {
            return refused.getDmlMessage(0);
        }
        return null;
    }

    /** Puts a file in a case's folder, making the folder first if the case has not got one. */
    private static void fileIn(Id caseId, String folderName) {
        List<Document__c> existing = [
            SELECT Id FROM Document__c WHERE Case__c = :caseId AND Name = :folderName LIMIT 1
        ];
        Document__c folder = existing.isEmpty()
            ? new Document__c(Name = folderName, Case__c = caseId)
            : existing[0];
        if (existing.isEmpty()) {
            insert folder;
        }
        insert new Sub_Document__c(Name = folderName + ' scan', Document__c = folder.Id);
    }

    private static void fileEveryMandatoryDocument(Id caseId) {
        for (Document_Category__c category :
                DocumentCreationHandler.checklistsFor(new List<Case>{ new Case(Id = caseId) }).get(caseId)) {
            if (category.Mandatory__c == true) {
                fileIn(caseId, category.Name);
            }
        }
    }

    private static void walkToSigning(Case ticket) {
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));
        fileIn(ticket.Id, 'Confirmed Addendum');
        close(taskOn(ticket.Id, CONFIRM));
    }

    // =================================================================== raising the ticket
    @IsTest
    static void raisingTheTicketAsksCustomerServiceToVerifyTheCoPurchaser() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();

        Test.startTest();
        Case ticket = raise(booking);
        Test.stopTest();

        Assert.isNotNull(taskOn(ticket.Id, VERIFY),
            'Raising a co-purchaser addendum should put the verification to Customer Service.');
        Assert.isNull(taskOn(ticket.Id, CONFIRM),
            'Legal has nothing to confirm until the co-purchaser is verified.');
    }

    @IsTest
    static void theExistingPurchasersDetailsComeOffTheirOwnRecord() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();

        Test.startTest();
        Case ticket = raise(booking);
        Test.stopTest();

        Case saved = [SELECT Name__c, AccountId FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual('Isha Kakkar', saved.Name__c,
            'The existing purchaser should be filled in from the customer record, not typed again.');
    }

    @IsTest
    static void theCommunicationAddressFollowsThePermanentOneWhileTheyAreTheSame() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();

        Test.startTest();
        Case ticket = raise(booking);
        Test.stopTest();

        Case saved = [
            SELECT Co_Purchaser_Communication_Address__City__s,
                   Co_Purchaser_Communication_Address__Street__s
            FROM Case WHERE Id = :ticket.Id
        ];
        Assert.areEqual('Colombo', saved.Co_Purchaser_Communication_Address__City__s,
            'With "same as permanent" ticked the communication address should hold a copy, not a blank.');
    }

    @IsTest
    static void anotherKindOfAddendumIsLeftToItsOwnLane() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();

        Test.startTest();
        Case ticket = new Case(Subject = 'Adding a car park', Type = 'Addendum',
            Sub_Type__c = 'Adding car park', Status = 'New', Opportunity__c = booking.Id);
        insert ticket;
        Test.stopTest();

        Assert.isNull(taskOn(ticket.Id, VERIFY),
            'Only "adding a co-purchaser" belongs to this lane - a car park addendum has its own.');
    }

    // =================================================================== ACP 02: verification
    @IsTest
    static void theVerificationCannotBeClosedWithADocumentMissing() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());

        Test.startTest();
        fileIn(ticket.Id, 'Customer Due Diligence Form');          // one of the two, not both
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(refusal, 'Closing with a mandatory document missing should be refused.');
        Assert.isTrue(refusal.contains('National Identity Card'),
            'The refusal should name what is actually missing. It said: ' + refusal);
    }

    @IsTest
    static void theVerificationCannotBeClosedWithTheCoPurchaserHalfEntered() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);
        update new Case(Id = ticket.Id, Co_Purchaser_Email__c = null, Co_Purchaser_Phone__c = null);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(refusal, 'A half-entered co-purchaser should not close the step.');
        Assert.isTrue(refusal.contains('Email') && refusal.contains('Phone'),
            'Both blanks should be named at once, not one per attempt. It said: ' + refusal);
    }

    @IsTest
    static void aDualCitizenIsAskedForTheirCertificateAndNobodyElseIs() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();

        Test.startTest();
        Case plain = raise(booking, false);
        Case dual = raise(booking, true);
        Test.stopTest();

        Set<String> plainList = new Set<String>();
        for (Document_Category__c c :
                DocumentCreationHandler.checklistsFor(new List<Case>{ plain }).get(plain.Id)) {
            plainList.add(c.Name);
        }
        Set<String> dualList = new Set<String>();
        for (Document_Category__c c :
                DocumentCreationHandler.checklistsFor(new List<Case>{ dual }).get(dual.Id)) {
            dualList.add(c.Name);
        }
        Assert.isFalse(plainList.contains('Dual Citizenship Certification'),
            'Somebody holding one passport should never be asked for a dual citizenship certificate.');
        Assert.isTrue(dualList.contains('Dual Citizenship Certification'),
            'A dual citizen should be asked for their certificate.');
    }

    @IsTest
    static void everyBoxOnTheCoPurchaserStepIsAskedFor() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);
        // Strip the lot, as a half-finished form would be
        update new Case(Id = ticket.Id, Co_Purchaser_Salutation__c = null,
            Co_Purchaser_NIC__c = null, Co_Purchaser_Permanent_Address__Street__s = null,
            Co_Purchaser_Permanent_Address__City__s = null,
            Co_Purchaser_Permanent_Address__PostalCode__s = null);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(refusal, 'A half-finished form should not close the step.');
        for (String wanted : new List<String>{
            'Title', 'NIC', 'Permanent Address Street', 'Permanent Address City',
            'Permanent Address Pin Code'
        }) {
            Assert.isTrue(refusal.contains(wanted),
                'The refusal should name ' + wanted + '. It said: ' + refusal);
        }
    }

    @IsTest
    static void acountryWithNoDistrictsIsNotAskedForOne() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);
        // Gibraltar has no districts in this org's list, so asking for one would be unanswerable
        update new Case(Id = ticket.Id,
            Co_Purchaser_Permanent_Address__StateCode__s = null,
            Co_Purchaser_Permanent_Address__CountryCode__s = 'GI');

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNull(refusal,
            'A country with no districts should not have one demanded of it. It said: ' + refusal);
    }

    @IsTest
    static void acountryThatHasDistrictsIsAskedForOne() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);
        update new Case(Id = ticket.Id, Co_Purchaser_Permanent_Address__StateCode__s = null);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(refusal, 'Sri Lanka has districts, so one is required.');
        Assert.isTrue(refusal.contains('State / District'),
            'The refusal should name the district. It said: ' + refusal);
    }

    @IsTest
    static void aSeparateCommunicationAddressIsAskedForInFull() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);
        // Untick "same as permanent" and the copy stops being kept, so it has to be typed
        update new Case(Id = ticket.Id, Co_Purchaser_Same_Address__c = false,
            Co_Purchaser_Communication_Address__Street__s = null,
            Co_Purchaser_Communication_Address__City__s = null,
            Co_Purchaser_Communication_Address__CountryCode__s = null,
            Co_Purchaser_Communication_Address__PostalCode__s = null);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(refusal, 'A separate communication address has to be filled in.');
        Assert.isTrue(refusal.contains('Communication Address Street'),
            'The refusal should name the communication address. It said: ' + refusal);
    }

    @IsTest
    static void whileTheAddressesAreTheSameOnlyOneIsAskedFor() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNull(refusal,
            'With "same as permanent" ticked the copy is kept for you, so nothing more is owed. '
                + 'It said: ' + refusal);
    }

    // =================================================================== ACP 03 + 04
    @IsTest
    static void verifyingTheCoPurchaserTellsComplianceAndSendsTheAddendumToLegal() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());

        Test.startTest();
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(taskOn(ticket.Id, CONFIRM),
            'Closing the verification should raise Legal\'s task to confirm the addendum.');
        Case saved = [SELECT Compliance_Outcome__c, Status FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual('Pending Review', saved.Compliance_Outcome__c,
            'Compliance should have something to act on, not a blank field (ACP 03.5).');
        Assert.areEqual('New', saved.Status,
            'The ticket stays open until signing - the status is never a running commentary.');
    }

    // =================================================================== ACP 04 + 05
    @IsTest
    static void legalCannotCloseWithoutTheConfirmedAddendum() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, CONFIRM));
        Test.stopTest();

        Assert.isNotNull(refusal, 'Legal should not be able to close with nothing attached.');
        Assert.isTrue(refusal.contains('Confirmed Addendum'),
            'The refusal should name the folder to attach it to. It said: ' + refusal);
    }

    @IsTest
    static void legalsClosureIssuesTheAddendumAndRaisesSigning() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));
        fileIn(ticket.Id, 'Confirmed Addendum');

        Test.startTest();
        close(taskOn(ticket.Id, CONFIRM));
        Test.stopTest();

        Case saved = [SELECT Addendum_Issued_On__c, Addendum_Sent_To__c FROM Case WHERE Id = :ticket.Id];
        Assert.isNotNull(saved.Addendum_Issued_On__c,
            'Legal\'s closure is what issues the addendum, and the ticket should evidence it.');
        Assert.isTrue(saved.Addendum_Sent_To__c.contains('ruwan@example.com'),
            'The co-purchaser being added is one of the people it goes to (ACP 05.2). It went to: '
                + saved.Addendum_Sent_To__c);
        Assert.isNotNull(taskOn(ticket.Id, SIGNING), 'Signing should follow Legal\'s confirmation.');
    }

    // =================================================================== ACP 06 - 08
    @IsTest
    static void signingCannotCloseWithoutTheSignedCopyAndItsDates() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        walkToSigning(ticket);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        Assert.isNotNull(refusal, 'Signing should not close with nothing signed.');
        Assert.isTrue(refusal.contains('Signed Addendum'),
            'The refusal should name the folder. It said: ' + refusal);
    }

    @IsTest
    static void aSigningDateAfterTheUploadDateIsRefused() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');
        update new Case(Id = ticket.Id, Signing_Date__c = Date.today(),
                        Upload_Date__c = Date.today().addDays(-2));

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        Assert.isNotNull(refusal, 'A deed cannot be uploaded before it was signed.');
        Assert.isTrue(refusal.contains('later than the Upload Date'),
            'The refusal should say which way round the dates go. It said: ' + refusal);
    }

    @IsTest
    static void signingAddsTheCoPurchaserToTheBookingAndClosesTheTicket() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking);
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        close(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        Case saved = [
            SELECT Status, AccountId, Opportunity__c, Co_Purchaser_Account__c,
                   Co_Purchaser_Contact__c, Co_Purchaser_Applicant__c
            FROM Case WHERE Id = :ticket.Id
        ];
        Assert.areEqual('Closed', saved.Status, 'The ticket closes itself once signing is done (ACP 08.1).');
        Assert.isNotNull(saved.Co_Purchaser_Applicant__c,
            'The co-purchaser should now be a party on the booking.');

        List<Applicant__c> parties = [
            SELECT Account__c, Account__r.Name, IsPrimary__c FROM Applicant__c
            WHERE Opportunity__c = :booking.Id ORDER BY IsPrimary__c DESC
        ];
        Assert.areEqual(2, parties.size(), 'The booking should have gained exactly one party.');
        Assert.areEqual('Isha Kakkar', parties[0].Account__r.Name,
            'The existing purchaser stays the primary owner - this flow ADDS a party (ACP 01.5).');
        Assert.isTrue(parties[0].IsPrimary__c, 'The existing purchaser stays primary.');
        Assert.isFalse(parties[1].IsPrimary__c, 'The co-purchaser joins as a second party, never the first.');
        Assert.areEqual(saved.Co_Purchaser_Account__c, parties[1].Account__c,
            'The party added should be the one the ticket names.');
    }

    @IsTest
    static void theCoPurchaserIsFiledAsACustomerNotAChannelPartner() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking);
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        close(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        Case saved = [SELECT Co_Purchaser_Account__c FROM Case WHERE Id = :ticket.Id];
        Account added = [SELECT RecordTypeId FROM Account WHERE Id = :saved.Co_Purchaser_Account__c];
        Id customer = Case_DeedOfAssignment.customerRecordTypeId();
        Assert.isNotNull(customer, 'The org should have an active Customer record type.');
        Assert.areEqual(customer, added.RecordTypeId,
            'A co-purchaser is a buyer. Filed as a Channel Partner they collect a partner\'s '
                + 'document folders and their SharePoint folder lands under "Channel Partner".');
    }

    @IsTest
    static void theBookingItselfIsLeftExactlyAsItWas() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking);
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        close(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        Opportunity after = [SELECT StageName, AccountId, ContactId FROM Opportunity WHERE Id = :booking.Id];
        Assert.areEqual('Handover', after.StageName,
            'Adding a co-purchaser changes nothing about the sale itself (ACP 07.2).');
        Assert.areEqual(booking.AccountId, after.AccountId,
            'The booking still belongs to the existing purchaser.');
        Case saved = [SELECT AccountId FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual(booking.AccountId, saved.AccountId,
            'The ticket still records who held the unit when the addendum was raised.');
    }

    @IsTest
    static void aPersonAlreadyOnTheBookingIsNotAddedTwice() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();
        // The "co-purchaser" entered is the person who already holds the booking: same name, same
        // phone, which is how the booking form recognises one applicant as another.
        Account existing = [SELECT Id FROM Account WHERE Name = 'Isha Kakkar' LIMIT 1];
        update new Account(Id = existing.Id, Phone = '0771234509');
        Case ticket = raise(booking);
        update new Case(Id = ticket.Id, Co_Purchaser_First_Name__c = 'Isha',
                        Co_Purchaser_Last_Name__c = 'Kakkar');
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        close(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        Assert.areEqual(1, [SELECT COUNT() FROM Applicant__c WHERE Opportunity__c = :booking.Id],
            'Somebody already on the booking should be recognised, not added a second time.');
    }

    @IsTest
    static void aBookingWithNoPartiesAtAllGetsItsPrimaryBack() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();
        delete [SELECT Id FROM Applicant__c WHERE Opportunity__c = :booking.Id];
        Case ticket = raise(booking);
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        close(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        List<Applicant__c> parties = [
            SELECT Account__r.Name, IsPrimary__c FROM Applicant__c
            WHERE Opportunity__c = :booking.Id ORDER BY IsPrimary__c DESC
        ];
        Assert.areEqual(2, parties.size(),
            'A booking captured before applicants existed should end up with both parties on it.');
        Assert.areEqual('Isha Kakkar', parties[0].Account__r.Name,
            'A joint purchase with no primary owner is not an answer - the existing purchaser takes it.');
    }

    @IsTest
    static void aTicketWithNoBookingSaysSoRatherThanFailingQuietly() {
        giveTheOrgAChecklist();
        Case ticket = raise(null);
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));
        fileIn(ticket.Id, 'Confirmed Addendum');
        close(taskOn(ticket.Id, CONFIRM));
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        close(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        Case saved = [SELECT Status, Co_Purchaser_Applicant__c FROM Case WHERE Id = :ticket.Id];
        Assert.isNull(saved.Co_Purchaser_Applicant__c,
            'With no booking there is nothing to add the co-purchaser to.');
        Assert.areEqual('Closed', saved.Status,
            'The ticket still closes - the problem is reported to the officer, not left hanging.');
    }

    // =================================================================== the Next Action screen
    @IsTest
    static void theScreenShowsTheStepTheTicketIsWaitingOn() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());

        Test.startTest();
        AddendumCoPurchaserController.CoPurchaserView atStart =
            AddendumCoPurchaserController.load(String.valueOf(ticket.Id));
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));
        AddendumCoPurchaserController.CoPurchaserView withLegal =
            AddendumCoPurchaserController.load(String.valueOf(ticket.Id));
        Test.stopTest();

        Assert.areEqual(VERIFY, atStart.openStep, 'A fresh ticket is waiting on Customer Service.');
        Assert.areEqual(CONFIRM, withLegal.openStep, 'Once verified it is waiting on Legal.');
        Assert.areEqual('Isha Kakkar', atStart.existingPurchaser,
            'The screen should name who already holds the unit.');
    }

    @IsTest
    static void theScreenSaysNothingToDoOnAnotherKindOfAddendum() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();
        Case ticket = new Case(Subject = 'Adding a car park', Type = 'Addendum',
            Sub_Type__c = 'Adding car park', Status = 'New', Opportunity__c = booking.Id);
        insert ticket;

        Test.startTest();
        AddendumCoPurchaserController.CoPurchaserView view =
            AddendumCoPurchaserController.load(String.valueOf(ticket.Id));
        Test.stopTest();

        Assert.isFalse(view.isCoPurchaserLane,
            'A car park addendum is not this lane, and the screen should say so.');
        Assert.isNull(view.openStep, 'It should offer no step to finish.');
    }

    @IsTest
    static void theScreenSavesTheCoPurchaserAndFinishesTheStep() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);

        Map<String, Object> typed = new Map<String, Object>{
            'salutation' => 'Mr.', 'firstName' => 'Nimal', 'lastName' => 'Silva',
            'phone' => '0712223344', 'email' => 'nimal@example.com', 'nic' => '901234567V',
            'street' => '5 Flower Road', 'city' => 'Kandy', 'countryCode' => 'LK',
            'stateCode' => '11', 'postalCode' => '20000', 'sameAddress' => true,
            'cStreet' => '5 Flower Road', 'cCity' => 'Kandy', 'cCountryCode' => 'LK',
            'cStateCode' => '11', 'cPostalCode' => '20000'
        };

        Test.startTest();
        AddendumCoPurchaserController.saveAndCloseVerifyTask(String.valueOf(ticket.Id), typed);
        Test.stopTest();

        Case saved = [SELECT Co_Purchaser_First_Name__c, Co_Purchaser_Last_Name__c,
                             Co_Purchaser_Permanent_Address__City__s FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual('Nimal', saved.Co_Purchaser_First_Name__c, 'The screen should save what was typed.');
        Assert.areEqual('Kandy', saved.Co_Purchaser_Permanent_Address__City__s, 'Including the address.');
        Assert.isNull(taskOn(ticket.Id, VERIFY), 'And finish the step.');
        Assert.isNotNull(taskOn(ticket.Id, CONFIRM), 'Which moves the ticket on to Legal.');
    }

    @IsTest
    static void theScreenExplainsARefusedClosureInPlainWords() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());      // nothing uploaded

        Test.startTest();
        String told = null;
        try {
            AddendumCoPurchaserController.saveAndCloseVerifyTask(
                String.valueOf(ticket.Id), new Map<String, Object>{ 'firstName' => 'Nimal' });
        } catch (Exception refused) {
            told = refused.getMessage();
        }
        Test.stopTest();

        Assert.isNotNull(told, 'Closing with nothing uploaded should be refused.');
        Assert.isFalse(told.contains('FIELD_CUSTOM_VALIDATION_EXCEPTION'),
            'What the person reads should be the sentence, not the machinery. They were told: ' + told);
    }

    @IsTest
    static void legalsRemarkIsKeptOnLegalsOwnTask() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));
        fileIn(ticket.Id, 'Confirmed Addendum');

        Test.startTest();
        AddendumCoPurchaserController.confirmAddendum(String.valueOf(ticket.Id), 'Ownership terms checked.', null);
        Test.stopTest();

        Task legal = [SELECT Description FROM Task
                      WHERE WhatId = :ticket.Id AND Subject = :CONFIRM LIMIT 1];
        Assert.isTrue(legal.Description.contains('Ownership terms checked.'),
            'Legal\'s note belongs on Legal\'s task.');
        Case saved = [SELECT Compliance_Comments__c FROM Case WHERE Id = :ticket.Id];
        Assert.isTrue(String.isBlank(saved.Compliance_Comments__c),
            'It must not be filed under Compliance\'s name.');
    }

    @IsTest
    static void theScreenOffersTheCountriesAndTheirOwnStates() {
        Test.startTest();
        List<AddendumCoPurchaserController.Option> countries =
            AddendumCoPurchaserController.getCountryOptions();
        List<AddendumCoPurchaserController.Option> states =
            AddendumCoPurchaserController.getStateOptions('LK');
        List<AddendumCoPurchaserController.Option> none =
            AddendumCoPurchaserController.getStateOptions(null);
        Test.stopTest();

        Assert.isFalse(countries.isEmpty(), 'The country list should not be empty.');
        Assert.isFalse(states.isEmpty(), 'Sri Lanka has districts and they should be offered.');
        Assert.isTrue(none.isEmpty(), 'With no country chosen there is nothing to offer.');
    }

    @IsTest
    static void theScreenCanBeOpenedFromTheTaskAsWellAsTheCase() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        Task verify = taskOn(ticket.Id, VERIFY);

        Test.startTest();
        AddendumCoPurchaserController.CoPurchaserView view =
            AddendumCoPurchaserController.load(String.valueOf(verify.Id));
        Test.stopTest();

        Assert.areEqual(ticket.Id, view.caseId,
            'Opened from a task, the screen should still work on its case.');
    }

    @IsTest
    static void closingAStepThatIsAlreadyClosedSaysSo() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));

        Test.startTest();
        String told = null;
        try {
            AddendumCoPurchaserController.saveAndCloseVerifyTask(
                String.valueOf(ticket.Id), new Map<String, Object>());
        } catch (Exception refused) {
            told = refused.getMessage();
        }
        Test.stopTest();

        Assert.isNotNull(told, 'There is no open verification task left to close.');
        Assert.isTrue(told.contains('no open'),
            'And the person should be told that rather than a stack trace. They were told: ' + told);
    }

    @IsTest
    static void theScreenReportsWhichFoldersStillNeedAFile() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileIn(ticket.Id, 'Customer Due Diligence Form');
        insert new Document__c(Name = 'National Identity Card', Case__c = ticket.Id);

        Test.startTest();
        List<AddendumCoPurchaserController.Folder> folders =
            AddendumCoPurchaserController.refreshFolders(String.valueOf(ticket.Id));
        Test.stopTest();

        Map<String, AddendumCoPurchaserController.Folder> byName =
            new Map<String, AddendumCoPurchaserController.Folder>();
        for (AddendumCoPurchaserController.Folder folder : folders) {
            byName.put(folder.name, folder);
        }
        Assert.isTrue(byName.get('Customer Due Diligence Form').hasFile,
            'A folder with a file in it should say so.');
        Assert.isFalse(byName.get('National Identity Card').hasFile,
            'An empty folder should say so too.');
        Assert.isTrue(byName.get('National Identity Card').mandatory,
            'And whether it is one the checklist insists on.');
    }

    @IsTest
    static void theSigningScreenRecordsTheDatesAndFinishes() {
        giveTheOrgAChecklist();
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking);
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        AddendumCoPurchaserController.recordSigning(String.valueOf(ticket.Id),
            String.valueOf(Date.today().addDays(-1)), String.valueOf(Date.today()));
        Test.stopTest();

        Case saved = [SELECT Status, Signing_Date__c, Upload_Date__c, Co_Purchaser_Applicant__c
                      FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual(Date.today().addDays(-1), saved.Signing_Date__c, 'The signing date is recorded.');
        Assert.areEqual('Closed', saved.Status, 'And the ticket closes.');
        Assert.isNotNull(saved.Co_Purchaser_Applicant__c, 'And the party is on the booking.');
    }

    @IsTest
    static void aDateTheScreenCannotReadIsRefusedPlainly() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        String told = null;
        try {
            AddendumCoPurchaserController.recordSigning(String.valueOf(ticket.Id), 'not a date', null);
        } catch (Exception refused) {
            told = refused.getMessage();
        }
        Test.stopTest();

        Assert.isNotNull(told, 'Nonsense in a date box should be refused.');
        Assert.isTrue(told.contains('not a date'), 'And the refusal should quote it back: ' + told);
    }

    // =================================================================== the progress panel
    @IsTest
    static void theProgressPanelFollowsThisLaneToo() {
        giveTheOrgAChecklist();
        Case ticket = raise(giveTheOrgABooking());
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));

        Test.startTest();
        CaseDoaGuideController.GuideView view = CaseDoaGuideController.load(ticket.Id);
        Test.stopTest();

        Assert.isTrue(view.applies, 'The panel should cover a co-purchaser addendum.');
        Assert.isFalse(view.showApproval,
            'This lane has no approval step, so the panel should not show an approval that never comes.');
        Assert.areEqual(3, view.steps.size(), 'The lane has three steps.');
    }
}