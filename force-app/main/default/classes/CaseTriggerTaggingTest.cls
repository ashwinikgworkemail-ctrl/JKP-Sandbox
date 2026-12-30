/**
 * The three tags a case is given before it is saved: the customer, the booking, and the owner.
 *
 * Cases arrive from several doors - the screen, the REST ticket endpoint, the mobile app, the
 * Customer Portal - and only the ones raised from an Opportunity carry one. The rest know the
 * unit and either the customer or the contact behind them, which is enough to find the booking
 * that ties the two together, and from the booking the Customer Service officer who owns the case.
 */
@IsTest
private class CaseTriggerTaggingTest {

    private static Account customer(String name) {
        Account buyer = new Account(Name = name);
        insert buyer;
        return buyer;
    }

    // Unit Id is an auto number, so a test unit is named by its code instead.
    private static Unit__c unit(String code) {
        Unit__c home = new Unit__c(Unit_Name_Code__c = code);
        insert home;
        return home;
    }

    private static Opportunity booking(Id accountId, Id unitId, String stage, Id csMember) {
        Opportunity sale = new Opportunity(
            Name = 'Booking ' + stage,
            AccountId = accountId,
            Unit__c = unitId,
            StageName = stage,
            CloseDate = Date.today().addMonths(3),
            CS_Member__c = csMember
        );
        insert sale;
        return sale;
    }

    private static Case raise(Id accountId, Id unitId) {
        return raise(accountId, unitId, null);
    }

    private static Case raise(Id accountId, Id unitId, Id opportunityId) {
        Case ticket = new Case(
            Subject = 'Raised from the unit',
            Status = 'New',
            AccountId = accountId,
            Unit__c = unitId,
            Opportunity__c = opportunityId
        );
        insert ticket;
        return reload(ticket.Id);
    }

    private static Case reload(Id caseId) {
        return [SELECT Id, AccountId, Unit__c, Opportunity__c, OwnerId FROM Case WHERE Id = :caseId];
    }

    /**
     * A user is a setup object, so inserting one beside accounts and bookings needs its own DML
     * context - hence the runAs around nothing in particular.
     */
    private static User aCustomerServiceOfficer(String tag) {
        Profile business = [SELECT Id FROM Profile WHERE Name LIKE 'JKP - %' LIMIT 1];
        User officer = new User(
            FirstName = 'CS', LastName = 'Officer ' + tag,
            Alias = 'cso' + tag.left(2),
            Email = 'cs.officer@example.com',
            Username = 'cs.officer.' + tag + '.' + System.now().getTime() + '@example.com.doatest',
            ProfileId = business.Id, TimeZoneSidKey = 'Asia/Colombo',
            LocaleSidKey = 'en_US', EmailEncodingKey = 'UTF-8', LanguageLocaleKey = 'en_US'
        );
        System.runAs(new User(Id = UserInfo.getUserId())) {
            insert officer;
        }
        return officer;
    }

    @IsTest
    static void theBookingIsFoundFromTheUnitAndTheCustomer() {
        Account buyer = customer('Perera Holdings');
        Unit__c home = unit('CL-1201');
        Opportunity sale = booking(buyer.Id, home.Id, 'SPA Signing', null);

        Test.startTest();
        Case ticket = raise(buyer.Id, home.Id);
        Test.stopTest();

        Assert.areEqual(sale.Id, ticket.Opportunity__c,
            'A unit and a customer together name one booking, and the case should carry it.');
    }

    @IsTest
    static void theCaseOwnerBecomesTheBookingsCsMember() {
        User officer = aCustomerServiceOfficer('one');
        Account buyer = customer('Fernando Trust');
        Unit__c home = unit('CL-1202');
        booking(buyer.Id, home.Id, 'SPA Signing', officer.Id);

        Test.startTest();
        Case ticket = raise(buyer.Id, home.Id);
        Test.stopTest();

        Assert.areEqual(officer.Id, ticket.OwnerId,
            'The booking names the Customer Service officer, so the case should be theirs.');
    }

    @IsTest
    static void anOpportunityAlreadyChosenIsLeftAlone() {
        Account buyer = customer('Silva Family');
        Unit__c home = unit('CL-1203');
        Opportunity derived = booking(buyer.Id, home.Id, 'SPA Signing', null);
        Opportunity chosen = booking(buyer.Id, unit('CL-1204').Id, 'Handover', null);

        Test.startTest();
        Case ticket = raise(buyer.Id, home.Id, chosen.Id);
        Test.stopTest();

        Assert.areEqual(chosen.Id, ticket.Opportunity__c,
            'An Opportunity someone picked must survive, even when the pair points elsewhere.');
        Assert.areNotEqual(derived.Id, ticket.Opportunity__c,
            'The pair must not overwrite a booking that was chosen deliberately.');
    }

