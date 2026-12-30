/**
 * Paying a batch of commission in one go.
 *
 * Finance approves claims one at a time, but they pay them in batches: a bank run goes out and comes
 * back as a list of references. This downloads every approved claim as a spreadsheet, takes the edited
 * file back, shows what it would do, and only then writes it.
 *
 * Nothing is saved from the upload itself. The file is read, checked and shown; the save is a separate
 * step on what the screen is showing, so Finance always sees the work before it happens.
 *
 * Finance only: every entry point refuses anybody without the capability to configure or approve
 * commission. Runs without sharing for the same reason CommissionApprovalService does - a claim belongs
 * to the person it pays, and Finance would otherwise be unable to write to it.
 */
public without sharing class CommissionBulkUpdateController {

    @TestVisible private static final String NOT_FINANCE =
        'Only Finance can update commission claims in bulk.';
    @TestVisible private static final String NOTHING_APPROVED =
        'There are no approved claims waiting to be paid.';
    @TestVisible private static final String FILE_EMPTY =
        'That file has no rows. Download the template, fill in the status column and upload it again.';
    @TestVisible private static final String FILE_NO_HEADER =
        'That file does not look like the template. Download it again and keep the first row as it is.';
    @TestVisible private static final String ROW_UNKNOWN =
        'No claim with this number.';
    @TestVisible private static final String ROW_NOT_APPROVED =
        'This claim is {0}, not Approved, so it cannot be paid.';
    @TestVisible private static final String ROW_BAD_STATUS =
        '"{0}" is not a status this claim can move to. An approved claim can only become Payment Released.';
    @TestVisible private static final String ROW_NEEDS_REFERENCE =
        'Enter the payment reference. A payout is never released without one.';
    @TestVisible private static final String ROW_BAD_DATE =
        '"{0}" is not a date. Use the form 2026-10-28.';
    @TestVisible private static final String ROW_UNCHANGED =
        'Nothing to change: the status in the file is the status on the claim.';
    @TestVisible private static final String ROW_DUPLICATE =
        'This claim number appears more than once in the file.';

    private static final String APPROVED = 'Approved';
    private static final String RELEASED = 'Payment Released';
    private static final String PAID = 'Paid';
    private static final String HEADER =
        'Claim Number,Sale,Designation,Paid To,Amount,Status,Payment Reference,Payment Date';

    public class TemplateFile {
        @AuraEnabled public String fileName;
        @AuraEnabled public String content;
        @AuraEnabled public Integer rows = 0;
        @AuraEnabled public String message;
    }

    public class Row {
        @AuraEnabled public Id id;
        @AuraEnabled public String reference;
        @AuraEnabled public String sale;
        @AuraEnabled public String designation;
        @AuraEnabled public String payee;
        @AuraEnabled public String amount;
        @AuraEnabled public String currentStatus;
        @AuraEnabled public String newStatus;
        @AuraEnabled public String paymentReference;
        @AuraEnabled public String paymentDate;
        @AuraEnabled public String problem;
        @AuraEnabled public Boolean ok = false;
        @AuraEnabled public String outcome;
    }

    public class Preview {
        @AuraEnabled public List<Row> rows = new List<Row>();
        @AuraEnabled public Integer ready = 0;
        @AuraEnabled public Integer problems = 0;
        @AuraEnabled public String message;
    }

    // ---------------------------------------------------------------- the template

    /** Every approved claim, as a spreadsheet Finance can open, edit and send back. */
    @AuraEnabled
    public static TemplateFile downloadTemplate() {
        TemplateFile file = new TemplateFile();
        if (!isFinance()) {
            file.message = NOT_FINANCE;
            return file;
        }
        List<String> lines = new List<String>{ HEADER };
        for (Commission_Claim__c claim : approvedClaims()) {
            lines.add(String.join(new List<String>{
                csv(claim.Name),
                csv(claim.Opportunity__c == null ? '' : claim.Opportunity__r.Name),
                csv(claim.Designation_Label__c),
                csv(payeeOf(claim)),
                csv(text(claim.Approved_Amount__c != null
                    ? claim.Approved_Amount__c : claim.Expected_Commission__c)),
                csv(claim.Claim_Status__c),
                csv(claim.Payment_Reference__c),
                csv(claim.Payment_Date__c == null ? '' : String.valueOf(claim.Payment_Date__c))
            }, ','));
        }
        file.rows = lines.size() - 1;
        // Windows Excel expects a carriage return before each new line; the reader accepts either,
        // so a file edited on a Mac and sent back still works.
        file.content = String.join(lines, '\r\n');
        file.fileName = 'commission-claims-to-pay.csv';
        if (file.rows == 0) {
            file.message = NOTHING_APPROVED;
        }
        return file;
    }

    // ---------------------------------------------------------------- reading the file back

    /** Reads the uploaded file and says what it would do. Nothing is written here. */
    @AuraEnabled
    public static Preview readFile(String body) {
        Preview preview = new Preview();
        if (!isFinance()) {
            preview.message = NOT_FINANCE;
            return preview;
        }
        List<List<String>> table = parse(body);
        if (table.isEmpty()) {
            preview.message = FILE_EMPTY;
            return preview;
        }
        List<String> header = table[0];
        if (header.isEmpty() || !header[0].trim().equalsIgnoreCase('Claim Number')) {
            preview.message = FILE_NO_HEADER;
            return preview;
        }
        if (table.size() == 1) {
            preview.message = FILE_EMPTY;
            return preview;
        }

        Set<String> names = new Set<String>();
        for (Integer i = 1; i < table.size(); i++) {
            if (!table[i].isEmpty() && String.isNotBlank(table[i][0])) {
                names.add(table[i][0].trim());
            }
        }
        Map<String, Commission_Claim__c> byName = new Map<String, Commission_Claim__c>();
        for (Commission_Claim__c claim : [
                SELECT Id, Name, Claim_Status__c, Designation_Label__c, Expected_Commission__c,
                       Approved_Amount__c, Payment_Reference__c, Payment_Date__c,
                       Opportunity__r.Name, Claimant__r.Name, Payee_Account__r.Name
                FROM Commission_Claim__c WHERE Name IN :names WITH SYSTEM_MODE]) {
            byName.put(claim.Name, claim);
        }

        Set<String> seen = new Set<String>();
        for (Integer i = 1; i < table.size(); i++) {
            List<String> cells = table[i];
            if (cells.isEmpty() || String.isBlank(String.join(cells, ''))) {
                continue;
            }
            preview.rows.add(rowOf(cells, byName, seen));
        }
        for (Row row : preview.rows) {
            if (row.ok) {
                preview.ready++;
            } else {
                preview.problems++;
            }
        }
        if (preview.rows.isEmpty()) {
            preview.message = FILE_EMPTY;
        }
        return preview;
    }

    // ---------------------------------------------------------------- the save

    /**
     * Applies exactly what the screen is showing. The rows come back from the browser rather than from
     * the file, so Finance can only ever save the work they have just read.
     */
    @AuraEnabled
    public static Preview save(String rowsJson) {
        Preview result = new Preview();
        if (!isFinance()) {
            result.message = NOT_FINANCE;
            return result;
        }
        List<Row> rows = (List<Row>) JSON.deserialize(rowsJson, List<Row>.class);
        Map<Id, Row> byId = new Map<Id, Row>();
        List<Commission_Claim__c> toSave = new List<Commission_Claim__c>();
        for (Row row : rows) {
            if (!row.ok || row.id == null) {
                result.rows.add(row);
                continue;
            }
            byId.put(row.id, row);
            toSave.add(new Commission_Claim__c(
                Id = row.id,
                Claim_Status__c = RELEASED,
                Payment_Status__c = PAID,
                Payment_Reference__c = row.paymentReference,
                Payment_Date__c = String.isBlank(row.paymentDate) ? Date.today() : Date.valueOf(row.paymentDate)));
        }
        if (!toSave.isEmpty()) {
            List<Database.SaveResult> saves = Database.update(toSave, false, AccessLevel.SYSTEM_MODE);
            for (Integer i = 0; i < saves.size(); i++) {
                Row row = byId.get(toSave[i].Id);
                if (saves[i].isSuccess()) {
                    row.outcome = RELEASED;
                    result.ready++;
                } else {
                    row.ok = false;
                    row.problem = saves[i].getErrors()[0].getMessage();
                    result.problems++;
                }
                result.rows.add(row);
            }
        }
        for (Row row : result.rows) {
            if (!row.ok && row.problem != null && row.outcome == null) {
                row.outcome = row.problem;
            }
        }
        return result;
    }

    // ---------------------------------------------------------------- the rules for one row

    private static Row rowOf(List<String> cells, Map<String, Commission_Claim__c> byName, Set<String> seen) {
        Row row = new Row();
        row.reference = cell(cells, 0);
        row.sale = cell(cells, 1);
        row.designation = cell(cells, 2);
        row.payee = cell(cells, 3);
        row.amount = cell(cells, 4);
        row.newStatus = cell(cells, 5);
        row.paymentReference = cell(cells, 6);
        row.paymentDate = cell(cells, 7);

        Commission_Claim__c claim = byName.get(row.reference);
        if (claim == null) {
            row.problem = ROW_UNKNOWN;
            return row;
        }
        row.id = claim.Id;
        row.currentStatus = claim.Claim_Status__c;
        row.designation = claim.Designation_Label__c;
        row.sale = claim.Opportunity__c == null ? row.sale : claim.Opportunity__r.Name;
        row.payee = payeeOf(claim);
        row.amount = text(claim.Approved_Amount__c != null
            ? claim.Approved_Amount__c : claim.Expected_Commission__c);

        if (!seen.add(row.reference)) {
            row.problem = ROW_DUPLICATE;
            return row;
        }
        if (claim.Claim_Status__c != APPROVED) {
            row.problem = fill(ROW_NOT_APPROVED, new List<String>{ claim.Claim_Status__c });
            return row;
        }
        if (String.isBlank(row.newStatus) || row.newStatus.equalsIgnoreCase(APPROVED)) {
            row.problem = ROW_UNCHANGED;
            return row;
        }
        if (!row.newStatus.equalsIgnoreCase(RELEASED)) {
            row.problem = fill(ROW_BAD_STATUS, new List<String>{ row.newStatus });
            return row;
        }
        row.newStatus = RELEASED;
        if (String.isBlank(row.paymentReference)) {
            row.problem = ROW_NEEDS_REFERENCE;
            return row;
        }
        if (String.isNotBlank(row.paymentDate)) {
            try {
                Date.valueOf(row.paymentDate.trim());
            } catch (Exception e) {
                row.problem = fill(ROW_BAD_DATE, new List<String>{ row.paymentDate });
                return row;
            }
        }
        row.ok = true;
        return row;
    }

    // ---------------------------------------------------------------- plumbing

    private static Boolean isFinance() {
        return CommissionAccess.can(CommissionAccess.CONFIGURE)
            || CommissionAccess.can(CommissionAccess.APPROVE);
    }

    private static List<Commission_Claim__c> approvedClaims() {
        return [SELECT Id, Name, Claim_Status__c, Designation_Label__c, Expected_Commission__c,
                       Approved_Amount__c, Payment_Reference__c, Payment_Date__c,
                       Opportunity__r.Name, Claimant__r.Name, Payee_Account__r.Name
                FROM Commission_Claim__c
                WHERE Claim_Status__c = :APPROVED
                WITH SYSTEM_MODE
                ORDER BY Name
                LIMIT 5000];
    }

    private static String payeeOf(Commission_Claim__c claim) {
        if (claim.Claimant__c != null) {
            return claim.Claimant__r.Name;
        }
        return claim.Payee_Account__c == null ? '' : claim.Payee_Account__r.Name;
    }

    private static String cell(List<String> cells, Integer at) {
        return at < cells.size() && cells[at] != null ? cells[at].trim() : '';
    }

    private static String text(Decimal value) {
        return value == null ? '' : String.valueOf(value.setScale(2));
    }

    /** A value safe to put in a comma separated file. */
    private static String csv(String value) {
        String text = value == null ? '' : value;
        return text.contains(',') || text.contains('"') || text.contains('\n')
            ? '"' + text.replace('"', '""') + '"'
            : text;
    }

    /** Reads a comma separated file, honouring quotes around a value that holds a comma. */
    @TestVisible
    private static List<List<String>> parse(String body) {
        List<List<String>> table = new List<List<String>>();
        if (String.isBlank(body)) {
            return table;
        }
        List<String> cells = new List<String>();
        String cellText = '';
        Boolean quoted = false;
        String text = body.replace('\r\n', '\n').replace('\r', '\n');
        for (Integer i = 0; i < text.length(); i++) {
            String ch = text.substring(i, i + 1);
            if (quoted) {
                if (ch == '"') {
                    if (i + 1 < text.length() && text.substring(i + 1, i + 2) == '"') {
                        cellText += '"';
                        i++;
                    } else {
                        quoted = false;
                    }
                } else {
                    cellText += ch;
                }
            } else if (ch == '"') {
                quoted = true;
            } else if (ch == ',') {
                cells.add(cellText);
                cellText = '';
            } else if (ch == '\n') {
                cells.add(cellText);
                table.add(cells);
                cells = new List<String>();
                cellText = '';
            } else {
                cellText += ch;
            }
        }
        if (cellText != '' || !cells.isEmpty()) {
            cells.add(cellText);
            table.add(cells);
        }
        return table;
    }

    private static String fill(String template, List<String> parts) {
        return String.format(template, parts);
    }
}