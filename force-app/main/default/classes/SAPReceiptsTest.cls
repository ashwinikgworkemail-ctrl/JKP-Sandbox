/**
 * SAP payment lines saved as SAP_Receipt__c (SAP_Receipts) and applied to the booking's payment
 * schedule (ReceiptTriggerHandler): deposits pay installments down, refunds take money back,
 * reversals give back what was paid, and nothing is applied twice.
 */
@IsTest
private class SAPReceiptsTest {

    private static final String CUSTOMER = '3001252';
    private static final String SALES_ORDER = 'SO-1001';
    private static final String MATERIAL = 'B212TZ1';

    /** Answers any callout the org's own automation makes while test data is inserted. */
    private class AnyCallout implements HttpCalloutMock {
        public HttpResponse respond(HttpRequest request) {
            HttpResponse response = new HttpResponse();
            response.setStatusCode(200);
            response.setBody('{}');
            return response;
        }
    }

    @TestSetup
    static void setup() {
        Account buyer = new Account(Name = 'SOA Buyer', SAP_Customer_Code__c = CUSTOMER);
        insert buyer;
        Unit__c flat = new Unit__c(Material_Code__c = MATERIAL);
        insert flat;
        Opportunity sale = new Opportunity(Name = 'SOA Booking', AccountId = buyer.Id, Unit__c = flat.Id,
            SAP_Sales_Order_No__c = SALES_ORDER, StageName = 'Offer Letter and Deposit Collection',
            CloseDate = Date.today().addMonths(3));
        insert sale;
        insert new List<Payment_Schedule__c>{ installment(sale.Id, 1, 1000), installment(sale.Id, 2, 1000) };
    }

    private static Payment_Schedule__c installment(Id bookingId, Integer sequence, Decimal amount) {
        return new Payment_Schedule__c(Name = 'Installment ' + sequence, Opportunity__c = bookingId,
            Installment_Sequence__c = sequence, Agreement_Value__c = amount, Tax_Amount__c = 0, Total_Received_Amount__c = 0);
    }

    /** A DZ deposit line as SAP sends it; change what a test needs. */
    private static Map<String, Object> line(String documentNo, Object amount) {
        return new Map<String, Object>{
            'customerCode' => CUSTOMER, 'assignment' => SALES_ORDER, 'documentNo' => documentNo,
            'documentType' => 'DZ', 'documentDate' => '01.12.2026', 'text' => 'Deposit',
            'amountInDocumentCurrency' => amount, 'documentCurrency' => 'LKR',
            'localCurrencyAmount' => amount, 'localCurrency' => 'LKR',
            'reference' => MATERIAL, 'ref1' => 'DEPOSIT'
        };
    }

    private static Map<String, Object> with(Map<String, Object> line, String key, Object value) {
        line.put(key, value);
        return line;
    }

    private static List<SAP_Receipts.ResultItem> save(List<Map<String, Object>> items) {
        List<SAP_Receipts.Line> lines = new List<SAP_Receipts.Line>();
        for (Map<String, Object> item : items) {
            lines.add(SAP_Receipts.read(item, '5055'));
        }
        return SAP_Receipts.saveLines(lines);
    }

    private static Opportunity sale() {
        return [SELECT Id, AccountId, Unit__c FROM Opportunity WHERE SAP_Sales_Order_No__c = :SALES_ORDER];
    }

    private static List<Integer> received() {
        List<Integer> amounts = new List<Integer>();
        for (Payment_Schedule__c schedule : [SELECT Total_Received_Amount__c FROM Payment_Schedule__c ORDER BY Installment_Sequence__c NULLS LAST]) {
            amounts.add(schedule.Total_Received_Amount__c.intValue());
        }
        return amounts;
    }

    private static SAP_Receipt__c receipt(String documentNo) {
        return [SELECT Id, Name, SAP_Document_No__c, Company_Code__c, Customer__c, Unit__c, Parking__c, Opportunity__c,
                    Amount__c, Local_Amount__c, Exchange_Rate__c, Document_Date__c, Transaction_Date__c, Document_Type__c,
                    Transaction_type__c, Reference__c, Assignment__c, Reversed__c, Reversal_Document__c, Item_Text__c
                FROM SAP_Receipt__c WHERE SAP_Document_No__c = :documentNo];
    }

