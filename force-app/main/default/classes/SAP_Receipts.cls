/**
 * Saves SAP customer line items (the statement of account, "SOA") as SAP_Receipt__c, in bulk.
 *
 * They arrive through SAPReceiptSync (daily, per company code) and SAPReceiptCustomerSync (per
 * customer: the initial transfer). Every line is kept: payments (DZ customer receipt, DA escrow
 * deposit), invoices (DR tax, XR non-tax), late interest (SA) and tranche calling (ZN). Only DZ or
 * DA with DEPOSIT pays down the payment schedule (ReceiptTriggerHandler).
 *
 * A line is identified by its SAP Document No: a line SAP sends again updates the receipt with
 * that number. A whole set of lines costs six queries and a few DML statements, however many
 * lines it holds.
 *
 * Links, all matched regardless of case:
 *  - customerCode  -> Account.SAP_Customer_Code__c (required)
 *  - material code -> Unit__c.Material_Code__c, else Parking__c.Material_Code__c (required). It is the reference;
 *                     utility, ACT, insurance and facility booking lines may carry it in the assignment
 *                     instead, with the building management invoice number (or nothing) in the reference.
 *  - companyCode   -> not in the line: the company code the lines were asked for
 *  - assignment    -> Opportunity.SAP_Sales_Order_No__c. Utility, ACT, insurance and facility
 *                     booking lines carry the building management invoice number there instead.
 *                     A receipt always belongs to a booking (master-detail), so such a line goes to
 *                     the customer's booking of that unit, or for a car park the customer's booking
 *                     in its project; the latest one if there are several. DEPOSIT and REFUND lines
 *                     must match by sales order, because they change that booking's payment schedule.
 *
 * Reversals: a line with a Reversal Document is marked Reversed, and so is the receipt it names.
 * ReceiptTriggerHandler then takes back whatever the reversed payment had paid down.
 */
