/**
 * BRD DOC 09.6: a Deed of Cancellation ticket belongs to the tranche that raised it. One booking with two late
 * tranches gets one ticket; paying the OTHER tranche leaves it open; paying its own tranche closes it, and the
 * other tranche then raises its own ticket on the next run.
 */
@IsTest
private class DeedOfCancellationTrancheTest {

    @TestSetup
    static void createABookingWithTwoLateTranches() {
        Id customerType = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Customer').getRecordTypeId();
        Account buyer = new Account(Name = 'DoC Tranche Buyer', RecordTypeId = customerType);
        insert buyer;
        Opportunity booking = new Opportunity(Name = 'DoC Tranche Booking', AccountId = buyer.Id,
            StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3));
        insert booking;
        insert new List<Payment_Schedule__c>{ lateTranche(booking, 'First Tranche', 1), lateTranche(booking, 'Second Tranche', 2) };
    }

    private static Payment_Schedule__c lateTranche(Opportunity booking, String name, Integer sequence) {
        return new Payment_Schedule__c(Opportunity__c = booking.Id, Name = name, Installment_Sequence__c = sequence,
            Agreement_Value__c = 100000, Tax_Amount__c = 0, Other_Charges__c = 0, Other_Tax_Amount__c = 0,
            Demand_Letter_Sent__c = true, Demand_Letter_Sent_Date__c = Date.today().addDays(-20),
            Total_Received_Amount__c = 0);
    }

    private static List<Payment_Schedule__c> tranches() {
        return [SELECT Id, Name, Opportunity__c FROM Payment_Schedule__c ORDER BY Installment_Sequence__c];
    }

    private static List<Case> tickets() {
        return [SELECT Id, Status, Payment_Schedule__c, Closed_Because__c FROM Case
                WHERE Type = :Case_DeedOfCancellation.CASE_TYPE ORDER BY CreatedDate, Id];
    }

    private static void markPaid(Id trancheId) {
        update new Payment_Schedule__c(Id = trancheId, Total_Received_Amount__c = 100000);
    }

    @IsTest
    static void twoLateTranchesOnOneBookingOpenOneTicket() {
        Test.startTest();
        Case_DeedOfCancellation.processOverdueSchedules(tranches());
        Test.stopTest();

        List<Case> raised = tickets();
        Assert.areEqual(1, raised.size(), 'One booking gets one ticket, not one per late tranche');
        Assert.isNotNull(raised[0].Payment_Schedule__c, 'The ticket names the tranche that raised it');
    }

    @IsTest
    static void payingAnotherTrancheLeavesTheTicketOpen() {
        List<Payment_Schedule__c> both = tranches();
        Case_DeedOfCancellation.processOverdueSchedules(both);
        Case ticket = tickets()[0];
        markPaid(ticket.Payment_Schedule__c == both[0].Id ? both[1].Id : both[0].Id);

        Test.startTest();
        Case_DeedOfCancellation.processOverdueSchedules(tranches());
        Test.stopTest();

        List<Case> after = tickets();
        Assert.areEqual(1, after.size(), 'No new ticket while the booking has one open');
        Assert.areNotEqual(Case_DeedOfCancellation.ST_CLOSED, after[0].Status,
            'Paying a different tranche must not close this ticket');
    }

    @IsTest
    static void payingItsOwnTrancheClosesItAndTheOtherTrancheRaisesItsOwn() {
        List<Payment_Schedule__c> both = tranches();
        Case_DeedOfCancellation.processOverdueSchedules(both);
        Case ticket = tickets()[0];
        Id otherTranche = ticket.Payment_Schedule__c == both[0].Id ? both[1].Id : both[0].Id;
        markPaid(ticket.Payment_Schedule__c);

        Test.startTest();
        // Both tranches of the booking are in the run: before the fix this failed with "Duplicate id in list".
        Case_DeedOfCancellation.processOverdueSchedules(tranches());
        Case closed = [SELECT Status, Closed_Because__c FROM Case WHERE Id = :ticket.Id];
        Assert.areEqual(Case_DeedOfCancellation.ST_CLOSED, closed.Status, 'Paying its own tranche closes the ticket');
        Assert.areEqual(Case_DeedOfCancellation.CLOSED_PAID, closed.Closed_Because__c, 'Closed as paid');

        // The next run: the still-unpaid tranche now raises its own ticket.
        Case_DeedOfCancellation.processOverdueSchedules(tranches());
        Test.stopTest();

        List<Case> all = tickets();
        Assert.areEqual(2, all.size(), 'The unpaid tranche gets its own ticket once the first one is closed');
        Assert.areEqual(otherTranche, all[1].Payment_Schedule__c, 'The new ticket is for the unpaid tranche');
        Assert.areNotEqual(Case_DeedOfCancellation.ST_CLOSED, all[1].Status, 'The new ticket is open');
    }
}