    // ---------------------------------------------------------------------------------------------
    // Saving
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void aDepositIsSavedWithEverySapFieldAndPaysTheInstallmentsInOrder() {
        List<SAP_Receipts.ResultItem> results = save(new List<Map<String, Object>>{ line('1400000001', '1,500.00') });

        Assert.isTrue(results[0].success, results[0].message);
        Opportunity sale = sale();
        SAP_Receipt__c saved = receipt('1400000001');
        Assert.areEqual('1400000001', saved.Name);
        Assert.areEqual('5055', saved.Company_Code__c);
        Assert.areEqual(sale.AccountId, saved.Customer__c);
        Assert.areEqual(sale.Unit__c, saved.Unit__c);
        Assert.areEqual(sale.Id, saved.Opportunity__c);
        Assert.areEqual(1500, saved.Amount__c);
        Assert.areEqual(1500, saved.Local_Amount__c);
        Assert.areEqual(Date.newInstance(2026, 12, 1), saved.Document_Date__c);
        Assert.areEqual(saved.Document_Date__c, saved.Transaction_Date__c);
        Assert.areEqual('DEPOSIT', saved.Transaction_type__c);
        Assert.areEqual(MATERIAL, saved.Reference__c);
        Assert.areEqual(SALES_ORDER, saved.Assignment__c);
        Assert.areEqual(new List<Integer>{ 1000, 500 }, received());
    }

    @IsTest
    static void theSameDocumentAgainIsUpdatedAndPaysNothingTwice() {
        save(new List<Map<String, Object>>{ line('1400000002', 1500) });
        List<SAP_Receipts.ResultItem> again = save(new List<Map<String, Object>>{
            with(line('1400000002', 1500), 'text', 'Deposit (corrected)')
        });

        Assert.areEqual('Receipt updated.', again[0].message);
        Assert.areEqual(1, [SELECT COUNT() FROM SAP_Receipt__c WHERE SAP_Document_No__c = '1400000002']);
        Assert.areEqual('Deposit (corrected)', receipt('1400000002').Item_Text__c);
        Assert.areEqual(new List<Integer>{ 1000, 500 }, received());
        Assert.areEqual(1500, (Decimal) [SELECT SUM(Amount_Contributed__c) total FROM Receipt_Payment_Schedule_Link__c][0].get('total'));
    }

    @IsTest
    static void anEscrowDepositInDollarsPaysItsLocalAmount() {
        Map<String, Object> escrow = line('1400000003', '10.00');
        escrow.putAll(new Map<String, Object>{ 'documentType' => 'DA', 'specialGlIndicator' => 'V',
            'documentCurrency' => 'USD', 'localCurrencyAmount' => '3,000.00', 'exchangeRate' => '300.00000' });

        save(new List<Map<String, Object>>{ escrow });

        SAP_Receipt__c saved = receipt('1400000003');
        Assert.areEqual(10, saved.Amount__c);
        Assert.areEqual(3000, saved.Local_Amount__c);
        Assert.areEqual(300, saved.Exchange_Rate__c);
        Assert.areEqual('USD', (String) [SELECT CurrencyIsoCode FROM SAP_Receipt__c WHERE Id = :saved.Id][0].get('CurrencyIsoCode'));
        Assert.areEqual(new List<Integer>{ 1000, 1000 }, received(), 'The LKR amount pays the schedule, not the 10 USD.');
    }

    @IsTest
    static void everyLineIsStoredButOnlyDepositsPay() {
        List<SAP_Receipts.ResultItem> results = save(new List<Map<String, Object>>{
            with(line('1400000004', 200), 'ref1', 'INTEREST'),
            with(line('1400000005', 300), 'ref1', 'CUSTOMIZ'),
            with(line('1800000001', 900), 'documentType', 'DR')
        });

        Assert.areEqual('INTEREST', receipt('1400000004').Transaction_type__c);
        Assert.areEqual('CUSTOMIZ', receipt('1400000005').Transaction_type__c);
        Assert.isTrue(results[2].success, results[2].message);
        Assert.areEqual('DR', receipt('1800000001').Document_Type__c, 'Invoices are kept too.');
        Assert.areEqual(new List<Integer>{ 0, 0 }, received(), 'Only DZ or DA with DEPOSIT pays the installments.');
    }

