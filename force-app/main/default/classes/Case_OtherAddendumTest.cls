/**
 * The Addendum lane for every change except adding a co-purchaser (BRD OAD 01 - OAD 07).
 *
 * Six sub types share one flow, so the tests are built the same way: the chain is proved once, and
 * what each sub type asks for ON TOP of the chain is proved per sub type.
 */
@IsTest
private class Case_OtherAddendumTest {

    private static final String VERIFY  = Case_OtherAddendum.TASK_VERIFY_DOCS;
    private static final String CONFIRM = Case_OtherAddendum.TASK_CONFIRM;
    private static final String SIGNING = Case_OtherAddendum.TASK_SIGNING;

    /** A checklist for the sub type under test. Document Masters are records, not metadata. */
    private static void giveTheOrgAChecklist(String subType) {
        Document_Master__c master = new Document_Master__c(
            Name = ('Addendum - ' + subType).left(80),
            Case_Type__c = 'Addendum',
            Case_Sub_Type__c = subType
        );
        insert master;
        insert new List<Document_Category__c>{
            new Document_Category__c(Name = 'Customer Request Letter', Document_Master__c = master.Id,
                                     Mandatory__c = true, Sort_Order__c = 1),
            new Document_Category__c(Name = 'Confirmed Addendum', Document_Master__c = master.Id,
                                     Mandatory__c = false, Sort_Order__c = 2),
            new Document_Category__c(Name = 'Signed Addendum', Document_Master__c = master.Id,
                                     Mandatory__c = false, Sort_Order__c = 3)
        };
    }

    private static Opportunity giveTheOrgABooking() {
        Account buyer = new Account(Name = 'Isha Kakkar');
        insert buyer;
        Contact person = new Contact(AccountId = buyer.Id, FirstName = 'Isha', LastName = 'Kakkar',
                                     Email = 'isha@example.com');
        insert person;
        Opportunity booking = new Opportunity(Name = 'Unit A-101 booking', AccountId = buyer.Id,
            ContactId = person.Id, StageName = 'Handover', CloseDate = Date.today().addDays(30));
        insert booking;
        insert new Applicant__c(Opportunity__c = booking.Id, Account__c = buyer.Id,
                                Contact__c = person.Id, IsPrimary__c = true);
        return booking;
    }

    /** A second, non-primary party, for the removal tests. */
    private static Applicant__c giveTheBookingAJointOwner(Opportunity booking) {
        Account joint = new Account(Name = 'Ruwan Perera');
        insert joint;
        Contact person = new Contact(AccountId = joint.Id, FirstName = 'Ruwan', LastName = 'Perera');
        insert person;
        Applicant__c party = new Applicant__c(Opportunity__c = booking.Id, Account__c = joint.Id,
                                              Contact__c = person.Id, IsPrimary__c = false);
        insert party;
        return party;
    }

