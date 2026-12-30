/**
 * A special plan's tranche works from the date agreed in the plan: it is listed for its calling letter
 * and its due date is counted from that date, with or without a milestone completion date.
 */
@IsTest
private class PaymentScheduleSpecialPlanTest {

    private static final Integer WINDOW = 14;
    private static final Integer ALLOWED_DAYS = 3;

    private class Booking {
        Id projectId;
        Id masterId;
        Id opportunityId;
        Id trancheId;
    }

    /** A booking with one tranche. agreedDate is the plan's own date (null for a standard plan). */
    private static Booking booking(Date agreedDate, Date completionDate, Decimal graceDays) {
        Booking result = new Booking();
        Project__c project = new Project__c(Name = 'Special Plan Project', Email__c = 'projects@example.com',
            Location__Latitude__s = 6.9, Location__Longitude__s = 79.8,
            Allowed_Days_To_Calculate_Late_Interest__c = ALLOWED_DAYS);
        insert project;
        result.projectId = project.Id;

        Payment_Schedule_Master__c master = new Payment_Schedule_Master__c(Name = 'Structure',
            Due_Date_Window_Period__c = WINDOW, Completion_Date__c = completionDate);
        insert master;
        result.masterId = master.Id;

        Payment_Scheme__c plan = new Payment_Scheme__c(Name = 'Plan', IsStandard__c = agreedDate == null);
        insert plan;
        Payment_Scheme_Installment__c step = new Payment_Scheme_Installment__c(Payment_Scheme__c = plan.Id,
            Payment_Schedule_Master__c = master.Id, Installment__c = 20, Milestone_Completion_Date__c = agreedDate);
        insert step;

        Account buyer = new Account(Name = 'Special Plan Buyer');
        insert buyer;
        Opportunity sale = new Opportunity(Name = 'Special Plan Booking', AccountId = buyer.Id, Project__c = project.Id,
            StageName = 'Tranche Payment', CloseDate = Date.today().addMonths(3));
        insert sale;
        result.opportunityId = sale.Id;

        Payment_Schedule__c tranche = new Payment_Schedule__c(Name = 'Structure', Opportunity__c = sale.Id,
            Payment_Scheme_Installment__c = step.Id, Installment__c = 20, Installment_Sequence__c = 1,
            Agreed_Date__c = agreedDate, // as finalising the cost sheet sets it
            Agreement_Value__c = 1000, Tax_Amount__c = 0, Total_Received_Amount__c = 0, Grace_Period__c = graceDays);
        insert tranche;
        result.trancheId = tranche.Id;
        return result;
    }

    private static List<OpportunityPaymentScheduleController.PaymentScheduleWrapper> listed(Booking sale) {
        return OpportunityPaymentScheduleController.getEligiblePaymentSchedules(sale.opportunityId, null, null);
    }

    private static Date dueDate(Booking sale) {
        return [SELECT Due_Date__c FROM Payment_Schedule__c WHERE Id = :sale.trancheId].Due_Date__c;
    }

    @IsTest
    static void aSpecialTrancheIsListedOnItsAgreedDateWithoutACompletionDate() {
        Date agreed = Date.today().addDays(-1);
        Booking sale = booking(agreed, null, null);

        List<OpportunityPaymentScheduleController.PaymentScheduleWrapper> rows = listed(sale);
        Assert.areEqual(1, rows.size(), 'The agreed date has passed, so its letter can be sent.');
        Assert.areEqual(agreed, rows[0].CompletionDate, 'The list shows the agreed date.');

        List<OpportunityPaymentScheduleController.ProjectOption> milestones =
            OpportunityPaymentScheduleController.getPaymentScheduleMasters(sale.projectId);
        Assert.areEqual(1, milestones.size(), 'Its milestone can be chosen in the filter.');
    }

    @IsTest
    static void aSpecialTrancheIsNotListedBeforeItsAgreedDate() {
        Booking sale = booking(Date.today().addDays(5), Date.today().addDays(-30), null);
        Assert.isTrue(listed(sale).isEmpty(), 'A completed milestone does not bring the agreed date forward.');
    }

    @IsTest
    static void aStandardTrancheStillFollowsItsMilestone() {
        Date completed = Date.today().addDays(-2);
        Booking sale = booking(null, null, null);
        Assert.isTrue(listed(sale).isEmpty(), 'The milestone is not complete.');
        Assert.isNull(dueDate(sale));

        update new Payment_Schedule_Master__c(Id = sale.masterId, Completion_Date__c = completed);

        Assert.areEqual(completed, listed(sale)[0].CompletionDate);
        Assert.areEqual(completed.addDays(WINDOW + ALLOWED_DAYS), dueDate(sale));
    }