    @IsTest
    static void aLineWithAnInvoiceNumberGoesToTheCustomersBookingOfTheUnit() {
        Map<String, Object> utility = line('1400000006', 120);
        utility.putAll(new Map<String, Object>{ 'assignment' => 'BM-INV-77', 'ref1' => 'UTILITY' });

        List<SAP_Receipts.ResultItem> results = save(new List<Map<String, Object>>{ utility });

        Assert.isTrue(results[0].success, results[0].message);
        SAP_Receipt__c saved = receipt('1400000006');
        Assert.areEqual(sale().Id, saved.Opportunity__c);
        Assert.areEqual('BM-INV-77', saved.Assignment__c);
        Assert.areEqual(new List<Integer>{ 0, 0 }, received());
    }

    /** SAP's sheet: these lines carry the material code in Assignment, and an invoice number or nothing in Reference. */
    @IsTest
    static void otherChargesWithTheMaterialInAssignmentAreSavedAndPayNoInstallment() {
        List<Map<String, Object>> items = new List<Map<String, Object>>();
        Integer documentNo = 1500000000;
        for (String charge : new List<String>{ 'UTILITY', 'ACT', 'INSURANCE', 'FB' }) {
            for (String documentType : new List<String>{ 'DR', 'XR', 'DZ', 'DA' }) {
                Map<String, Object> item = line(String.valueOf(documentNo++), 100);
                item.putAll(new Map<String, Object>{ 'assignment' => MATERIAL, 'documentType' => documentType, 'ref1' => charge,
                    'reference' => documentType == 'DR' || documentType == 'XR' ? 'BM-' + documentNo : null });
                items.add(item);
            }
        }

        for (SAP_Receipts.ResultItem result : save(items)) {
            Assert.isTrue(result.success, result.message);
        }

        Opportunity sale = sale();
        Assert.areEqual(16, [SELECT COUNT() FROM SAP_Receipt__c WHERE Unit__c = :sale.Unit__c AND Opportunity__c = :sale.Id]);
        Assert.areEqual(new List<Integer>{ 0, 0 }, received());
    }

