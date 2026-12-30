/**
 * AccountStatementFigures must say what the Account Summary PDF says: both are worked out here from the same booking,
 * schedule and SAP lines, and every figure the portal shows is compared with the statement's own.
 */
@IsTest
private class AccountStatementFiguresTest {

    @TestSetup
    static void createABookingWithPayments() {
        Id customerType = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Customer').getRecordTypeId();
        Account buyer = new Account(Name = 'Statement Buyer', RecordTypeId = customerType);
        Account someoneElse = new Account(Name = 'Statement Other Buyer', RecordTypeId = customerType);
        insert new List<Account>{ buyer, someoneElse };

        Opportunity booking = new Opportunity(Name = 'Statement Booking', AccountId = buyer.Id,
            StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3),
            Total_Amount_Including_Tax__c = 1000000, Addition_Car_Park_Cost__c = 50000);
        Opportunity otherBooking = new Opportunity(Name = 'Statement Other Booking', AccountId = buyer.Id,
            StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3));
        insert new List<Opportunity>{ booking, otherBooking };

        // Billed: the two installments whose demand letter went out (220,000 + 100,000); the third is not billed yet
        Payment_Schedule__c first = installment(booking, 'Booking Amount', 1, 200000, 20000, true);
        insert new List<Payment_Schedule__c>{
            first,
            installment(booking, 'Second Installment', 2, 100000, 0, true),
            installment(booking, 'Upon Completion', 3, 680000, 0, false),
            customization(booking, 30000)
        };
        insert new Late_Interest__c(Payment_Schedule__c = first.Id, Opportunity__c = booking.Id,
            Late_Interest_Amount__c = 5000, Late_Interest_Date__c = Date.newInstance(2026, 8, 1));

        insert new List<SAP_Receipt__c>{
            // Paid: 90,000 + 500 USD at 300 + a local amount of 60,000 + 20,000 into escrow - a refund of 10,000
            line(booking, buyer, 'DZ', 'DEPOSIT', 90000, null, null, Date.newInstance(2026, 6, 1), false),
            line(booking, buyer, 'DZ', 'DEPOSIT', 500, 300, null, Date.newInstance(2026, 6, 2), false),
            line(booking, buyer, 'DZ', 'DEPOSIT', 200, 290, 60000, Date.newInstance(2026, 6, 3), false),
            line(booking, buyer, 'DA', 'DEPOSIT', 20000, null, null, Date.newInstance(2026, 6, 4), false),
            line(booking, buyer, 'DZ', 'Refund', 10000, null, null, Date.newInstance(2026, 6, 5), false),
            // SAP's bill of the deposits is not a payment
            line(booking, buyer, 'DR', 'DEPOSIT', 320000, null, null, Date.newInstance(2026, 5, 1), false),
            line(booking, buyer, 'DZ', 'INTEREST', 2000, null, null, Date.newInstance(2026, 8, 10), false),
            line(booking, buyer, 'DZ', 'CUSTOMIZ', 12000, null, null, Date.newInstance(2026, 7, 15), false),
            line(booking, buyer, 'DR', 'UTILITY', 8000, null, null, Date.newInstance(2026, 9, 1), false),
            line(booking, buyer, 'DZ', 'UTILITY', 5000, null, null, Date.newInstance(2026, 9, 9), false),
            // None of these count: reversed, another booking's, another customer's
            line(booking, buyer, 'DZ', 'DEPOSIT', 99999, null, null, Date.newInstance(2026, 6, 6), true),
            line(otherBooking, buyer, 'DZ', 'DEPOSIT', 44444, null, null, Date.newInstance(2026, 6, 7), false),
            line(booking, someoneElse, 'DZ', 'DEPOSIT', 33333, null, null, Date.newInstance(2026, 6, 8), false)
        };
    }

    private static Payment_Schedule__c installment(Opportunity booking, String name, Integer sequence,
            Decimal agreementValue, Decimal tax, Boolean demanded) {
        return new Payment_Schedule__c(Opportunity__c = booking.Id, Name = name, Installment_Sequence__c = sequence,
            Agreement_Value__c = agreementValue, Tax_Amount__c = tax, Other_Charges__c = 0, Other_Tax_Amount__c = 0,
            Demand_Letter_Sent__c = demanded);
    }

    // Its demand letter went out too, but it is billed as customization, not as an installment
    private static Payment_Schedule__c customization(Opportunity booking, Decimal cost) {
        Payment_Schedule__c tranche = installment(booking, 'Customization', 4, cost, 0, true);
        tranche.Schedule_Type__c = 'Customization';
        return tranche;
    }

    private static SAP_Receipt__c line(Opportunity booking, Account customer, String documentType, String transactionType,
            Decimal amount, Decimal exchangeRate, Decimal localAmount, Date onDate, Boolean reversed) {
        return new SAP_Receipt__c(Opportunity__c = booking.Id, Customer__c = customer.Id, Document_Type__c = documentType,
            Transaction_Type__c = transactionType, Amount__c = amount, Exchange_Rate__c = exchangeRate,
            Local_Amount__c = localAmount, Document_Date__c = onDate, Transaction_Date__c = onDate, Reversed__c = reversed);
    }

    private static Opportunity booking() {
        return [
            SELECT Id, AccountId, Total_Amount_Including_Tax__c, Addition_Car_Park_Cost__c, Total_Interest_Accumulated__c,
                   Total_Customization_Cost__c
            FROM Opportunity WHERE Name = 'Statement Booking'
        ];
    }

    @IsTest
    static void theFiguresCountOnlyThisBookingsOwnPaymentsAsTheStatementDoes() {
        Opportunity booking = booking();
        AccountStatementFigures figures = new AccountStatementFigures(booking, booking.AccountId);

        Assert.areEqual(1050000, figures.purchasePriceWithCarPark());
        Assert.areEqual(320000, figures.demanded, 'Only the installments whose demand letter went out are billed.');
        Assert.areEqual(310000, figures.paymentsReceived, 'Deposits at their LKR value, escrow in, the refund out.');
        Assert.areEqual(Date.newInstance(2026, 6, 5), figures.lastPaymentOn);
        Assert.areEqual(10000, figures.balanceDue());
        Assert.areEqual(31.00, figures.percentagePaid());
        Assert.areEqual(5000, figures.interestAccumulated);
        Assert.areEqual(2000, figures.interestPaid);
        Assert.areEqual(12000, figures.customizationPaid);
        Assert.areEqual(30000, figures.customizationCost, 'The customization tranche.');
        Assert.areEqual(10000 + 3000 + 18000, figures.totalPayable(), 'Balance, interest and customization still to pay.');
        Assert.areEqual('DEPOSIT', figures.depositLabel);

        Assert.areEqual(1, figures.otherCharges.size(), 'Utility is the only charge the statement does not show.');
        Assert.areEqual('UTILITY', figures.otherCharges[0].label);
        Assert.areEqual(8000, figures.otherCharges[0].invoiced);
        Assert.areEqual(5000, figures.otherCharges[0].paid);
    }

    @IsTest
    static void theFiguresAreTheStatementsOwn() {
        Opportunity booking = booking();
        PageReference page = Page.AccountSummaryPdf;
        page.getParameters().put('opportunityId', String.valueOf(booking.Id));
        Test.setCurrentPage(page);
        AccountSummaryPdfController statement = new AccountSummaryPdfController();
        AccountStatementFigures figures = new AccountStatementFigures(booking, booking.AccountId);

        Assert.isTrue(statement.hasData, 'The statement was made.');
        Assert.areEqual(amountOf(statement.totalPurchasePrice), figures.purchasePriceWithCarPark(), 'Purchase price');
        Assert.areEqual(amountOf(statement.demandedAmount), figures.demanded, 'Billed');
        Assert.areEqual(amountOf(statement.totalPayments), figures.paymentsReceived, 'Payments');
        Assert.areEqual(amountOf(statement.balanceDue), figures.balanceDue(), 'Balance due');
        Assert.areEqual(amountOf(statement.totalPaymentsPercent), figures.percentagePaid(), 'Percentage paid');
        Assert.areEqual(amountOf(statement.interestAccumulated), figures.interestAccumulated, 'Interest');
        Assert.areEqual(-amountOf(statement.interestPaidTotal), figures.interestPaid, 'Interest paid');
        Assert.areEqual(amountOf(statement.interestBalanceDue), figures.interestBalanceDue(), 'Interest due');
        Assert.areEqual(amountOf(statement.customizationCost), figures.customizationCost, 'Customization');
        Assert.areEqual(-amountOf(statement.customizationReceived), figures.customizationPaid, 'Customization paid');
        Assert.areEqual(amountOf(statement.customizationBalanceDue), figures.customizationBalanceDue(), 'Customization due');
    }

    @IsTest
    static void aPaymentAheadOfTheBillLowersNothingElse() {
        Opportunity booking = booking();
        Account buyer = new Account(Id = booking.AccountId);
        // 60,000 more than billed: the balance due goes below 0, the interest and customization are still owed
        insert line(booking, buyer, 'DZ', 'DEPOSIT', 70000, null, null, Date.newInstance(2026, 10, 1), false);

        AccountStatementFigures figures = new AccountStatementFigures(booking, booking.AccountId);

        Assert.areEqual(-60000, figures.balanceDue());
        Assert.areEqual(3000 + 18000, figures.totalPayable());
    }

    // "1,234.00", "(1,234.00)" and "31.00%" as numbers, brackets meaning below 0
    private static Decimal amountOf(String shown) {
        Boolean negative = shown.startsWith('(');
        Decimal value = Decimal.valueOf(shown.replaceAll('[(),%]', ''));
        return negative ? -value : value;
    }
}