    @IsTest
    static void aSpecialDueDateIsCountedFromTheAgreedDate() {
        Date agreed = Date.today().addDays(10);
        Booking sale = booking(agreed, null, 2);
        Assert.areEqual(agreed.addDays(WINDOW + ALLOWED_DAYS + 2), dueDate(sale), 'Set when the tranche is created.');

        update new Payment_Schedule_Master__c(Id = sale.masterId, Due_Date_Window_Period__c = 20);
        Assert.areEqual(agreed.addDays(20 + ALLOWED_DAYS + 2), dueDate(sale), 'A new window counts without a completion date.');

        update new Payment_Schedule_Master__c(Id = sale.masterId, Completion_Date__c = Date.today().addDays(-60));
        Assert.areEqual(agreed.addDays(20 + ALLOWED_DAYS + 2), dueDate(sale), 'The milestone completing does not move it.');

        update new Payment_Schedule__c(Id = sale.trancheId, Grace_Period__c = 5);
        Assert.areEqual(agreed.addDays(20 + ALLOWED_DAYS + 5), dueDate(sale), 'A longer grace period moves it.');
    }

    @IsTest
    static void newProjectDaysReachASpecialTranche() {
        Date agreed = Date.today().addDays(10);
        Booking sale = booking(agreed, null, null);

        Test.startTest();
        update new Project__c(Id = sale.projectId, Allowed_Days_To_Calculate_Late_Interest__c = 8);
        Test.stopTest();

        Assert.areEqual(agreed.addDays(WINDOW + 8), dueDate(sale));
    }

    @IsTest
    static void aDemandedTrancheMovesToTheReminderList() {
        Booking sale = booking(Date.today().addDays(-1), null, null);
        Assert.areEqual(1, OpportunityPaymentScheduleController.getProjects().size());
        OpportunityPaymentScheduleController.updateSendInterest(new Map<String, Boolean>{ sale.trancheId => true });
        Assert.isTrue(listed(sale)[0].sendInterest);

        update new Payment_Schedule__c(Id = sale.trancheId, Demand_Letter_Sent__c = true, Demand_Letter_Sent_Date__c = Date.today());
        OpportunityPaymentScheduleController.updateSendInterestForFirstReminder(new Map<String, Boolean>{ sale.trancheId => true });

        Assert.isTrue(listed(sale).isEmpty(), 'Its calling letter has gone.');
        List<OpportunityPaymentScheduleController.PaymentScheduleWrapper> reminders =
            OpportunityPaymentScheduleController.getEligiblePaymentSchedulesForReminder(sale.opportunityId, sale.projectId, sale.masterId);
        Assert.areEqual(1, reminders.size());
        Assert.isTrue(reminders[0].sendInterestForFirstReminder);
        Assert.areEqual(1, OpportunityPaymentScheduleController.getProjectsForReminder().size());
        Assert.areEqual(1, OpportunityPaymentScheduleController.getPaymentScheduleMastersForReminder(sale.projectId).size());
    }

    /** A tranche with no milestone: a customization, or an installment named on a special plan. */
    private static Payment_Schedule__c ownTranche(Booking sale, Boolean customization, Date agreedDate) {
        Payment_Schedule__c tranche = new Payment_Schedule__c(Name = 'Own Tranche', Opportunity__c = sale.opportunityId,
            Schedule_Type__c = customization ? 'Customization' : 'Installment', Agreement_Value__c = 36500, Tax_Amount__c = 0, Total_Received_Amount__c = 0,
            Agreed_Date__c = agreedDate, Apply_Late_Interest__c = true);
        if (!customization) {
            Payment_Scheme_Installment__c step = new Payment_Scheme_Installment__c(Installment__c = 80, Installment_Name__c = 'Own Tranche',
                Payment_Scheme__c = [SELECT Id FROM Payment_Scheme__c LIMIT 1].Id, Milestone_Completion_Date__c = agreedDate);
            insert step;
            tranche.Payment_Scheme_Installment__c = step.Id;
            tranche.Installment_Sequence__c = 2;
        }
        insert tranche;
        return tranche;
    }