    private static Case raise(Opportunity booking, String subType) {
        Case ticket = new Case(
            Subject = 'Addendum - ' + subType,
            Type = 'Addendum',
            Sub_Type__c = subType,
            Status = 'New',
            Opportunity__c = booking == null ? null : booking.Id,
            AccountId = booking == null ? null : booking.AccountId,
            Addendum_Change_Summary__c = 'The customer asked for this change.',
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

    private static void fileIn(Id caseId, String folderName) {
        List<Document__c> existing = [
            SELECT Id FROM Document__c WHERE Case__c = :caseId AND Name = :folderName LIMIT 1
        ];
        Document__c folder = existing.isEmpty()
            ? new Document__c(Name = folderName, Case__c = caseId) : existing[0];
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

    // =================================================================== intake
    @IsTest
    static void everySubTypeOfThisLaneRaisesItsVerificationTask() {
        Opportunity booking = giveTheOrgABooking();
        List<String> subTypes = new List<String>{
            'Adding car park', 'Removing car park', 'Unit customization',
            'Removing co-purchaser', 'Rectification', 'Other Price change'
        };

        Test.startTest();
        List<Case> raised = new List<Case>();
        for (String subType : subTypes) {
            raised.add(raise(booking, subType));
        }
        Test.stopTest();

        for (Case ticket : raised) {
            Assert.isNotNull(taskOn(ticket.Id, VERIFY),
                'Every sub type of this lane should put the verification to Customer Service. '
                    + ticket.Sub_Type__c + ' did not.');
        }
    }

    @IsTest
    static void addingACoPurchaserIsLeftToItsOwnLane() {
        Opportunity booking = giveTheOrgABooking();

        Test.startTest();
        Case ticket = raise(booking, 'adding a co-purchaser');
        Test.stopTest();

        Assert.isNull(taskOn(ticket.Id, VERIFY),
            'Adding a co-purchaser has its own lane and must not be picked up by this one.');
    }

    @IsTest
    static void theTicketOpensNewAndStaysThereUntilTheEnd() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();

        Test.startTest();
        Case ticket = raise(booking, 'Rectification');
        Test.stopTest();

        Case saved = [SELECT Status FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual('New', saved.Status,
            'An Addendum uses New and Closed only - the status is never a running commentary.');
    }

    // =================================================================== OAD 02: what each type asks for
    @IsTest
    static void theChangeItselfHasToBeWrittenDown() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');
        fileEveryMandatoryDocument(ticket.Id);
        update new Case(Id = ticket.Id, Addendum_Change_Summary__c = null);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(refusal, 'An addendum with no change recorded cannot be verified.');
        Assert.isTrue(refusal.contains('Change Being Made'),
            'The refusal should name it. It said: ' + refusal);
    }

    @IsTest
    static void aPriceAffectingTypeHasToCarryBothAmounts() {
        giveTheOrgAChecklist('Other Price change');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Other Price change');
        fileEveryMandatoryDocument(ticket.Id);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(refusal, 'A price change needs its amounts.');
        Assert.isTrue(refusal.contains('Amount After Change') && refusal.contains('Amount Before Change'),
            'Both amounts should be named. It said: ' + refusal);
    }

    @IsTest
    static void aRectificationIsNotAskedForAnAmount() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');
        fileEveryMandatoryDocument(ticket.Id);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNull(refusal,
            'A rectification does not move money, so no amount should be demanded. It said: ' + refusal);
    }

    @IsTest
    static void aCarParkTypeHasToSayHowMany() {
        giveTheOrgAChecklist('Adding car park');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Adding car park');
        fileEveryMandatoryDocument(ticket.Id);
        update new Case(Id = ticket.Id, Amount_Before_Addendum__c = 100, Amount_After_Addendum__c = 150);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(refusal, 'Finance adjusts the car-park line by hand and needs the count.');
        Assert.isTrue(refusal.contains('Number of Car Parks'),
            'The refusal should name it. It said: ' + refusal);
    }

    @IsTest
    static void aRemovalHasToNameTheJointOwner() {
        giveTheOrgAChecklist('Removing co-purchaser');
        Opportunity booking = giveTheOrgABooking();
        giveTheBookingAJointOwner(booking);
        Case ticket = raise(booking, 'Removing co-purchaser');
        fileEveryMandatoryDocument(ticket.Id);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(refusal, 'A removal has to say who is being removed.');
        Assert.isTrue(refusal.contains('Co-purchaser Being Removed'),
            'The refusal should name it. It said: ' + refusal);
    }

    @IsTest
    static void thePrimaryOwnerCannotBeRemovedByAnAddendum() {
        giveTheOrgAChecklist('Removing co-purchaser');
        Opportunity booking = giveTheOrgABooking();
        Applicant__c primary = [SELECT Id FROM Applicant__c WHERE Opportunity__c = :booking.Id LIMIT 1];
        Case ticket = raise(booking, 'Removing co-purchaser');
        fileEveryMandatoryDocument(ticket.Id);
        update new Case(Id = ticket.Id, Applicant_To_Remove__c = primary.Id);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(refusal, 'Taking the primary owner off is a Deed of Assignment, not an addendum.');
        Assert.isTrue(refusal.contains('primary owner cannot'),
            'The refusal should explain why. It said: ' + refusal);
    }

    @IsTest
    static void theVerificationCannotBeClosedWithADocumentMissing() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(refusal, 'Closing with a mandatory document missing should be refused.');
        Assert.isTrue(refusal.contains('Customer Request Letter'),
            'The refusal should name what is missing. It said: ' + refusal);
    }