    @IsTest
    static void eachReceiptTypePaysOnlyItsOwnAmount() {
        Opportunity sale = sale();
        List<Payment_Schedule__c> installments = [SELECT Id FROM Payment_Schedule__c ORDER BY Installment_Sequence__c];
        insert new List<Late_Interest__c>{ lateInterest(sale.Id, installments[0].Id, 100), lateInterest(sale.Id, installments[1].Id, 150) };
        insert new Payment_Schedule__c(Name = 'Kitchen', Opportunity__c = sale.Id, Schedule_Type__c = 'Customization', Agreement_Value__c = 500,
            Tax_Amount__c = 90, Total_Received_Amount__c = 0, Agreed_Date__c = Date.today(), Demand_Letter_Sent__c = true);

        save(new List<Map<String, Object>>{
            with(with(line('1600000001', 500), 'documentType', 'SA'), 'ref1', 'INTEREST'),
            with(line('1600000002', 120), 'ref1', 'INTEREST'),
            with(with(line('1600000003', 40), 'documentType', 'DA'), 'ref1', 'INTEREST'),
            with(line('1600000004', 300), 'ref1', 'UTILITY'),
            with(line('1600000005', 200), 'ref1', 'CUSTOMIZ'),
            with(with(line('1600000006', 150), 'documentType', 'DA'), 'ref1', 'CUSTOMIZ'),
            with(with(line('1600000007', 590), 'documentType', 'DR'), 'ref1', 'CUSTOMIZ'),
            line('1600000008', 2400)
        });

        Assert.areEqual(new List<Integer>{ 1000, 1000, 350 }, received(), 'A deposit left over does not pay the customization.');
        List<Payment_Schedule__c> rows = [SELECT Interest_Paid__c, Interest_Balance__c, Total_Amount_Inclusive_Of_Tax__c, Total_Received_Amount__c,
            Total_Due_Amount__c, Total_Due_Amounts__c, Late_Interest_Amount__c FROM Payment_Schedule__c ORDER BY Installment_Sequence__c NULLS LAST];
        Assert.areEqual(100, rows[0].Interest_Paid__c, 'The oldest interest is paid first.');
        Assert.areEqual(0, rows[0].Total_Due_Amounts__c, 'Paid interest is no longer due.');
        Assert.areEqual(60, rows[1].Interest_Paid__c);
        Assert.areEqual(90, rows[1].Interest_Balance__c);
        Assert.areEqual(590, rows[2].Total_Amount_Inclusive_Of_Tax__c);
        Assert.areEqual(350, rows[2].Total_Received_Amount__c);
        Assert.areEqual(240, rows[2].Total_Due_Amount__c);

        Opportunity totals = totals();
        Assert.areEqual(160, totals.Total_Interest_Paid__c);
        Assert.areEqual(590, totals.Total_Customization_Cost__c);
        Assert.areEqual(350, totals.Total_Customization_Paid__c);
        Assert.areEqual(240, totals.Total_Customization_Due__c);
        Assert.areEqual(0, totals.Total_Amount_Paid__c, 'The customization is kept out of the price totals.');

        for (Payment_Schedule__c installment : installments) {
            installment.Demand_Letter_Sent__c = true;
        }
        update installments;
        Opportunity demanded = [SELECT Total_Interest_Accumulated__c, Total_Interest_Balance__c, Total_Amount_Paid__c, Total_Payable__c
            FROM Opportunity WHERE Id = :sale.Id WITH SYSTEM_MODE];
        Assert.areEqual(250, demanded.Total_Interest_Accumulated__c);
        Assert.areEqual(90, demanded.Total_Interest_Balance__c);
        Assert.areEqual(2000, demanded.Total_Amount_Paid__c, 'Installments only.');
        Assert.areEqual(90 + 240, demanded.Total_Payable__c, 'Interest and customization still to pay.');

        save(new List<Map<String, Object>>{ with(line('1600000002', 120), 'ref1', 'INTEREST') });
        Assert.areEqual(160, totals().Total_Interest_Paid__c, 'The same line again pays nothing twice.');

        update new List<SAP_Receipt__c>{
            new SAP_Receipt__c(Id = receipt('1600000002').Id, Reversed__c = true),
            new SAP_Receipt__c(Id = receipt('1600000005').Id, Reversed__c = true)
        };
        totals = totals();
        Assert.areEqual(40, totals.Total_Interest_Paid__c, 'A reversal gives the interest back.');
        Assert.areEqual(150, totals.Total_Customization_Paid__c);
        Assert.areEqual(new List<Integer>{ 1000, 1000, 150 }, received(), 'The installments keep their deposits.');
    }

    @IsTest
    static void aRefundLeavesCustomizationAlone() {
        insert new Payment_Schedule__c(Name = 'Kitchen', Opportunity__c = sale().Id, Schedule_Type__c = 'Customization', Agreement_Value__c = 500,
            Tax_Amount__c = 0, Total_Received_Amount__c = 0, Agreed_Date__c = Date.today());
        save(new List<Map<String, Object>>{ line('1700000001', 1500), with(line('1700000002', 500), 'ref1', 'CUSTOMIZ') });
        save(new List<Map<String, Object>>{ with(line('1700000003', 700), 'ref1', 'REFUND') });
        Assert.areEqual(new List<Integer>{ 800, 0, 500 }, received());
    }

    @IsTest
    static void aCustomizationReceiptWaitsForItsTranche() {
        save(new List<Map<String, Object>>{ with(line('1700000004', 300), 'ref1', 'CUSTOMIZ') });
        Assert.areEqual(new List<Integer>{ 0, 0 }, received());
        insert new Payment_Schedule__c(Name = 'Kitchen', Opportunity__c = sale().Id, Schedule_Type__c = 'Customization', Agreement_Value__c = 500,
            Tax_Amount__c = 0, Total_Received_Amount__c = 0, Agreed_Date__c = Date.today());
        Assert.areEqual(new List<Integer>{ 0, 0, 300 }, received());
    }

    private static Late_Interest__c lateInterest(Id bookingId, Id trancheId, Decimal amount) {
        return new Late_Interest__c(Opportunity__c = bookingId, Payment_Schedule__c = trancheId, Late_Interest_Amount__c = amount,
            Late_Interest_Date__c = Date.today());
    }