    private static Date dueDate(Id trancheId) {
        return [SELECT Due_Date__c FROM Payment_Schedule__c WHERE Id = :trancheId].Due_Date__c;
    }

    @IsTest
    static void tranchesWithoutAMilestoneAreListedForTheirLetters() {
        Booking sale = booking(null, null, null);
        Date yesterday = Date.today().addDays(-1);
        Id named = ownTranche(sale, false, yesterday).Id;
        Id customization = ownTranche(sale, true, yesterday).Id;

        Map<Id, OpportunityPaymentScheduleController.PaymentScheduleWrapper> rows = new Map<Id, OpportunityPaymentScheduleController.PaymentScheduleWrapper>();
        for (OpportunityPaymentScheduleController.PaymentScheduleWrapper row : listed(sale)) {
            rows.put(row.Id, row);
        }
        Assert.areEqual(new Set<Id>{ named, customization }, rows.keySet());
        Assert.areEqual('Own Tranche', rows.get(named).PaymentScheduleMasterName);
        Assert.areEqual('Customization', rows.get(customization).PaymentScheduleMasterName);
        Assert.areEqual(yesterday, rows.get(customization).CompletionDate);

        update new List<Payment_Schedule__c>{
            new Payment_Schedule__c(Id = named, Demand_Letter_Sent__c = true),
            new Payment_Schedule__c(Id = customization, Demand_Letter_Sent__c = true)
        };
        Assert.areEqual(2, OpportunityPaymentScheduleController.getEligiblePaymentSchedulesForReminder(sale.opportunityId, null, null).size());
        Assert.areEqual(1, OpportunityPaymentScheduleController.getProjectsForReminder().size());
    }

    @IsTest
    static void aCustomizationIsDueFromItsAgreedDate() {
        Booking sale = booking(null, null, null);
        Date demanded = Date.today().addDays(10);
        Id trancheId = ownTranche(sale, true, demanded).Id;
        Assert.areEqual(demanded.addDays(ALLOWED_DAYS), dueDate(trancheId));

        update new Payment_Schedule__c(Id = trancheId, Agreed_Date__c = demanded.addDays(7));
        Assert.areEqual(demanded.addDays(7 + ALLOWED_DAYS), dueDate(trancheId), 'A new agreed date moves it.');

        Test.startTest();
        update new Project__c(Id = sale.projectId, Allowed_Days_To_Calculate_Late_Interest__c = 8);
        Test.stopTest();
        Assert.areEqual(demanded.addDays(7 + 8), dueDate(trancheId), 'So do the project\'s allowed days.');
        update new Payment_Schedule__c(Id = trancheId, Grace_Period__c = 4);
        Assert.areEqual(demanded.addDays(7 + 8 + 4), dueDate(trancheId), 'And its grace period.');
    }

    @IsTest
    static void aNamedInstallmentIsDueAfterTheAllowedDaysAndItsGracePeriod() {
        Booking sale = booking(null, null, null);
        Date agreed = Date.today().addDays(10);
        Id trancheId = ownTranche(sale, false, agreed).Id;
        Assert.areEqual(agreed.addDays(ALLOWED_DAYS), dueDate(trancheId), 'No milestone, so no window.');
        update new Payment_Schedule__c(Id = trancheId, Grace_Period__c = 4);
        Assert.areEqual(agreed.addDays(ALLOWED_DAYS + 4), dueDate(trancheId));

        Test.startTest();
        update new Project__c(Id = sale.projectId, Allowed_Days_To_Calculate_Late_Interest__c = 8);
        Test.stopTest();
        Assert.areEqual(agreed.addDays(8 + 4), dueDate(trancheId));
    }

    @IsTest
    static void theDemandDateIsFilledWhenTheCallingLetterIsSent() {
        Date agreed = Date.today().addDays(-20);
        Booking sale = booking(agreed, null, null);
        Id customization = ownTranche(sale, true, agreed).Id;
        Date dueBefore = dueDate(customization);
        Date planDueBefore = dueDate(sale);
        update new Payment_Schedule_Master__c(Id = sale.masterId, Completion_Date__c = Date.today().addDays(-40));
        for (Payment_Schedule__c row : [SELECT Pay_Date__c, Agreed_Date__c FROM Payment_Schedule__c]) {
            Assert.isNull(row.Pay_Date__c, 'No letter yet, so no demand date.');
            Assert.areEqual(agreed, row.Agreed_Date__c);
        }

        update new List<Payment_Schedule__c>{
            new Payment_Schedule__c(Id = sale.trancheId, Demand_Letter_Sent__c = true, Demand_Letter_Sent_Date__c = Date.today()),
            new Payment_Schedule__c(Id = customization, Demand_Letter_Sent__c = true, Demand_Letter_Sent_Date__c = Date.today())
        };
        for (Payment_Schedule__c row : [SELECT Pay_Date__c FROM Payment_Schedule__c]) {
            Assert.areEqual(Date.today(), row.Pay_Date__c, 'Demanded on the day the letter went.');
        }
        Assert.areEqual(dueBefore, dueDate(customization), 'The due date still counts from the agreed date.');
        Assert.areEqual(planDueBefore, dueDate(sale));
    }