    // =================================================================== OAD 03 + 04
    @IsTest
    static void verifyingTellsComplianceAndSendsTheAddendumToLegal() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');

        Test.startTest();
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));
        Test.stopTest();

        Assert.isNotNull(taskOn(ticket.Id, CONFIRM), 'Legal should be given the addendum to confirm.');
        Case saved = [SELECT Compliance_Outcome__c FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual('Pending Review', saved.Compliance_Outcome__c,
            'Compliance should have something to act on (OAD 03.5).');
    }

    @IsTest
    static void legalCannotCloseWithoutTheConfirmedAddendum() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, CONFIRM));
        Test.stopTest();

        Assert.isNotNull(refusal, 'Legal should not close with nothing attached.');
        Assert.isTrue(refusal.contains('Confirmed Addendum'),
            'The refusal should name the folder. It said: ' + refusal);
    }

    @IsTest
    static void legalCannotConfirmAPriceChangeNobodyApproved() {
        giveTheOrgAChecklist('Other Price change');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Other Price change');
        update new Case(Id = ticket.Id, Amount_Before_Addendum__c = 100, Amount_After_Addendum__c = 150);
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));
        fileIn(ticket.Id, 'Confirmed Addendum');

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, CONFIRM));
        Test.stopTest();

        Assert.isNotNull(refusal, 'OAD 04.3: the amount AND its approval must be present.');
        Assert.isTrue(refusal.contains('approved the revised amount'),
            'The refusal should say what is missing. It said: ' + refusal);
    }

    @IsTest
    static void aNonPriceTypeNeedsNoAmountApproval() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));
        fileIn(ticket.Id, 'Confirmed Addendum');

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, CONFIRM));
        Test.stopTest();

        Assert.isNull(refusal,
            'A rectification changes no price, so no approval is owed. It said: ' + refusal);
    }

    @IsTest
    static void legalsClosureIssuesTheAddendumAndRaisesSigning() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));
        fileIn(ticket.Id, 'Confirmed Addendum');

        Test.startTest();
        close(taskOn(ticket.Id, CONFIRM));
        Test.stopTest();

        Case saved = [SELECT Addendum_Issued_On__c, Addendum_Sent_To__c FROM Case WHERE Id = :ticket.Id];
        Assert.isNotNull(saved.Addendum_Issued_On__c,
            'Legal\'s closure issues the addendum, and the ticket should evidence it.');
        Assert.isNotNull(taskOn(ticket.Id, SIGNING), 'Signing should follow.');
    }

    // =================================================================== OAD 06 + 07
    @IsTest
    static void signingCannotCloseWithoutTheSignedCopyAndItsDates() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');
        walkToSigning(ticket);

        Test.startTest();
        String refusal = errorFrom(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        Assert.isNotNull(refusal, 'Signing should not close with nothing signed.');
        Assert.isTrue(refusal.contains('Signed Addendum'),
            'The refusal should name the folder. It said: ' + refusal);
    }

    @IsTest
    static void signingTellsFinanceAndClosesTheTicket() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        close(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        Case saved = [SELECT Status, Finance_Notified_On__c FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual('Closed', saved.Status, 'The ticket closes itself once signing is done.');
        Assert.isNotNull(saved.Finance_Notified_On__c,
            'Finance is told to act by hand - this lane is not integrated to SAP (OAD 07).');
    }

    @IsTest
    static void aRemovalTakesTheJointOwnerOffTheBookingAndRecordsWhoItWas() {
        giveTheOrgAChecklist('Removing co-purchaser');
        Opportunity booking = giveTheOrgABooking();
        Applicant__c joint = giveTheBookingAJointOwner(booking);
        Case ticket = raise(booking, 'Removing co-purchaser');
        update new Case(Id = ticket.Id, Applicant_To_Remove__c = joint.Id);
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        close(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        List<Applicant__c> left = [
            SELECT Id, IsPrimary__c FROM Applicant__c WHERE Opportunity__c = :booking.Id
        ];
        Assert.areEqual(1, left.size(), 'The joint owner should be off the booking.');
        Assert.isTrue(left[0].IsPrimary__c, 'The primary owner stays.');
        Case saved = [SELECT Co_Purchaser_Account__c FROM Case WHERE Id = :ticket.Id];
        Assert.isNotNull(saved.Co_Purchaser_Account__c,
            'Who was removed must survive on the ticket - the applicant row itself is gone.');
    }

    @IsTest
    static void theBookingItselfIsLeftExactlyAsItWas() {
        giveTheOrgAChecklist('Unit customization');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Unit customization');
        update new Case(Id = ticket.Id, Amount_Before_Addendum__c = 100,
                        Amount_After_Addendum__c = 120,
                        Revised_Amount_Approved_By__c = UserInfo.getUserId(),
                        Revised_Amount_Approved_On__c = Date.today());
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        close(taskOn(ticket.Id, SIGNING));
        Test.stopTest();

        Opportunity after = [SELECT StageName, AccountId FROM Opportunity WHERE Id = :booking.Id];
        Assert.areEqual('Handover', after.StageName,
            'An addendum changes the agreement, not the sale record itself.');
        Assert.areEqual(booking.AccountId, after.AccountId, 'The booking still belongs to the customer.');
    }

    // =================================================================== the Next Action screen
    @IsTest
    static void theScreenShowsTheStepAndWhatThisSubTypeNeeds() {
        giveTheOrgAChecklist('Adding car park');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Adding car park');

        Test.startTest();
        AddendumChangeController.ChangeView view =
            AddendumChangeController.load(String.valueOf(ticket.Id));
        Test.stopTest();

        Assert.isTrue(view.isOtherAddendumLane, 'A car park addendum belongs to this lane.');
        Assert.areEqual(VERIFY, view.openStep, 'A fresh ticket waits on Customer Service.');
        Assert.isTrue(view.isAboutCarParks, 'The screen should ask for the car park count.');
        Assert.isTrue(view.changesThePrice, 'A car park changes the price.');
        Assert.isFalse(view.removesAParty, 'It removes nobody.');
    }

    @IsTest
    static void theScreenOffersOnlyJointOwnersForRemoval() {
        giveTheOrgAChecklist('Removing co-purchaser');
        Opportunity booking = giveTheOrgABooking();
        giveTheBookingAJointOwner(booking);
        Case ticket = raise(booking, 'Removing co-purchaser');

        Test.startTest();
        AddendumChangeController.ChangeView view =
            AddendumChangeController.load(String.valueOf(ticket.Id));
        Test.stopTest();

        Assert.areEqual(1, view.jointOwners.size(),
            'Only the non-primary party is offered - the primary owner must never be.');
        Assert.areEqual('Ruwan Perera', view.jointOwners[0].label, 'And it should be named.');
    }

    @IsTest
    static void theScreenSavesTheChangeAndFinishesTheStep() {
        giveTheOrgAChecklist('Unit customization');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Unit customization');
        fileEveryMandatoryDocument(ticket.Id);

        Test.startTest();
        AddendumChangeController.saveAndCloseVerifyTask(String.valueOf(ticket.Id),
            new Map<String, Object>{
                'changeSummary' => 'Kitchen worktop upgraded to granite.',
                'amountBefore' => '100', 'amountAfter' => '135'
            });
        Test.stopTest();

        Case saved = [SELECT Addendum_Change_Summary__c, Amount_After_Addendum__c
                      FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual('Kitchen worktop upgraded to granite.', saved.Addendum_Change_Summary__c,
            'The screen should save what was typed.');
        Assert.areEqual(135, saved.Amount_After_Addendum__c, 'Including the amounts.');
        Assert.isNull(taskOn(ticket.Id, VERIFY), 'And finish the step.');
        Assert.isNotNull(taskOn(ticket.Id, CONFIRM), 'Which moves it to Legal.');
    }

    @IsTest
    static void theScreenLetsLegalRecordTheApprovalAsTheyConfirm() {
        giveTheOrgAChecklist('Other Price change');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Other Price change');
        update new Case(Id = ticket.Id, Amount_Before_Addendum__c = 100, Amount_After_Addendum__c = 150);
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));
        fileIn(ticket.Id, 'Confirmed Addendum');

        Test.startTest();
        AddendumChangeController.confirmAddendum(String.valueOf(ticket.Id),
            new Map<String, Object>{
                'approvedBy' => String.valueOf(UserInfo.getUserId()),
                'approvedOn' => String.valueOf(Date.today())
            }, 'Terms checked.', null);
        Test.stopTest();

        Case saved = [SELECT Revised_Amount_Approved_By__c FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual(UserInfo.getUserId(), saved.Revised_Amount_Approved_By__c,
            'Legal records the approval where they are the ones held up by its absence.');
        Assert.isNotNull(taskOn(ticket.Id, SIGNING), 'And the flow moves on.');
    }

    @IsTest
    static void theScreenExplainsARefusedClosureInPlainWords() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');

        Test.startTest();
        String told = null;
        try {
            AddendumChangeController.saveAndCloseVerifyTask(String.valueOf(ticket.Id),
                new Map<String, Object>{ 'changeSummary' => 'Something' });
        } catch (Exception refused) {
            told = refused.getMessage();
        }
        Test.stopTest();

        Assert.isNotNull(told, 'Closing with nothing uploaded should be refused.');
        Assert.isFalse(told.contains('FIELD_CUSTOM_VALIDATION_EXCEPTION'),
            'What the person reads should be the sentence, not the machinery: ' + told);
    }

    @IsTest
    static void theSigningScreenRecordsTheDatesAndFinishes() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');
        walkToSigning(ticket);
        fileIn(ticket.Id, 'Signed Addendum');

        Test.startTest();
        AddendumChangeController.recordSigning(String.valueOf(ticket.Id),
            String.valueOf(Date.today().addDays(-1)), String.valueOf(Date.today()));
        Test.stopTest();

        Case saved = [SELECT Status, Signing_Date__c, Finance_Notified_On__c
                      FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual(Date.today().addDays(-1), saved.Signing_Date__c, 'The date is recorded.');
        Assert.areEqual('Closed', saved.Status, 'And the ticket closes.');
        Assert.isNotNull(saved.Finance_Notified_On__c, 'And Finance has been told.');
    }

    @IsTest
    static void theScreenCanBeOpenedFromTheTaskAndSaysWhenItHasNothingToDo() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');
        Task verify = taskOn(ticket.Id, VERIFY);
        Case otherLane = raise(booking, 'adding a co-purchaser');

        Test.startTest();
        AddendumChangeController.ChangeView fromTask =
            AddendumChangeController.load(String.valueOf(verify.Id));
        AddendumChangeController.ChangeView wrongLane =
            AddendumChangeController.load(String.valueOf(otherLane.Id));
        Test.stopTest();

        Assert.areEqual(ticket.Id, fromTask.caseId,
            'Opened from a task, the screen works on its ticket.');
        Assert.isFalse(wrongLane.isOtherAddendumLane,
            'A co-purchaser addendum is not this lane, and the screen should say so.');
        Assert.isNull(wrongLane.openStep, 'And offer no step.');
    }

    // =================================================================== the progress panel
    @IsTest
    static void theProgressPanelFollowsThisLaneToo() {
        giveTheOrgAChecklist('Rectification');
        Opportunity booking = giveTheOrgABooking();
        Case ticket = raise(booking, 'Rectification');
        fileEveryMandatoryDocument(ticket.Id);
        close(taskOn(ticket.Id, VERIFY));

        Test.startTest();
        CaseDoaGuideController.GuideView view = CaseDoaGuideController.load(ticket.Id);
        Test.stopTest();

        Assert.isTrue(view.applies, 'The panel should cover this lane.');
        Assert.isFalse(view.showApproval,
            'This lane has no approval, so the panel should not show one that never comes.');
        Assert.areEqual(3, view.steps.size(), 'The lane has three steps.');
    }
}