    private static Opportunity totals() {
        return [SELECT Total_Interest_Paid__c, Total_Customization_Cost__c, Total_Customization_Paid__c,
                    Total_Customization_Due__c, Total_Amount_Paid__c FROM Opportunity WHERE Id = :sale().Id WITH SYSTEM_MODE];
    }

    @IsTest
    static void aCarParkLineGoesToTheCustomersBookingInItsProject() {
        Test.setMock(HttpCalloutMock.class, new AnyCallout());
        Project__c project = new Project__c(Name = 'SOA Project', Email__c = 'soa.project@example.com',
            Location__Latitude__s = 6.9271, Location__Longitude__s = 79.8612);
        insert project;
        Block__c block = new Block__c(Name = 'SOA Block', Project__c = project.Id);
        insert block;
        Parking__c carPark = new Parking__c(Material_Code__c = 'CP-77', Block__c = block.Id, Parking_Type__c = 'Car',
            Total_Parking__c = 10, Available_Parking__c = 10);
        insert carPark;
        Opportunity sale = sale();
        update new Opportunity(Id = sale.Id, Project__c = project.Id);

        Map<String, Object> act = line('1400000007', 80);
        act.putAll(new Map<String, Object>{ 'assignment' => 'BM-INV-78', 'ref1' => 'ACT', 'reference' => 'cp-77' });
        List<SAP_Receipts.ResultItem> results = save(new List<Map<String, Object>>{ act });

        Assert.isTrue(results[0].success, results[0].message);
        SAP_Receipt__c saved = receipt('1400000007');
        Assert.areEqual(carPark.Id, saved.Parking__c, 'Matched whatever the case.');
        Assert.isNull(saved.Unit__c);
        Assert.areEqual(sale.Id, saved.Opportunity__c);
    }

    @IsTest
    static void linesThatCannotBeLinkedFailOneByOneAndTheRestAreSaved() {
        List<SAP_Receipts.ResultItem> results = save(new List<Map<String, Object>>{
            with(line('1400000010', 100), 'customerCode', '9999999'),
            with(line('1400000011', 100), 'reference', 'NO-SUCH-UNIT'),
            with(line('1400000012', 100), 'assignment', 'SO-UNKNOWN'),
            with(with(line('1400000013', 100), 'assignment', 'BM-1'), 'ref1', 'UTILITY'),
            with(line('1400000014', 100), 'documentDate', '31/31/2026'),
            with(line(null, 100), 'text', 'no number'),
            with(line('1400000015', 'abc'), 'text', 'bad amount'),
            line('1400000016', 100)
        });

        Assert.isTrue(results[0].message.contains('Customer 9999999 is not in Salesforce'), results[0].message);
        Assert.isTrue(results[1].message.contains('Material NO-SUCH-UNIT is not in Salesforce'), results[1].message);
        Assert.isTrue(results[2].message.contains('Sales order SO-UNKNOWN is not in Salesforce'), results[2].message);
        Assert.isTrue(results[3].success, 'A utility line finds the booking through the unit: ' + results[3].message);
        Assert.isTrue(results[4].message.startsWith('Not a date'), results[4].message);
        Assert.areEqual('documentNo is required.', results[5].message);
        Assert.isTrue(results[6].message.startsWith('Not a number'), results[6].message);
        Assert.isTrue(results[7].success, results[7].message);
        Assert.areEqual(2, [SELECT COUNT() FROM SAP_Receipt__c]);
    }

    @IsTest
    static void aDocumentSentTwiceInOneSetIsSavedOnce() {
        List<SAP_Receipts.ResultItem> results = save(new List<Map<String, Object>>{ line('1400000020', 100), line('1400000020', 400) });

        Assert.isTrue(results[0].message.startsWith('Skipped: a later line'));
        Assert.areEqual(400, receipt('1400000020').Amount__c);
        Assert.areEqual(new List<Integer>{ 400, 0 }, received());
    }