public without sharing class SAP_Receipts {

    /** Lines that change the booking's payment schedule, so they must find the booking. */
    private static final Set<String> BOOKING_TRANSACTION_TYPES = new Set<String>{ 'DEPOSIT', 'REFUND' };
    /** The picklist keeps SAP's own CUSTOMIZ, also if a line comes with the full word. */
    private static final Map<String, String> TRANSACTION_TYPE_ALIASES = new Map<String, String>{ 'CUSTOMIZE' => 'CUSTOMIZ' };

    /** One line of SAP's answer. The JSON names SAP is asked to send are in read(). */
    public class Line {
        public String companyCode;
        public String customerCode;
        public String assignment;
        public String documentNo;
        public String documentType;
        public String specialGlIndicator;
        public Date documentDate;
        public String text;
        public Decimal amount;
        public String documentCurrency;
        public Decimal localAmount;
        public String localCurrency;
        public String clearingDocument;
        public String documentHeaderText;
        public String reference;
        public String ref1;
        public String ref2;
        public String reversalDocument;
        public Decimal exchangeRate;
        /** Why the line could not be read, e.g. an amount that is not a number. */
        public String error;
        /** The line as SAP sent it, for the log. */
        public Map<String, Object> source;
    }

    /** What happened to one line, in the order they were given. */
    public class ResultItem {
        public Line line;
        public Boolean success = false;
        public String message;
        public Id recordId;

        public ResultItem(Line line) {
            this.line = line;
        }

        public String documentNo() {
            return line == null ? null : line.documentNo;
        }

        public void succeed(String message, Id recordId) {
            this.success = true;
            this.message = message;
            this.recordId = recordId;
        }

        public void fail(String message, Id recordId) {
            this.success = false;
            this.message = message;
            this.recordId = recordId;
        }
    }

    /** A record to save, and the result it reports to. */
    private class Pending {
        SAP_Receipt__c record;
        ResultItem result;
        Boolean isNew;

        Pending(SAP_Receipt__c record, ResultItem result, Boolean isNew) {
            this.record = record;
            this.result = result;
            this.isNew = isNew;
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Reading SAP's answer
    // ---------------------------------------------------------------------------------------------

    /**
     * Reads one line. The names follow the SOA field list; case is ignored:
     *   customerCode, assignment, documentNo, documentType, specialGlIndicator, documentDate, text,
     *   amountInDocumentCurrency, documentCurrency, localCurrencyAmount, localCurrency,
     *   clearingDocument, documentHeaderText, reference, ref1, ref2, reversalDocument, exchangeRate
     * Dates may be dd.MM.yyyy, yyyy-MM-dd, yyyyMMdd or /Date(ms)/. Amounts may be numbers or text
     * such as "1,000.00", "(1,000.00)" or SAP's "1000.00-".
     * SAP does not send a company code with the line: it is the one the line was asked for.
     */
    public static Line read(Map<String, Object> item, String companyCode) {
        Map<String, Object> values = new Map<String, Object>();
        for (String key : item.keySet()) {
            values.put(key.toLowerCase(), item.get(key));
        }
        Line line = new Line();
        line.source = item;
        line.companyCode = companyCode;
        line.customerCode = text(values, 'customercode');
        line.assignment = text(values, 'assignment');
        line.documentNo = text(values, 'documentno');
        line.documentType = text(values, 'documenttype') == null ? null : text(values, 'documenttype').toUpperCase();
        line.specialGlIndicator = text(values, 'specialglindicator');
        line.text = text(values, 'text');
        line.documentCurrency = text(values, 'documentcurrency') == null ? null : text(values, 'documentcurrency').toUpperCase();
        line.localCurrency = text(values, 'localcurrency') == null ? null : text(values, 'localcurrency').toUpperCase();
        line.clearingDocument = text(values, 'clearingdocument');
        line.documentHeaderText = text(values, 'documentheadertext');
        line.reference = text(values, 'reference');
        line.ref1 = text(values, 'ref1');
        line.ref2 = text(values, 'ref2');
        line.reversalDocument = text(values, 'reversaldocument');
        try {
            line.documentDate = toDate(values.get('documentdate'));
            line.amount = toDecimal(values.get('amountindocumentcurrency'));
            line.localAmount = toDecimal(values.get('localcurrencyamount'));
            line.exchangeRate = toDecimal(values.get('exchangerate'));
        } catch (Exception ex) {
            line.error = ex.getMessage();
        }
        return line;
    }

    private static String text(Map<String, Object> values, String key) {
        Object value = values.get(key);
        return value == null || String.isBlank(String.valueOf(value)) ? null : String.valueOf(value).trim();
    }

    @TestVisible
    private static Date toDate(Object value) {
        return SAPCallout.parseDate(value);
    }

    @TestVisible
    private static Decimal toDecimal(Object value) {
        if (value == null) {
            return null;
        }
        if (value instanceof Decimal) {
            return (Decimal) value;
        }
        String raw = String.valueOf(value).replace('\u00a0', '').replace(',', '').replace(' ', '').trim();
        if (String.isBlank(raw)) {
            return null;
        }
        Boolean negative = false;
        if (raw.startsWith('(') && raw.endsWith(')')) {
            negative = true;
            raw = raw.substring(1, raw.length() - 1);
        } else if (raw.endsWith('-')) {
            negative = true;
            raw = raw.removeEnd('-');
        }
        try {
            Decimal parsed = Decimal.valueOf(raw);
            return negative ? -parsed : parsed;
        } catch (Exception ex) {
            throw new IllegalArgumentException('Not a number: ' + String.valueOf(value) + '.');
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Saving
    // ---------------------------------------------------------------------------------------------

    /**
     * Creates or updates a receipt for every line. Bad lines fail
     * on their own and the rest are saved. If a document appears more than once, the last is saved.
     */
    public static List<ResultItem> saveLines(List<Line> lines) {
        List<ResultItem> results = new List<ResultItem>();
        if (lines == null || lines.isEmpty()) {
            return results;
        }

        Map<String, ResultItem> latestByDocument = new Map<String, ResultItem>();
        Set<String> customerCodes = new Set<String>();
        Set<String> materialCodes = new Set<String>();
        Set<String> salesOrders = new Set<String>();
        Set<String> documentNos = new Set<String>();
        for (Line line : lines) {
            ResultItem result = new ResultItem(line);
            results.add(result);
            String error = validate(line);
            if (error != null) {
                result.fail(error, null);
                continue;
            }
            ResultItem earlier = latestByDocument.put(key(line.documentNo), result);
            if (earlier != null) {
                earlier.succeed('Skipped: a later line for the same document was saved instead.', null);
            }
            customerCodes.add(key(line.customerCode));
            if (line.reference != null) {
                materialCodes.add(key(line.reference));
            }
            if (line.assignment != null) {
                materialCodes.add(key(line.assignment));
                salesOrders.add(key(line.assignment));
            }
            documentNos.add(key(line.documentNo));
            if (line.reversalDocument != null) {
                documentNos.add(key(line.reversalDocument));
            }
        }
        if (latestByDocument.isEmpty()) {
            return results;
        }

        Map<String, Id> accounts = new Map<String, Id>();
        for (Account account : [SELECT Id, SAP_Customer_Code__c FROM Account WHERE SAP_Customer_Code__c IN :customerCodes WITH SYSTEM_MODE]) {
            accounts.put(key(account.SAP_Customer_Code__c), account.Id);
        }
        Map<String, Id> units = new Map<String, Id>();
        for (Unit__c unit : [SELECT Id, Material_Code__c FROM Unit__c WHERE Material_Code__c IN :materialCodes WITH SYSTEM_MODE]) {
            units.put(key(unit.Material_Code__c), unit.Id);
        }
        Map<String, List<Id>> parkings = new Map<String, List<Id>>();
        Map<Id, Id> projectByParking = new Map<Id, Id>();
        for (Parking__c parking : [SELECT Id, Material_Code__c, Block__r.Project__c FROM Parking__c WHERE Material_Code__c IN :materialCodes WITH SYSTEM_MODE]) {
            String code = key(parking.Material_Code__c);
            if (!parkings.containsKey(code)) {
                parkings.put(code, new List<Id>());
            }
            parkings.get(code).add(parking.Id);
            projectByParking.put(parking.Id, parking.Block__r?.Project__c);
        }
        Map<String, Id> bookings = new Map<String, Id>();
        for (Opportunity booking : [SELECT Id, SAP_Sales_Order_No__c FROM Opportunity WHERE SAP_Sales_Order_No__c IN :salesOrders WITH SYSTEM_MODE]) {
            bookings.put(key(booking.SAP_Sales_Order_No__c), booking.Id);
        }
        Map<String, Id> latestBookings = latestBookings(accounts.values(), units.values(), new Set<Id>(projectByParking.values()));
        Map<String, SAP_Receipt__c> existing = new Map<String, SAP_Receipt__c>();
        for (SAP_Receipt__c receipt : [SELECT Id, SAP_Document_No__c, Reversed__c FROM SAP_Receipt__c WHERE SAP_Document_No__c IN :documentNos WITH SYSTEM_MODE]) {
            existing.put(key(receipt.SAP_Document_No__c), receipt);
        }

        Map<String, Pending> pendingByDocument = new Map<String, Pending>();
        for (String documentKey : latestByDocument.keySet()) {
            ResultItem result = latestByDocument.get(documentKey);
            Line line = result.line;

            Id accountId = accounts.get(key(line.customerCode));
            if (accountId == null) {
                result.fail('Customer ' + line.customerCode + ' is not in Salesforce (no Account with this SAP Customer Code).', null);
                continue;
            }
            String material = line.reference;
            if (!units.containsKey(key(material)) && !parkings.containsKey(key(material)) && line.assignment != null
                    && (units.containsKey(key(line.assignment)) || parkings.containsKey(key(line.assignment)))) {
                material = line.assignment;
            }
            Id unitId = units.get(key(material));
            List<Id> parkingIds = parkings.get(key(material));
            if (unitId == null && parkingIds != null && parkingIds.size() > 1) {
                result.fail('More than one Parking record has material code ' + material + '.', null);
                continue;
            }
            if (unitId == null && parkingIds == null) {
                result.fail('Material ' + (material == null ? line.assignment : material) + ' is not in Salesforce (no Unit with this SAP Code and no Parking with this Material Code).', null);
                continue;
            }
            String transactionType = transactionType(line.ref1);
            Id bookingId = line.assignment == null ? null : bookings.get(key(line.assignment));
            if (bookingId == null && BOOKING_TRANSACTION_TYPES.contains(transactionType)) {
                result.fail('Sales order ' + line.assignment + ' is not in Salesforce (no Opportunity with this SAP Sales Order No). '
                    + 'A ' + transactionType + ' line must find its booking.', null);
                continue;
            }
            if (bookingId == null) {
                bookingId = unitId != null
                    ? latestBookings.get(accountId + '|' + unitId)
                    : latestBookings.get(accountId + '|' + projectByParking.get(parkingIds[0]));
            }
            if (bookingId == null) {
                result.fail('No booking found: ' + (line.assignment == null ? 'no Assignment' : 'Assignment ' + line.assignment + ' is not an SAP Sales Order No')
                    + ', and customer ' + line.customerCode + ' has no booking of ' + (unitId != null ? 'unit ' : 'a car park in the project of ')
                    + material + '.', null);
                continue;
            }

            SAP_Receipt__c current = existing.get(documentKey);
            SAP_Receipt__c record = current == null
                ? new SAP_Receipt__c(Name = line.documentNo, SAP_Document_No__c = line.documentNo)
                : new SAP_Receipt__c(Id = current.Id);
            record.Customer__c = accountId;
            record.Unit__c = unitId;
            record.Parking__c = unitId == null ? parkingIds[0] : null;
            record.Opportunity__c = bookingId;
            record.Transaction_type__c = transactionType;
            mapLine(record, line);
            pendingByDocument.put(documentKey, new Pending(record, result, current == null));
        }

        // The documents these lines reverse: marked Reversed too, whether they are saved already or
        // arrive in the same set. A line that only marks another is reported on the reversing line.
        List<Pending> reversals = new List<Pending>();
        for (Pending pending : pendingByDocument.values()) {
            String target = pending.result.line.reversalDocument;
            if (target == null) {
                continue;
            }
            Pending sameSet = pendingByDocument.get(key(target));
            SAP_Receipt__c saved = existing.get(key(target));
            if (sameSet != null) {
                sameSet.record.Reversed__c = true;
            } else if (saved != null && !saved.Reversed__c) {
                reversals.add(new Pending(new SAP_Receipt__c(Id = saved.Id, Reversed__c = true), pending.result, false));
            }
        }

        List<Pending> toInsert = new List<Pending>();
        List<Pending> toUpdate = new List<Pending>();
        for (Pending pending : pendingByDocument.values()) {
            (pending.isNew ? toInsert : toUpdate).add(pending);
        }
        apply(toInsert, Database.insert(records(toInsert), false, AccessLevel.SYSTEM_MODE), 'Receipt created.');
        apply(toUpdate, Database.update(records(toUpdate), false, AccessLevel.SYSTEM_MODE), 'Receipt updated.');
        List<Database.SaveResult> marked = Database.update(records(reversals), false, AccessLevel.SYSTEM_MODE);
        for (Integer i = 0; i < marked.size(); i++) {
            if (!marked[i].isSuccess()) {
                reversals[i].result.fail('Saved, but the reversed document ' + reversals[i].result.line.reversalDocument
                    + ' could not be marked Reversed: ' + messages(marked[i]), reversals[i].result.recordId);
            }
        }
        return results;
    }

    /**
     * The latest booking of each customer by unit ("accountId|unitId") and by project
     * ("accountId|projectId"), for lines whose Assignment is not a sales order.
     */
    private static Map<String, Id> latestBookings(List<Id> accountIds, List<Id> unitIds, Set<Id> projectIds) {
        Map<String, Id> latest = new Map<String, Id>();
        if (accountIds.isEmpty() || (unitIds.isEmpty() && projectIds.isEmpty())) {
            return latest;
        }
        for (Opportunity booking : [
            SELECT Id, AccountId, Unit__c, Project__c FROM Opportunity
            WHERE AccountId IN :accountIds AND (Unit__c IN :unitIds OR Project__c IN :projectIds)
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC, Id DESC
        ]) {
            for (Id target : new List<Id>{ booking.Unit__c, booking.Project__c }) {
                String key = booking.AccountId + '|' + target;
                if (target != null && !latest.containsKey(key)) {
                    latest.put(key, booking.Id);
                }
            }
        }
        return latest;
    }

    private static String validate(Line line) {
        if (line == null) {
            return 'Line is empty.';
        }
        if (line.error != null) {
            return line.error;
        }
        if (line.documentNo == null) {
            return 'documentNo is required.';
        }
        if (line.customerCode == null) {
            return 'customerCode is required.';
        }
        if (line.reference == null && line.assignment == null) {
            return 'The material code is required, in reference or assignment.';
        }
        if (line.amount == null) {
            return 'amountInDocumentCurrency is required.';
        }
        return null;
    }

    private static void mapLine(SAP_Receipt__c record, Line line) {
        record.Company_Code__c = line.companyCode;
        record.Document_Type__c = line.documentType;
        record.Special_GL_Indicator__c = line.specialGlIndicator;
        record.Document_Date__c = line.documentDate;
        record.Transaction_Date__c = line.documentDate;
        record.Item_Text__c = line.text;
        record.Amount__c = line.amount;
        if (line.documentCurrency != null) {
            record.put('CurrencyIsoCode', line.documentCurrency);
        }
        // A line in local currency may come without a local amount: it is the same amount.
        record.Local_Amount__c = line.localAmount != null ? line.localAmount
            : (line.documentCurrency != null && line.documentCurrency == line.localCurrency ? line.amount : null);
        record.Local_Currency__c = line.localCurrency;
        record.Exchange_Rate__c = line.exchangeRate;
        record.Clearing_Document__c = line.clearingDocument;
        record.Document_Header_Text__c = line.documentHeaderText;
        record.Reference__c = line.reference;
        record.Assignment__c = line.assignment;
        record.Reference_2__c = line.ref2;
        record.Reversal_Document__c = line.reversalDocument;
        // Once reversed, always reversed: a later copy of the line without the field cannot undo it.
        if (line.reversalDocument != null) {
            record.Reversed__c = true;
        }
    }

    private static String transactionType(String ref1) {
        if (ref1 == null) {
            return null;
        }
        String value = ref1.trim().toUpperCase();
        return TRANSACTION_TYPE_ALIASES.containsKey(value) ? TRANSACTION_TYPE_ALIASES.get(value) : value;
    }

    private static String key(String value) {
        return value == null ? null : value.trim().toLowerCase();
    }

    private static List<SAP_Receipt__c> records(List<Pending> pending) {
        List<SAP_Receipt__c> records = new List<SAP_Receipt__c>();
        for (Pending p : pending) {
            records.add(p.record);
        }
        return records;
    }

    private static void apply(List<Pending> pending, List<Database.SaveResult> saveResults, String successMessage) {
        for (Integer i = 0; i < saveResults.size(); i++) {
            if (saveResults[i].isSuccess()) {
                pending[i].result.succeed(successMessage, saveResults[i].getId());
            } else {
                pending[i].result.fail(messages(saveResults[i]), pending[i].record.Id);
            }
        }
    }

    private static String messages(Database.SaveResult saved) {
        List<String> messages = new List<String>();
        for (Database.Error error : saved.getErrors()) {
            messages.add(error.getMessage() + (error.getFields().isEmpty() ? '' : ' ' + error.getFields()));
        }
        return messages.isEmpty() ? 'Save failed.' : String.join(messages, '; ');
    }
}