    @IsTest
    static void aUnitOnItsOwnIsNotEnough() {
        Unit__c home = unit('CL-1205');
        booking(customer('Jayawardena Ltd').Id, home.Id, 'SPA Signing', null);

        Test.startTest();
        Case ticket = raise(null, home.Id);
        Test.stopTest();

        Assert.isNull(ticket.Opportunity__c,
            'A unit can carry bookings for several customers, so a unit alone proves nothing.');
    }

    @IsTest
    static void aCustomerOnItsOwnIsNotEnough() {
        Account buyer = customer('Gunasekara Holdings');
        booking(buyer.Id, unit('CL-1206').Id, 'SPA Signing', null);

        Test.startTest();
        Case ticket = raise(buyer.Id, null);
        Test.stopTest();

        Assert.isNull(ticket.Opportunity__c,
            'A customer can hold several units, so a customer alone proves nothing.');
    }

    @IsTest
    static void aPairWithNoBookingLeavesTheCaseBlank() {
        Account buyer = customer('Nobody Bought Anything');
        Unit__c home = unit('CL-1207');

        Test.startTest();
        Case ticket = raise(buyer.Id, home.Id);
        Test.stopTest();

        Assert.isNull(ticket.Opportunity__c,
            'With nothing tying the unit to the customer there is nothing to tag.');
    }

    @IsTest
    static void theLiveBookingWinsOverTheCancelledOne() {
        Account buyer = customer('Changed Their Mind');
        Unit__c home = unit('CL-1208');
        Opportunity live = booking(buyer.Id, home.Id, 'SPA Signing', null);
        Opportunity dead = booking(buyer.Id, home.Id, 'Cancelled', null);
        Test.setCreatedDate(live.Id, System.now().addDays(-30));
        Test.setCreatedDate(dead.Id, System.now().addDays(-1));

        Test.startTest();
        Case ticket = raise(buyer.Id, home.Id);
        Test.stopTest();

        Assert.areEqual(live.Id, ticket.Opportunity__c,
            'A cancelled booking is the wrong one to hang a case on, however recent it is.');
    }

    @IsTest
    static void theMostRecentBookingWinsBetweenTwoLiveOnes() {
        Account buyer = customer('Bought It Twice');
        Unit__c home = unit('CL-1209');
        Opportunity first = booking(buyer.Id, home.Id, 'Proposal/Quotation', null);
        Opportunity second = booking(buyer.Id, home.Id, 'Tranche Payment', null);
        Test.setCreatedDate(first.Id, System.now().addDays(-60));
        Test.setCreatedDate(second.Id, System.now().addDays(-2));

        Test.startTest();
        Case ticket = raise(buyer.Id, home.Id);
        Test.stopTest();

        Assert.areEqual(second.Id, ticket.Opportunity__c,
            'Where both bookings are live the current one is the most recent.');
    }

    @IsTest
    static void theBookingIsFoundWhenTheUnitIsFilledInLater() {
        Account buyer = customer('Unit Came Later');
        Unit__c home = unit('CL-1210');
        Opportunity sale = booking(buyer.Id, home.Id, 'SPA Signing', null);

        Case ticket = raise(buyer.Id, null);
        Assert.isNull(ticket.Opportunity__c, 'Nothing to find yet - the unit is still blank.');

        Test.startTest();
        update new Case(Id = ticket.Id, Unit__c = home.Id);
        Test.stopTest();

        Assert.areEqual(sale.Id, reload(ticket.Id).Opportunity__c,
            'Completing the pair after the event should find the booking just the same.');
    }

    /**
     * The mobile app and the Customer Portal send the contact who raised the case and leave the
     * account to Salesforce, which fills it in after the before triggers have run. The pair has to
     * be complete before the booking lookup, or a case that plainly shows a customer and a unit on
     * screen was never seen with both.
     */
    @IsTest
    static void theBookingIsFoundWhenOnlyTheContactIsNamed() {
        Account buyer = customer('Raised From The App');
        Contact caller = new Contact(FirstName = 'App', LastName = 'Caller', AccountId = buyer.Id);
        insert caller;
        Unit__c home = unit('CL-1212');
        Opportunity sale = booking(buyer.Id, home.Id, 'SPA Signing', null);

        Case ticket = new Case(
            Subject = 'Raised from the app',
            Status = 'New',
            ContactId = caller.Id,   // no AccountId, exactly as the app sends it
            Unit__c = home.Id
        );

        Test.startTest();
        insert ticket;
        Test.stopTest();

        Case saved = reload(ticket.Id);
        Assert.areEqual(buyer.Id, saved.AccountId,
            'The contact names the customer, so the case should carry the account.');
        Assert.areEqual(sale.Id, saved.Opportunity__c,
            'A case from the app shows a customer and a unit, so it should find its booking too.');
    }

