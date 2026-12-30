/**
 * A milestone's completion date (filled by SAP or by hand) reaching the bookings' installments as their
 * milestone and demand dates, and the demand letter screen working from the demand date.
 */
@IsTest
private class PaymentScheduleMasterTriggerHandlerTest {

    private class Booking {
        Payment_Schedule_Master__c master;
        Payment_Schedule__c standard;
        Payment_Schedule__c special;
    }

    /** One milestone, used by a standard plan (no date of its own) and a special plan (its own date). */
    private static Booking booking(Date specialDate) {
        Booking result = new Booking();
        result.master = new Payment_Schedule_Master__c(Name = 'Structure Completion', Due_Date_Window_Period__c = 7);
        insert result.master;

        Payment_Scheme__c standardPlan = new Payment_Scheme__c(Name = 'Standard', IsStandard__c = true);
        Payment_Scheme__c specialPlan = new Payment_Scheme__c(Name = 'Special', IsStandard__c = false);
        insert new List<Payment_Scheme__c>{ standardPlan, specialPlan };
        Payment_Scheme_Installment__c standardStep = new Payment_Scheme_Installment__c(Payment_Scheme__c = standardPlan.Id,
            Payment_Schedule_Master__c = result.master.Id, Installment__c = 20);
        Payment_Scheme_Installment__c specialStep = new Payment_Scheme_Installment__c(Payment_Scheme__c = specialPlan.Id,
            Payment_Schedule_Master__c = result.master.Id, Installment__c = 20, Milestone_Completion_Date__c = specialDate);
        insert new List<Payment_Scheme_Installment__c>{ standardStep, specialStep };

        Account buyer = new Account(Name = 'Tranche Buyer');
        insert buyer;
        Opportunity sale = new Opportunity(Name = 'Tranche Booking', AccountId = buyer.Id,
            StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3));
        insert sale;

        result.standard = new Payment_Schedule__c(Name = 'Structure Completion', Opportunity__c = sale.Id,
            Payment_Scheme_Installment__c = standardStep.Id, Installment__c = 20, Agreement_Value__c = 1000,
            Tax_Amount__c = 0, Total_Received_Amount__c = 0);
        result.special = new Payment_Schedule__c(Name = 'Structure Completion', Opportunity__c = sale.Id,
            Payment_Scheme_Installment__c = specialStep.Id, Installment__c = 20, Agreement_Value__c = 1000,
            Tax_Amount__c = 0, Total_Received_Amount__c = 0);
        insert new List<Payment_Schedule__c>{ result.standard, result.special };
        return result;
    }

    private static Payment_Schedule__c reload(Payment_Schedule__c schedule) {
        return [SELECT Milestone_Completion_Date__c, Agreed_Date__c, Pay_Date__c, Due_Date__c FROM Payment_Schedule__c WHERE Id = :schedule.Id];
    }

    @IsTest
    static void aFilledCompletionDateReachesEveryInstallmentOfTheMilestone() {
        Date specialDate = Date.today().addDays(40);
        Booking sale = booking(specialDate);
        Date completed = Date.today().addDays(10);

        update new Payment_Schedule_Master__c(Id = sale.master.Id, Completion_Date__c = completed);

        Payment_Schedule__c standard = reload(sale.standard);
        Assert.areEqual(completed, standard.Milestone_Completion_Date__c);
        Assert.isNull(standard.Pay_Date__c, 'A standard plan is demanded when its calling letter is sent too.');
        Assert.isNull(standard.Agreed_Date__c);
        Assert.areEqual(completed.addDays(7), standard.Due_Date__c, 'Completion date plus the 7-day window.');

        Payment_Schedule__c special = reload(sale.special);
        Assert.areEqual(completed, special.Milestone_Completion_Date__c, 'The milestone date is always SAP\'s.');
        Assert.areEqual(specialDate, special.Agreed_Date__c, 'A special plan works from the date it gave.');
        Assert.isNull(special.Pay_Date__c, 'It is demanded when its calling letter is sent.');
        Assert.areEqual(specialDate.addDays(7), special.Due_Date__c, 'Its agreed date plus the window.');
    }

    @IsTest
    static void aNewWindowOrAClearedDateIsFollowedToo() {
        Booking sale = booking(null);
        Date completed = Date.today().addDays(10);
        update new Payment_Schedule_Master__c(Id = sale.master.Id, Completion_Date__c = completed);

        update new Payment_Schedule_Master__c(Id = sale.master.Id, Due_Date_Window_Period__c = 30);
        Assert.areEqual(completed.addDays(30), reload(sale.standard).Due_Date__c);

        update new Payment_Schedule_Master__c(Id = sale.master.Id, Completion_Date__c = null);
        Payment_Schedule__c cleared = reload(sale.standard);
        Assert.isNull(cleared.Milestone_Completion_Date__c);
        Assert.isNull(cleared.Pay_Date__c);
        Assert.isNull(cleared.Due_Date__c);
    }

    @IsTest
    static void aDateKnownWhenTheScheduleIsBuiltIsSetStraightAway() {
        Payment_Schedule_Master__c master = new Payment_Schedule_Master__c(Name = 'Handover',
            Completion_Date__c = Date.newInstance(2027, 3, 1), Due_Date_Window_Period__c = 14);
        Payment_Schedule__c fromMilestone = new Payment_Schedule__c();
        Payment_Schedule__c fromSpecialPlan = new Payment_Schedule__c();

        Assert.isTrue(PaymentScheduleMasterTriggerHandler.applyMilestoneDate(fromMilestone, null, master));
        Assert.areEqual(Date.newInstance(2027, 3, 15), fromMilestone.Due_Date__c);
        PaymentScheduleMasterTriggerHandler.applyMilestoneDate(fromSpecialPlan, Date.newInstance(2027, 1, 1), master);
        Assert.areEqual(Date.newInstance(2027, 3, 1), fromSpecialPlan.Milestone_Completion_Date__c);
        Assert.areEqual(Date.newInstance(2027, 1, 1), fromSpecialPlan.Agreed_Date__c, 'The date the plan gave.');
        Assert.areEqual(Date.newInstance(2027, 1, 15), fromSpecialPlan.Due_Date__c, 'Agreed date plus the 14-day window.');
        Assert.isFalse(PaymentScheduleMasterTriggerHandler.applyMilestoneDate(fromMilestone, null, master), 'Nothing changed.');
        PaymentScheduleMasterTriggerHandler.applyMilestoneDate(fromMilestone, null, null);
        Assert.isNull(fromMilestone.Due_Date__c);
    }
}