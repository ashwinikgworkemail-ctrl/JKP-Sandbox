/**
 * The money figures of one booking, worked out exactly as the Account Summary PDF works them out
 * (AccountSummaryPdfController), so that the customer portal's My Account and My Payables tabs always say what the
 * statement says. If the statement's rules change, change them here too: AccountStatementFiguresTest renders the PDF
 * and these figures from the same records and fails when the two disagree.
 *
 * - Payments received: SAP payments (DZ) of type Deposit, less Refunds (SAP sends a refund as a positive amount), plus
 *   escrow payments (DA) of type Deposit, each at its LKR value (the local amount, else amount x exchange rate).
 * - Billed: the payment schedule lines whose demand letter has been sent.
 * - Interest and customization: the booking's own figures, less the SAP payments (DZ) of type Interest / Customize.
 * - Any other SAP charge (utility, ACT, insurance ...), which the statement does not show: invoiced is the invoice
 *   documents (DR, XR, SA), paid is the payment documents (DZ, DA).
 * Only this booking's lines of this customer count, and never a reversed one.
 */
public without sharing class AccountStatementFigures {

    private static final Set<String> INVOICE_DOCUMENTS = new Set<String>{ 'DR', 'XR', 'SA' };
    private static final Set<String> PAYMENT_DOCUMENTS = new Set<String>{ 'DZ', 'DA' };

    public Decimal purchasePrice { get; private set; }
    public Decimal carParkCost { get; private set; }
    public Decimal demanded { get; private set; }
    public Decimal paymentsReceived { get; private set; }
    public Date lastPaymentOn { get; private set; }
    public Decimal interestAccumulated { get; private set; }
    public Decimal interestPaid { get; private set; }
    public Date lastInterestPaymentOn { get; private set; }
    public Decimal customizationCost { get; private set; }
    public Decimal customizationPaid { get; private set; }
    public Date lastCustomizationPaymentOn { get; private set; }
    // SAP's own wording of the statement's charges when a line of them exists ("DEPOSIT", "CUSTOMIZ", "INTEREST")
    public String depositLabel { get; private set; }
    public String customizationLabel { get; private set; }
    public String interestLabel { get; private set; }
    // The other SAP charges, by their wording, in the order of their first line
    public List<Charge> otherCharges { get; private set; }

    public class Charge {
        public String label { get; private set; }
        public Decimal invoiced { get; private set; }
        public Decimal paid { get; private set; }
        public Date lastPaymentOn { get; private set; }
    }

    /**
     * The figures of a booking for its customer. The booking must carry Total_Amount_Including_Tax__c,
     * Addition_Car_Park_Cost__c, Total_Interest_Accumulated__c and Total_Customization_Cost__c.
     */
    public AccountStatementFigures(Opportunity booking, Id customerAccountId) {
        purchasePrice = orZero(booking.Total_Amount_Including_Tax__c);
        carParkCost = orZero(booking.Addition_Car_Park_Cost__c);
        interestAccumulated = orZero(booking.Total_Interest_Accumulated__c);
        customizationCost = orZero(booking.Total_Customization_Cost__c);
        demanded = 0;
        paymentsReceived = 0;
        interestPaid = 0;
        customizationPaid = 0;
        otherCharges = new List<Charge>();

        // A customization has its own lines on the statement, so its tranche is not billed here as well
        for (Payment_Schedule__c line : [
            SELECT Total_Amount_Inclusive_Of_Tax__c
            FROM Payment_Schedule__c
            WHERE Opportunity__c = :booking.Id AND Demand_Letter_Sent__c = true
              AND Schedule_Type__c != 'Customization'
            WITH SYSTEM_MODE
        ]) {
            demanded += orZero(line.Total_Amount_Inclusive_Of_Tax__c);
        }

        Map<String, Charge> others = new Map<String, Charge>();
        for (SAP_Receipt__c line : [
            SELECT Document_Date__c, Transaction_Date__c, Transaction_Type__c, Document_Type__c, Amount__c,
                   Local_Amount__c, Exchange_Rate__c
            FROM SAP_Receipt__c
            WHERE Customer__c = :customerAccountId AND Opportunity__c = :booking.Id AND Reversed__c = false
            WITH SYSTEM_MODE
            ORDER BY Document_Date__c ASC NULLS FIRST, Id ASC
        ]) {
            String wording = line.Transaction_Type__c == null ? '' : line.Transaction_Type__c;
            String type = wording.toLowerCase();
            String document = line.Document_Type__c == null ? '' : line.Document_Type__c.toUpperCase();
            Decimal value = lkrValue(line);
            Date onDate = line.Document_Date__c != null ? line.Document_Date__c : line.Transaction_Date__c;

            if (type == 'deposit' || type == 'refund') {
                depositLabel = type == 'deposit' && depositLabel == null ? wording.trim() : depositLabel;
                if (document == 'DZ' || (document == 'DA' && type == 'deposit')) {
                    paymentsReceived += type == 'refund' ? -value : value;
                    lastPaymentOn = later(lastPaymentOn, onDate);
                }
            } else if (type == 'interest') {
                interestLabel = interestLabel == null ? wording.trim() : interestLabel;
                if (document == 'DZ') {
                    interestPaid += value;
                    lastInterestPaymentOn = later(lastInterestPaymentOn, onDate);
                }
            } else if (type == 'customiz') {
                customizationLabel = customizationLabel == null ? wording.trim() : customizationLabel;
                if (document == 'DZ') {
                    customizationPaid += value;
                    lastCustomizationPaymentOn = later(lastCustomizationPaymentOn, onDate);
                }
            } else if (String.isNotBlank(wording)
                    && (INVOICE_DOCUMENTS.contains(document) || PAYMENT_DOCUMENTS.contains(document))) {
                String key = wording.trim().toLowerCase();
                Charge charge = others.get(key);
                if (charge == null) {
                    charge = new Charge();
                    charge.label = wording.trim();
                    charge.invoiced = 0;
                    charge.paid = 0;
                    others.put(key, charge);
                    otherCharges.add(charge);
                }
                if (INVOICE_DOCUMENTS.contains(document)) {
                    charge.invoiced += value;
                } else {
                    charge.paid += value;
                    charge.lastPaymentOn = later(charge.lastPaymentOn, onDate);
                }
            }
        }
    }

    /** "Purchase Price - including Car Park" on the statement. */
    public Decimal purchasePriceWithCarPark() {
        return purchasePrice + carParkCost;
    }

    /** "Balance Due" under the payments: what has been billed less what has been paid (below 0 when paid ahead). */
    public Decimal balanceDue() {
        return demanded - paymentsReceived;
    }

    public Decimal interestBalanceDue() {
        return interestAccumulated - interestPaid;
    }

    public Decimal customizationBalanceDue() {
        return customizationCost - customizationPaid;
    }

    /** The payments as a share of the purchase price: the statement's "Total Payments" percentage. */
    public Decimal percentagePaid() {
        return purchasePrice == 0 ? 0 : (paymentsReceived / purchasePrice * 100).setScale(2, RoundingMode.HALF_UP);
    }

    /**
     * Everything still to pay: the balance due, the interest not yet paid and the customization not yet paid. A
     * charge paid ahead does not lower another, as SAP keeps each charge on its own.
     */
    public Decimal totalPayable() {
        return Math.max(balanceDue(), 0) + Math.max(interestBalanceDue(), 0) + Math.max(customizationBalanceDue(), 0);
    }

    // The LKR value: SAP's local currency amount, else amount x exchange rate; a local currency line has no rate
    private static Decimal lkrValue(SAP_Receipt__c line) {
        if (line.Local_Amount__c != null) {
            return line.Local_Amount__c;
        }
        Decimal amount = orZero(line.Amount__c);
        Boolean hasRate = line.Exchange_Rate__c != null && line.Exchange_Rate__c != 0;
        return hasRate ? amount * line.Exchange_Rate__c : amount;
    }

    private static Date later(Date current, Date candidate) {
        if (candidate == null) {
            return current;
        }
        return current == null || candidate > current ? candidate : current;
    }

    private static Decimal orZero(Decimal value) {
        return value == null ? 0 : value;
    }
}