    @IsTest
    static void anAccountOnTheCaseBeatsTheContactsAccount() {
        Account onTheCase = customer('Named On The Case');
        Account onTheContact = customer('Named On The Contact');
        Contact caller = new Contact(FirstName = 'Other', LastName = 'Account', AccountId = onTheContact.Id);
        insert caller;
        Unit__c home = unit('CL-1213');
        Opportunity sale = booking(onTheCase.Id, home.Id, 'SPA Signing', null);
        booking(onTheContact.Id, home.Id, 'Handover', null);

        Case ticket = new Case(
            Subject = 'Account set deliberately',
            Status = 'New',
            AccountId = onTheCase.Id,
            ContactId = caller.Id,
            Unit__c = home.Id
        );

        Test.startTest();
        insert ticket;
        Test.stopTest();

        Case saved = reload(ticket.Id);
        Assert.areEqual(onTheCase.Id, saved.AccountId,
            'An account named on the case must not be replaced by the contact\'s.');
        Assert.areEqual(sale.Id, saved.Opportunity__c,
            'The booking should follow the account on the case, not the one behind the contact.');
    }

    /**
     * Taking the Opportunity off a case by hand must survive the save that does it. It will come
     * back on the next save, because the booking lookup keeps trying until it finds one - that is
     * the price of catching app-raised cases, where the pair only comes whole after the insert.
     */
    @IsTest
    static void theSaveThatClearsTheOpportunityIsRespected() {
        Account buyer = customer('Cleared On Purpose');
        Unit__c home = unit('CL-1211');
        booking(buyer.Id, home.Id, 'SPA Signing', null);
        Case ticket = raise(buyer.Id, home.Id);
        Assert.isNotNull(ticket.Opportunity__c, 'The pair should have found the booking on insert.');

        Test.startTest();
        update new Case(Id = ticket.Id, Opportunity__c = null);
        Test.stopTest();

        Assert.isNull(reload(ticket.Id).Opportunity__c,
            'The save that clears the Opportunity must not put it straight back.');
    }

    /**
     * The mobile app shape. Its endpoint sends the unit and nothing else; Salesforce stamps the
     * customer on during the save, too late for the before-insert pass. So the booking has to be
     * looked for again on a later save - which is exactly what this proves.
     */
    @IsTest
    static void theBookingIsFoundOnALaterSaveWhenTheCustomerArrivesLate() {
        Account buyer = customer('Customer Arrived Late');
        Unit__c home = unit('CL-1218');
        User officer = aCustomerServiceOfficer('six');
        Opportunity sale = booking(buyer.Id, home.Id, 'SPA Signing', officer.Id);

        // The unit alone, as the endpoint sends it.
        Case ticket = raise(null, home.Id);
        Assert.isNull(ticket.Opportunity__c, 'A unit on its own cannot name a booking.');

        Test.startTest();
        update new Case(Id = ticket.Id, AccountId = buyer.Id);
        Test.stopTest();

        Case saved = reload(ticket.Id);
        Assert.areEqual(sale.Id, saved.Opportunity__c,
            'Once the customer lands the booking should be found on that save.');
        Assert.areEqual(officer.Id, saved.OwnerId,
            'And the owner should follow the booking it has just been given.');
    }

    /**
     * The same recovery, but driven by a save that has nothing to do with the pair - the SharePoint
     * folder job stamping Document_Id__c is what does it for a real app case.
     */
    @IsTest
    static void anUnrelatedSaveStillPicksUpABookingMadeLater() {
        Account buyer = customer('Booking Came Later');
        Unit__c home = unit('CL-1219');

        // Both halves of the pair from the start, but nothing to match yet.
        Case ticket = raise(buyer.Id, home.Id);
        Assert.isNull(ticket.Opportunity__c, 'There is no booking for this pair yet.');

        User officer = aCustomerServiceOfficer('seven');
        Opportunity sale = booking(buyer.Id, home.Id, 'Handover', officer.Id);

        Test.startTest();
        update new Case(Id = ticket.Id, Document_Id__c = 'sharepoint-folder-id');
        Test.stopTest();

        Case saved = reload(ticket.Id);
        Assert.areEqual(sale.Id, saved.Opportunity__c,
            'Any save is a fresh chance to find the booking while the Opportunity is blank.');
        Assert.areEqual(officer.Id, saved.OwnerId,
            'The owner follows the booking whenever the booking is new to the case.');
    }