    @IsTest
    static void aStandardTrancheIsDemandedOnlyByItsLetterToo() {
        Booking sale = booking(null, null, null);
        update new Payment_Schedule_Master__c(Id = sale.masterId, Completion_Date__c = Date.today().addDays(-10));
        Date due = dueDate(sale);
        Assert.isNotNull(due, 'Due from the completion date.');
        Assert.isNull([SELECT Pay_Date__c FROM Payment_Schedule__c WHERE Id = :sale.trancheId].Pay_Date__c);

        update new Payment_Schedule__c(Id = sale.trancheId, Demand_Letter_Sent__c = true, Demand_Letter_Sent_Date__c = Date.today());
        Assert.areEqual(Date.today(), [SELECT Pay_Date__c FROM Payment_Schedule__c WHERE Id = :sale.trancheId].Pay_Date__c);
        update new Payment_Schedule_Master__c(Id = sale.masterId, Completion_Date__c = Date.today().addDays(-5));
        Assert.areEqual(Date.today(), [SELECT Pay_Date__c FROM Payment_Schedule__c WHERE Id = :sale.trancheId].Pay_Date__c, 'A moved completion date leaves it.');
        Assert.areEqual(due.addDays(5), dueDate(sale), 'It moves the due date.');
    }

    @IsTest
    static void thePreIntimationGoesOutFromTheAgreedOrCompletionDate() {
        Booking special = booking(Date.today().addDays(30), null, null);
        Booking standard = booking(null, null, null);
        update new Payment_Schedule_Master__c(Id = standard.masterId, Completion_Date__c = Date.today().addDays(40));
        Booking tooSoon = booking(Date.today().addDays(5), null, null);
        List<Account> buyers = [SELECT Id FROM Account WHERE Name = 'Special Plan Buyer'];
        for (Account buyer : buyers) {
            buyer.Email__c = 'buyer@example.com';
        }
        update buyers;

        Test.startTest();
        System.enqueueJob(new PaymentMilestonePreIntimationQueueable());
        Test.stopTest();

        Map<Id, Payment_Schedule__c> tranches = new Map<Id, Payment_Schedule__c>([SELECT Intimation_Sent__c, Pay_Date__c FROM Payment_Schedule__c]);
        Assert.isTrue(tranches.get(special.trancheId).Intimation_Sent__c, 'From its agreed date.');
        Assert.isTrue(tranches.get(standard.trancheId).Intimation_Sent__c, 'From its completion date.');
        Assert.isFalse(tranches.get(tooSoon.trancheId).Intimation_Sent__c, 'Within 15 days: no pre-intimation.');
        Assert.isNull(tranches.get(special.trancheId).Pay_Date__c, 'It is not the calling letter.');
    }

    @IsTest
    static void anOverdueTrancheWithoutAMilestoneIsChargedInterest() {
        Booking sale = booking(null, null, null);
        Id customization = ownTranche(sale, true, Date.today().addDays(-30)).Id;
        Id named = ownTranche(sale, false, Date.today().addDays(-30)).Id;
        insert new Late_Interest_Rate__c(Interest_Rate__c = 10, Premium__c = 5, Start_Date__c = Date.today().addDays(-60), End_Date__c = Date.today().addDays(60));

        Test.startTest();
        Database.executeBatch(new CalculateDailyLateInterestBatch());
        Test.stopTest();

        Set<Id> charged = new Set<Id>();
        for (Late_Interest__c row : [SELECT Payment_Schedule__c FROM Late_Interest__c]) {
            charged.add(row.Payment_Schedule__c);
        }
        Assert.areEqual(new Set<Id>{ customization, named }, charged);
    }
}