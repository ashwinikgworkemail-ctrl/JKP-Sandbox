public without sharing class AccountSummaryPdfController {

    // ---- header ----
    public String companyName          { get; private set; }
    public String projectName          { get; private set; }
    public String statementDate        { get; private set; }
    public String accountName          { get; private set; }
    public String accountAddress       { get; private set; }
    public String spaStatus            { get; private set; }
    public String blockName            { get; private set; }
    public String unitCode             { get; private set; }
    public String currencyCode         { get; private set; }
    public String foreignCurrencyCode  { get; private set; }

    // ---- price ----
    public String purchasePrice        { get; private set; }
    public String carParkCost          { get; private set; }
    public String totalPurchasePrice   { get; private set; }

    // ---- receipts ----
    public List<ReceiptRow> receipts       { get; private set; }
    public String receiptsTotal            { get; private set; }
    public String receiptsTotalPercent     { get; private set; }
    public Boolean showReceipts            { get; private set; }

    // ---- escrow ----
    public List<ReceiptRow> escrowReceipts { get; private set; }
    public String escrowTotal              { get; private set; }
    public String escrowTotalPercent       { get; private set; }
    public Boolean showEscrow              { get; private set; }

    // ---- total payments / balance ----
    public String totalPayments            { get; private set; }
    public String totalPaymentsPercent     { get; private set; }
    public String demandedLabel            { get; private set; }
    public String demandedAmount           { get; private set; }
    public String paymentReceived          { get; private set; }
    public String balanceDue               { get; private set; }

    // ---- interest ----
    public Boolean showInterest            { get; private set; }
    public String interestAccumulated      { get; private set; }
    public List<InterestRow> interestRows  { get; private set; }
    public Boolean hasInterestRows         { get; private set; }
    public String interestPaidTotal        { get; private set; }
    public String interestBalanceDue       { get; private set; }

    // ---- customization ----
    public Boolean showCustomization       { get; private set; }
    public String customizationCost        { get; private set; }
    public String customizationReceived    { get; private set; }
    public String customizationBalanceDue  { get; private set; }

    public Boolean hasData                 { get; private set; }

    public class ReceiptRow {
        public String paymentDate     { get; set; }
        public String transactionType { get; set; }
        public String reference       { get; set; }
        public String paymentValue    { get; set; }
        public String exRate          { get; set; }
        public String equivalentValue { get; set; }
        public String percentPaid     { get; set; }
    }

    public class InterestRow {
        public String paymentDate { get; set; }
        public String value       { get; set; }
    }

    public AccountSummaryPdfController() {
        hasData = false;
        receipts = new List<ReceiptRow>();
        escrowReceipts = new List<ReceiptRow>();
        interestRows = new List<InterestRow>();
        try {
            String rawId = ApexPages.currentPage().getParameters().get('opportunityId');
            if (String.isBlank(rawId)) {
                return;
            }
            loadData(Id.valueOf(rawId));
        } catch (Exception e) {
            System.debug('Error in AccountSummaryPdfController ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('AccountSummaryPdfController', 'constructor', e, null, 'SFA - SFDC');
            hasData = false;
        }
    }

    private void loadData(Id opportunityId) {
        Opportunity opp = [
            SELECT Id, AccountId, Account.Name, Account.BillingStreet, Account.BillingCity, Account.BillingState,
                   Account.BillingPostalCode, Account.BillingCountry, CurrencyIsoCode, SPA_Signed__c,
                   Total_Amount_Including_Tax__c, Addition_Car_Park_Cost__c, Total_Interest_Accumulated__c,
                   Total_Customization_Cost__c,
                   Project__r.Name, Project__r.Company__r.Name,
                   Unit__r.Floor__r.Block__r.Name, Unit__r.Unit_Name_Code__c
            FROM Opportunity
            WHERE Id = :opportunityId
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        // the statement must only ever be rendered for the logged in customer's own account
        List<User> users = [SELECT Id, Contact.AccountId FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1];
        Id userAccountId = (!users.isEmpty() && users[0].Contact != null) ? users[0].Contact.AccountId : null;
        if (userAccountId != null && userAccountId != opp.AccountId) {
            return;
        }
        Id accountId = userAccountId != null ? userAccountId : opp.AccountId;

        currencyCode        = opp.CurrencyIsoCode;
        foreignCurrencyCode = 'USD';
        companyName         = opp.Project__r?.Company__r?.Name;
        projectName         = opp.Project__r?.Name;
        statementDate       = formatDate(Date.today());
        accountName         = opp.Account.Name;
        accountAddress      = buildAddress(opp.Account);
        spaStatus           = opp.SPA_Signed__c == true ? 'SPA Signed' : 'SPA not signed';
        blockName           = opp.Unit__r?.Floor__r?.Block__r?.Name;
        unitCode            = opp.Unit__r?.Unit_Name_Code__c;

        Decimal price   = opp.Total_Amount_Including_Tax__c == null ? 0 : opp.Total_Amount_Including_Tax__c;
        Decimal carPark = opp.Addition_Car_Park_Cost__c == null ? 0 : opp.Addition_Car_Park_Cost__c;
        purchasePrice      = fmt(price);
        carParkCost        = carPark == 0 ? '-' : fmt(carPark);
        totalPurchasePrice = fmt(price + carPark);

        // one query, bucketed in memory. Only this booking's receipts: a customer with several units gets a
        // statement per unit, each with its own payments
        Decimal receiptsSum = 0, escrowSum = 0, interestPaidSum = 0, customizationPaidSum = 0;
        List<SAP_Receipt__c> sapReceipts = [
            SELECT Id, Document_Date__c, Transaction_Type__c, Document_Type__c, Amount__c, Local_Amount__c, Exchange_Rate__c,
                   Unit__c, Unit__r.Unit_Name_Code__c, Parking__r.Material_Code__c
            FROM SAP_Receipt__c
            WHERE Customer__c = :accountId
              AND Opportunity__c = :opp.Id
              AND Document_Type__c IN ('DZ', 'DA')
              AND Transaction_Type__c IN ('Deposit', 'Refund', 'INTEREST', 'CUSTOMIZ')
              AND Reversed__c = false
            WITH SYSTEM_MODE
            ORDER BY Document_Date__c ASC NULLS FIRST, Id ASC
        ];

        for (SAP_Receipt__c r : sapReceipts) {
            String txn  = r.Transaction_Type__c == null ? '' : r.Transaction_Type__c.toLowerCase();
            String docT = r.Document_Type__c == null ? '' : r.Document_Type__c.toUpperCase();
            Decimal equivalent = equivalentValue(r);
            // SAP sends refunds as positive amounts: money going back to the customer.
            if (txn == 'refund') {
                equivalent = -equivalent;
            }

            if (docT == 'DZ' && (txn == 'deposit' || txn == 'refund')) {
                receipts.add(buildRow(r, equivalent, price));
                receiptsSum += equivalent;
            } else if (docT == 'DA' && txn == 'deposit') {
                escrowReceipts.add(buildRow(r, equivalent, price));
                escrowSum += equivalent;
            } else if (docT == 'DZ' && txn == 'interest') {
                InterestRow ir = new InterestRow();
                ir.paymentDate = r.Document_Date__c == null ? '' : formatDate(toDate(r.Document_Date__c));
                ir.value       = fmtParen(equivalent);
                interestRows.add(ir);
                interestPaidSum += equivalent;
            } else if (docT == 'DZ' && txn == 'customiz') {
                customizationPaidSum += equivalent;
            }
        }

        showReceipts       = !receipts.isEmpty();
        receiptsTotal      = fmt(receiptsSum);
        receiptsTotalPercent = fmtPct(receiptsSum, price);

        showEscrow         = !escrowReceipts.isEmpty();
        escrowTotal        = fmt(escrowSum);
        escrowTotalPercent = fmtPct(escrowSum, price);

        Decimal allPayments = receiptsSum + escrowSum;
        totalPayments        = fmt(allPayments);
        totalPaymentsPercent = fmtPct(allPayments, price);

        // demanded so far (Payment_Schedule__c with Demand_Sent__c = true)
        Decimal demandedPct = 0, demandedSum = 0;
        // A customization has its own lines below, so its tranche is not billed here as well
        for (Payment_Schedule__c ps : [
            SELECT Installment__c, Total_Amount_Inclusive_Of_Tax__c
            FROM Payment_Schedule__c
            WHERE Opportunity__c = :opp.Id AND Demand_Letter_Sent__c = true
              AND Schedule_Type__c != 'Customization'
            WITH SYSTEM_MODE
        ]) {
            demandedPct += ps.Installment__c == null ? 0 : ps.Installment__c;
            demandedSum += ps.Total_Amount_Inclusive_Of_Tax__c == null ? 0 : ps.Total_Amount_Inclusive_Of_Tax__c;
        }
        demandedLabel  = demandedPct.setScale(2, RoundingMode.HALF_UP).stripTrailingZeros().toPlainString() + '% of Purchase Price';
        demandedAmount = fmt(demandedSum);
        paymentReceived = fmtParen(allPayments);
        balanceDue      = fmtSigned(demandedSum - allPayments);

        // interest
        Decimal interestAcc = opp.Total_Interest_Accumulated__c == null ? 0 : opp.Total_Interest_Accumulated__c;
        showInterest        = interestAcc != 0;
        interestAccumulated = fmt(interestAcc);
        hasInterestRows     = !interestRows.isEmpty();
        interestPaidTotal   = fmtParen(interestPaidSum);
        interestBalanceDue  = fmtSigned(interestAcc - interestPaidSum);

        // customization
        Decimal custCost        = opp.Total_Customization_Cost__c == null ? 0 : opp.Total_Customization_Cost__c;
        showCustomization       = custCost != 0;
        customizationCost       = fmt(custCost);
        customizationReceived   = fmtParen(customizationPaidSum);
        customizationBalanceDue = fmtSigned(custCost - customizationPaidSum);

        hasData = true;
    }

    private ReceiptRow buildRow(SAP_Receipt__c r, Decimal equivalent, Decimal price) {
        ReceiptRow row = new ReceiptRow();
        row.paymentDate     = r.Document_Date__c == null ? '' : formatDate(toDate(r.Document_Date__c));
        row.transactionType = r.Transaction_Type__c;
        row.reference       = r.Unit__c != null ? r.Unit__r.Unit_Name_Code__c : r.Parking__r?.Material_Code__c;
        Boolean hasRate     = r.Exchange_Rate__c != null && r.Exchange_Rate__c != 0;
        row.paymentValue    = hasRate ? fmtSigned(r.Amount__c) : '-';
        row.exRate          = hasRate ? r.Exchange_Rate__c.stripTrailingZeros().toPlainString() : '-';
        row.equivalentValue = fmtSigned(equivalent);
        row.percentPaid     = fmtPct(equivalent, price);
        return row;
    }

    // The LKR value: SAP's local currency amount, else Payment Value * Ex. Rate; local currency
    // receipts have no rate so the amount is already the LKR value
    private static Decimal equivalentValue(SAP_Receipt__c r) {
        if (r.Local_Amount__c != null) {
            return r.Local_Amount__c;
        }
        Decimal amount = r.Amount__c == null ? 0 : r.Amount__c;
        Boolean hasRate = r.Exchange_Rate__c != null && r.Exchange_Rate__c != 0;
        return hasRate ? amount * r.Exchange_Rate__c : amount;
    }

    private static String buildAddress(Account acc) {
        List<String> parts = new List<String>();
        for (String p : new List<String>{ acc.BillingStreet, acc.BillingCity, acc.BillingState, acc.BillingPostalCode, acc.BillingCountry }) {
            if (String.isNotBlank(p)) {
                parts.add(p.replaceAll('[\\r\\n]+', ', ').trim());
            }
        }
        return String.join(parts, ', ');
    }

    // dd.MM.yyyy
    private static String formatDate(Date value) {
        return String.valueOf(value.day()).leftPad(2, '0') + '.' + String.valueOf(value.month()).leftPad(2, '0') + '.' + value.year();
    }

    // Works whether the field is a Date or a Date/Time
    private static Date toDate(Object rawValue) {
        if (rawValue == null) {
            return null;
        }
        if (rawValue instanceof Datetime) {
            return ((Datetime) rawValue).date();
        }
        return (Date) rawValue;
    }

    // 1,234,567.89
    private static String fmt(Decimal value) {
        Decimal scaled = (value == null ? 0 : value).setScale(2, RoundingMode.HALF_UP).abs();
        List<String> pieces = String.valueOf(scaled).split('\\.');
        String digits = pieces[0];
        String decimals = pieces.size() > 1 ? pieces[1].rightPad(2, '0') : '00';

        String grouped = '';
        Integer count = 0;
        for (Integer i = digits.length() - 1; i >= 0; i--) {
            grouped = digits.substring(i, i + 1) + grouped;
            count++;
            if (count != digits.length() && Math.mod(count, 3) == 0) {
                grouped = ',' + grouped;
            }
        }
        return grouped + '.' + decimals;
    }

    // (1,234.00) for negatives
    private static String fmtSigned(Decimal value) {
        Decimal safe = value == null ? 0 : value;
        return safe < 0 ? '(' + fmt(safe) + ')' : fmt(safe);
    }

    // always in brackets, as shown for payments received / paid interest
    private static String fmtParen(Decimal value) {
        Decimal safe = value == null ? 0 : value;
        return safe == 0 ? fmt(0) : '(' + fmt(safe) + ')';
    }

    private static String fmtPct(Decimal part, Decimal whole) {
        Decimal pct = (whole == null || whole == 0 || part == null) ? 0 : (part / whole) * 100;
        return pct.setScale(2, RoundingMode.HALF_UP) + '%';
    }
}