    @IsTest
    static void aHundredCasesEachFindTheirOwnBooking() {
        List<Account> buyers = new List<Account>();
        List<Unit__c> homes = new List<Unit__c>();
        for (Integer i = 0; i < 100; i++) {
            buyers.add(new Account(Name = 'Bulk Buyer ' + i));
            homes.add(new Unit__c(Unit_Name_Code__c = 'BULK-' + i));
        }
        insert buyers;
        insert homes;

        List<Opportunity> sales = new List<Opportunity>();
        for (Integer i = 0; i < 100; i++) {
            sales.add(new Opportunity(
                Name = 'Bulk Booking ' + i, AccountId = buyers[i].Id, Unit__c = homes[i].Id,
                StageName = 'SPA Signing', CloseDate = Date.today().addMonths(3)
            ));
        }
        insert sales;

        List<Case> tickets = new List<Case>();
        for (Integer i = 0; i < 100; i++) {
            tickets.add(new Case(Subject = 'Bulk ' + i, Status = 'New',
                                 AccountId = buyers[i].Id, Unit__c = homes[i].Id));
        }

        Test.startTest();
        insert tickets;
        Test.stopTest();

        Map<Id, Id> bookingByUnit = new Map<Id, Id>();
        for (Integer i = 0; i < 100; i++) {
            bookingByUnit.put(homes[i].Id, sales[i].Id);
        }
        Integer tagged = 0;
        for (Case ticket : [SELECT Id, Unit__c, Opportunity__c FROM Case WHERE Id IN :tickets]) {
            Assert.areEqual(bookingByUnit.get(ticket.Unit__c), ticket.Opportunity__c,
                'Each case should find the booking for its own unit, not another case\'s.');
            if (ticket.Opportunity__c != null) tagged++;
        }
        Assert.areEqual(100, tagged, 'All hundred cases should have been tagged in one pass.');
    }

    // ---------------------------------------------------------------- the owner

    @IsTest
    static void theOwnerFollowsAnOpportunityChosenByHand() {
        User officer = aCustomerServiceOfficer('two');
        Account buyer = customer('Chose The Booking');
        Opportunity sale = booking(buyer.Id, unit('CL-1214').Id, 'SPA Signing', officer.Id);

        Test.startTest();
        // No unit on the case, so step 2 has nothing to find - the owner must still follow.
        Case ticket = raise(buyer.Id, null, sale.Id);
        Test.stopTest();

        Assert.areEqual(officer.Id, ticket.OwnerId,
            'A booking picked by hand names the officer just as one found from the pair does.');
    }

    @IsTest
    static void theOwnerMovesWhenTheBookingChanges() {
        User first = aCustomerServiceOfficer('three');
        User second = aCustomerServiceOfficer('four');
        Account buyer = customer('Moved To Another Booking');
        Opportunity was = booking(buyer.Id, unit('CL-1215').Id, 'SPA Signing', first.Id);
        Opportunity now = booking(buyer.Id, unit('CL-1216').Id, 'Handover', second.Id);

        Case ticket = raise(buyer.Id, null, was.Id);
        Assert.areEqual(first.Id, ticket.OwnerId, 'The first booking should have named the owner.');

        Test.startTest();
        update new Case(Id = ticket.Id, Opportunity__c = now.Id);
        Test.stopTest();

        Assert.areEqual(second.Id, reload(ticket.Id).OwnerId,
            'Moving the case to another booking should move it to that booking\'s officer.');
    }

    @IsTest
    static void theOwnerStaysPutWhenTheBookingDidNotChange() {
        User officer = aCustomerServiceOfficer('five');
        Account buyer = customer('Same Booking Throughout');
        Opportunity sale = booking(buyer.Id, unit('CL-1217').Id, 'SPA Signing', officer.Id);
        Case ticket = raise(buyer.Id, null, sale.Id);

        // Somebody takes the case over by hand.
        update new Case(Id = ticket.Id, OwnerId = UserInfo.getUserId());

        Test.startTest();
        update new Case(Id = ticket.Id, Subject = 'Edited for some other reason');
        Test.stopTest();

        Assert.areEqual(UserInfo.getUserId(), reload(ticket.Id).OwnerId,
            'An edit that leaves the booking alone must not snatch the case back.');
    }

}