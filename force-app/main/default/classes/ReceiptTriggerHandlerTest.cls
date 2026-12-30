/**
 * What each SAP receipt pays on the booking (ReceiptTriggerHandler), with the receipts saved directly, so it
 * runs in an org without the SAP interface classes. SAPReceiptsTest covers the same through the interface.
 */
@IsTest
private class ReceiptTriggerHandlerTest {

    @TestSetup
    static void setup() {
        Account buyer = new Account(Name = 'Receipt Buyer');
        insert buyer;
        Opportunity sale = new Opportunity(Name = 'Receipt Booking', AccountId = buyer.Id,
            StageName = 'Offer Letter and Deposit Collection', CloseDate = Date.today().addMonths(3));
        insert sale;
        insert new List<Payment_Schedule__c>{ tranche(sale.Id, 'First', 1, 1000), tranche(sale.Id, 'Second', 2, 1000) };
    }

    private static Payment_Schedule__c tranche(Id bookingId, String name, Integer sequence, Decimal amount) {
        return new Payment_Schedule__c(Name = name, Opportunity__c = bookingId, Installment_Sequence__c = sequence,
            Agreement_Value__c = amount, Tax_Amount__c = 0, Total_Received_Amount__c = 0);
    }

    private static Payment_Schedule__c customization() {
        Payment_Schedule__c kitchen = tranche(sale(), 'Kitchen', null, 500);
        kitchen.Schedule_Type__c = 'Customization';
        kitchen.Agreed_Date__c = Date.today();
        return kitchen;
    }

    private static Id sale() {
        return [SELECT Id FROM Opportunity WHERE Name = 'Receipt Booking'].Id;
    }

    private static SAP_Receipt__c receipt(String type, String documentType, Decimal amount) {
        return new SAP_Receipt__c(Name = type + ' ' + amount, Opportunity__c = sale(), Transaction_type__c = type,
            Document_Type__c = documentType, Amount__c = amount, Local_Amount__c = amount);
    }

    /** CUSTOMIZ or CUSTOMIZE, whichever this org's picklist has. */
    private static String customizationType() {
        for (Schema.PicklistEntry type : SAP_Receipt__c.Transaction_type__c.getDescribe().getPicklistValues()) {
            if (type.getValue().startsWith('CUSTOMIZ')) {
                return type.getValue();
            }
        }
        return null;
    }

    private static void assertReceived(Decimal first, Decimal second, Decimal kitchen) {
        Map<String, Decimal> received = new Map<String, Decimal>();
        for (Payment_Schedule__c row : [SELECT Name, Total_Received_Amount__c FROM Payment_Schedule__c]) {
            received.put(row.Name, row.Total_Received_Amount__c);
        }
        Assert.areEqual(first, received.get('First'));
        Assert.areEqual(second, received.get('Second'));
        Assert.areEqual(kitchen, received.get('Kitchen'));
    }

    @IsTest
    static void depositsPayInstallmentsAndRefundsAndReversalsGiveBack() {
        SAP_Receipt__c deposit = receipt('DEPOSIT', 'DZ', 1500);
        insert deposit;
        assertReceived(1000, 500, null);
        SAP_Receipt__c refund = receipt('REFUND', 'DZ', 700);
        insert refund;
        assertReceived(800, 0, null);
        update new SAP_Receipt__c(Id = refund.Id, Reversed__c = true);
        assertReceived(1000, 500, null);
        update new SAP_Receipt__c(Id = deposit.Id, Reversed__c = true);
        assertReceived(0, 0, null);
    }

    @IsTest
    static void aCustomizationReceiptWaitsForItsTrancheAndPaysOnlyThat() {
        insert receipt(customizationType(), 'DZ', 300);
        assertReceived(0, 0, null);
        insert customization();
        assertReceived(0, 0, 300);
        insert receipt('DEPOSIT', 'DA', 2400);
        assertReceived(1000, 1000, 300);
    }

    @IsTest
    static void interestReceiptsPayOnlyLateInterest() {
        Id first = [SELECT Id FROM Payment_Schedule__c WHERE Name = 'First'].Id;
        insert new Late_Interest__c(Opportunity__c = sale(), Payment_Schedule__c = first, Late_Interest_Amount__c = 100,
            Late_Interest_Date__c = Date.today());
        SAP_Receipt__c interest = receipt('INTEREST', 'DZ', 120);
        insert new List<SAP_Receipt__c>{ interest, receipt('INTEREST', 'SA', 50), receipt('UTILITY', 'DZ', 50) };
        Assert.areEqual(100, [SELECT Interest_Paid__c FROM Payment_Schedule__c WHERE Id = :first].Interest_Paid__c);
        assertReceived(0, 0, null);
        update new SAP_Receipt__c(Id = interest.Id, Reversed__c = true);
        Assert.areEqual(0, [SELECT Interest_Paid__c FROM Payment_Schedule__c WHERE Id = :first].Interest_Paid__c);
    }
}