    // ---------------------------------------------------------------------------------------------
    // Refunds and reversals
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void aRefundTakesMoneyBackFromTheLatestInstallmentFirst() {
        save(new List<Map<String, Object>>{ line('1400000030', 1500) });
        save(new List<Map<String, Object>>{ with(line('1400000031', 700), 'ref1', 'REFUND') });

        Assert.areEqual(new List<Integer>{ 800, 0 }, received(), '500 comes off installment 2, then 200 off installment 1.');
        save(new List<Map<String, Object>>{ with(line('1400000031', 700), 'ref1', 'REFUND') });
        Assert.areEqual(new List<Integer>{ 800, 0 }, received(), 'The same refund again takes nothing more.');
    }

    @IsTest
    static void aReversalGivesBackWhatThePaymentHadPaid() {
        save(new List<Map<String, Object>>{ line('1400000040', 1500) });
        Assert.areEqual(new List<Integer>{ 1000, 500 }, received());

        // The reversing document names the one it reverses.
        save(new List<Map<String, Object>>{ with(line('1400000041', 1500), 'reversalDocument', '1400000040') });

        Assert.isTrue(receipt('1400000040').Reversed__c, 'The reversed payment is marked.');
        Assert.isTrue(receipt('1400000041').Reversed__c, 'The reversing document pays nothing itself.');
        Assert.areEqual(new List<Integer>{ 0, 0 }, received());
        Assert.areEqual(0, (Decimal) [SELECT SUM(Amount_Contributed__c) total FROM Receipt_Payment_Schedule_Link__c][0].get('total'));
        Assert.areEqual(2, [SELECT COUNT() FROM Receipt_Payment_Schedule_Link__c WHERE Adjustment_Type__c = 'Subtracted']);
    }

    @IsTest
    static void aPaymentAndItsReversalInOneSetPayNothing() {
        save(new List<Map<String, Object>>{
            line('1400000050', 600),
            with(line('1400000051', 600), 'reversalDocument', '1400000050')
        });

        Assert.isTrue(receipt('1400000050').Reversed__c);
        Assert.areEqual(new List<Integer>{ 0, 0 }, received());
    }

    @IsTest
    static void aReversedRefundPutsTheMoneyBack() {
        save(new List<Map<String, Object>>{ line('1400000060', 1500) });
        save(new List<Map<String, Object>>{ with(line('1400000061', 700), 'ref1', 'REFUND') });
        save(new List<Map<String, Object>>{ with(with(line('1400000061', 700), 'ref1', 'REFUND'), 'reversalDocument', '1400000062') });

        Assert.areEqual(new List<Integer>{ 1000, 500 }, received());
    }

    @IsTest
    static void copiedReceiptsAreNotAppliedAgain() {
        ReceiptTriggerHandler.skipAllocation = true;
        save(new List<Map<String, Object>>{ line('1400000070', 1500) });
        Assert.areEqual(new List<Integer>{ 0, 0 }, received());
    }

    // ---------------------------------------------------------------------------------------------
    // Reading SAP's formats
    // ---------------------------------------------------------------------------------------------

    @IsTest
    static void sapDatesAndAmountsAreRead() {
        Date expected = Date.newInstance(2026, 11, 25);
        Assert.areEqual(expected, SAP_Receipts.toDate('25.11.2026'));
        Assert.areEqual(expected, SAP_Receipts.toDate('2026-11-25'));
        Assert.areEqual(expected, SAP_Receipts.toDate('20261125'));
        Assert.areEqual(expected, SAP_Receipts.toDate('/Date(1795564800000)/'));
        Assert.isNull(SAP_Receipts.toDate(''));

        Assert.areEqual(1000, SAP_Receipts.toDecimal('\u00a0 1,000.00'));
        Assert.areEqual(-1000, SAP_Receipts.toDecimal('(1,000.00)'));
        Assert.areEqual(-1000, SAP_Receipts.toDecimal('1000.00-'));
        Assert.areEqual(12.5, SAP_Receipts.toDecimal(12.5));
        Assert.isNull(SAP_Receipts.toDecimal(' '));

        SAP_Receipts.Line read = SAP_Receipts.read(new Map<String, Object>{ 'DOCUMENTNO' => ' 15 ', 'CompanyCode' => '5030' }, '5055');
        Assert.areEqual('15', read.documentNo, 'Names ignore case; values are trimmed.');
        Assert.areEqual('5055', read.companyCode, 'A line has the company code it was asked for; SAP does not send one.');
    }
}