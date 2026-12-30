/**
 * A booking without an Email takes its customer's (OpportunityTriggerHandler.defaultEmailFromAccount),
 * so Generate Cost Sheet finds one without the Email being typed again.
 */
@IsTest
private class OpportunityEmailDefaultTest {

    private static Opportunity booking(Id accountId, String email) {
        return new Opportunity(Name = 'Email Booking', StageName = 'Proposal/Quotation', CloseDate = Date.today().addDays(30),
            AccountId = accountId, CurrencyIsoCode = 'LKR', Email__c = email);
    }

    @IsTest
    static void aBookingTakesItsCustomersEmail() {
        Account customer = new Account(Name = 'Email Customer', Email__c = 'customer@example.com');
        insert customer;
        Opportunity o = booking(customer.Id, null);
        insert o;
        Assert.areEqual('customer@example.com', [SELECT Email__c FROM Opportunity WHERE Id = :o.Id].Email__c);
    }

    @IsTest
    static void anEmailOnTheBookingIsKeptAndABlankOneIsFilledOnUpdate() {
        Account customer = new Account(Name = 'Email Customer', Email__c = 'customer@example.com');
        insert customer;
        Opportunity typed = booking(customer.Id, 'typed@example.com');
        Opportunity noAccount = booking(null, null);
        insert new List<Opportunity>{ typed, noAccount };
        Assert.areEqual('typed@example.com', [SELECT Email__c FROM Opportunity WHERE Id = :typed.Id].Email__c);
        Assert.isNull([SELECT Email__c FROM Opportunity WHERE Id = :noAccount.Id].Email__c);

        noAccount.AccountId = customer.Id;
        update noAccount;
        Assert.areEqual('customer@example.com', [SELECT Email__c FROM Opportunity WHERE Id = :noAccount.Id].Email__c);
    }
}