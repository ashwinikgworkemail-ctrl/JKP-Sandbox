/**
 * The team's CLM documents on the case lanes.
 *
 * Generating and previewing a document stays the team's own Apex (DocGenController.generateDocument,
 * getStatus and getPreviewUrl - the same templates and the same PDF as their own buttons). This class
 * does what a case lane needs after that:
 *   - it files the generated PDF in the right folder of the ticket's SharePoint, creating the folder
 *     when the ticket has none yet, and
 *   - it holds the same PDF for the lane to email, in the same transaction as the task that sends
 *     it closes - so the version filed is exactly the version emailed. The email itself is the
 *     team's (DocGenDelivery.sendDocumentEmail, through sendDocument below); each lane still decides
 *     who it goes to.
 *
 * Where each document is made and where it goes:
 *   Deed of Assignment       Legal, "Confirm / amend DOA"           Confirmed DOA         emailed as Legal confirms
 *   Addendum to the SPA      Legal, "Confirm Addendum" / "... Draft" Confirmed Addendum    emailed as Legal confirms
 *   Deed of Transfer         CS, the draft steps                    DOT Draft             emailed when Legal confirms it
 *   Deed of Cancellation     Legal, "Draft the Deed of Cancellation" Deed of Cancellation  goes to the approvers, not the customer
 *   Notice / Letter of Termination   CS, Send                       Case Documents        emailed on Send
 *   2nd and Final reminders  the nightly run (CaseReminderLetters)  the team's own automatic delivery
 *
 * Callouts first, records after: prepare() only calls out, commitFiling() only writes, so a caller
 * can file and then close its task in one transaction.
 */
public with sharing class CaseClmDocuments {

    public class ClmException extends Exception {}

    public static final String KEY_DOA      = 'Deed_Of_Assignment';
    public static final String KEY_ADDENDUM = 'Addendum_To_SPA';
    public static final String KEY_DOT      = 'Deed_Of_Transfer';
    public static final String KEY_DEED_OF_CANCELLATION = 'Deed_Of_Cancellation';
    public static final String KEY_NOTICE   = 'Notice_Of_Termination';
    public static final String KEY_LETTER   = 'Termination_Letter';
    public static final String KEY_REMINDER_2     = 'Tranche_Call_2_Reminder';
    public static final String KEY_REMINDER_FINAL = 'Tranche_Call_Final_Reminder';

    public static final String FOLDER_DOA       = 'Confirmed DOA';
    public static final String FOLDER_ADDENDUM  = 'Confirmed Addendum';
    public static final String FOLDER_DOT       = 'DOT Draft';
    public static final String FOLDER_DEED_OF_CANCELLATION = 'Deed of Cancellation';
    public static final String FOLDER_LETTERS   = 'Case Documents';

    // The only folders a screen may ask for, so a caller cannot make folders of its own choosing
    private static final Set<String> FOLDERS = new Set<String>{
        FOLDER_DOA, FOLDER_ADDENDUM, FOLDER_DOT, FOLDER_DEED_OF_CANCELLATION, FOLDER_LETTERS
    };

    // The PDF filed in this transaction, per ticket, for the lane's email to attach
    private static Map<Id, Messaging.EmailFileAttachment> attached = new Map<Id, Messaging.EmailFileAttachment>();
    // The same filing, for the team's document email (sendFiledDocument)
    private static Map<Id, Filing> filed = new Map<Id, Filing>();
    // Why a lane's email for a ticket was refused in this transaction, so the screen can say so
    private static Map<Id, String> refusals = new Map<Id, String>();
    // Bookings read for the document email, once per transaction
    private static Map<Id, Opportunity> bookingsForEmail = new Map<Id, Opportunity>();

    @TestVisible private static ContentVersion testPdf;

    // =====================================================================================
    // FILING
    // =====================================================================================
    /** One generated PDF on its way into a ticket folder. */
    public class Filing {
        public Id caseId;
        public String dgpId;
        public String folderName;
        public String fileName;
        public Blob body;
        public Id subDocumentId;
        Id documentId;
        String folderId;
        Boolean newDocument = false;
        Boolean documentNeedsFolderId = false;
        String newCaseFolderId;
        String itemId;
        String storedName;
    }

    /**
     * The SharePoint half: finds or makes the folder and uploads the PDF. Only callouts - nothing is
     * written - so the caller may still call out, and nothing needs undoing if it fails.
     */
    public static Filing prepare(Id caseId, String dgpId, String folderName) {
        if (caseId == null || caseId.getSObjectType() != Case.SObjectType) {
            throw new ClmException('Open this from the ticket.');
        }
        if (!FOLDERS.contains(folderName)) {
            throw new ClmException('The document cannot be filed in "' + folderName + '".');
        }
        ContentVersion pdf = generatedPdf(caseId, dgpId);

        Filing filing = new Filing();
        filing.caseId = caseId;
        filing.dgpId = dgpId;
        filing.folderName = folderName;
        filing.fileName = pdf.Title.endsWithIgnoreCase('.pdf') ? pdf.Title : pdf.Title + '.pdf';
        filing.body = pdf.VersionData;

        Case ticket = [
            SELECT Id, CaseNumber, Type, Document_Id__c, Opportunity__r.Document_Id__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        Document__c folder;
        for (Document__c candidate : [
            SELECT Id, Document_Id__c FROM Document__c
            WHERE Case__c = :caseId AND Name = :folderName
            WITH SYSTEM_MODE ORDER BY CreatedDate
        ]) {
            if (folder == null || (String.isBlank(folder.Document_Id__c) && String.isNotBlank(candidate.Document_Id__c))) {
                folder = candidate;
            }
        }
        if (folder != null) {
            filing.documentId = folder.Id;
        }
        if (folder != null && String.isNotBlank(folder.Document_Id__c)) {
            filing.folderId = folder.Document_Id__c;
        } else {
            // The ticket's folder is normally made just after it is raised; some tickets never got
            // one. It is made here the same way - "<case number> - <type>" inside the booking's folder.
            String caseFolderId = ticket.Document_Id__c;
            if (String.isBlank(caseFolderId)) {
                caseFolderId = SharePointDocumentManagerController.createFolder(
                    ticket.Opportunity__r?.Document_Id__c,
                    ticket.CaseNumber + ' - ' + (String.isBlank(ticket.Type) ? 'Case' : ticket.Type));
                filing.newCaseFolderId = caseFolderId;
            }
            filing.folderId = SharePointDocumentManagerController.createFolder(caseFolderId, folderName);
            filing.newDocument = folder == null;
            filing.documentNeedsFolderId = folder != null;
        }

        filing.itemId = SharePointDocumentManagerController.uploadBase64(
            filing.folderId, filing.fileName, EncodingUtil.base64Encode(filing.body), true);
        filing.storedName = SharePointDocumentManagerController.linkFile(filing.folderId, filing.itemId).storedName;
        return filing;
    }

    /**
     * The Salesforce half: the folder and file records, and the PDF held for the lane's email. No
     * callout may follow this in the same transaction.
     */
    public static Id commitFiling(Filing filing) {
        if (filing.newCaseFolderId != null) {
            Database.update(new Case(Id = filing.caseId, Document_Id__c = filing.newCaseFolderId), AccessLevel.SYSTEM_MODE);
        }
        if (filing.newDocument) {
            Document__c folder = new Document__c(
                Name = filing.folderName, Case__c = filing.caseId, Document_Id__c = filing.folderId);
            Database.insert(folder, AccessLevel.SYSTEM_MODE);
            filing.documentId = folder.Id;
        } else if (filing.documentNeedsFolderId) {
            Database.update(new Document__c(Id = filing.documentId, Document_Id__c = filing.folderId), AccessLevel.SYSTEM_MODE);
        }
        Sub_Document__c file = new Sub_Document__c(
            Name = (String.isNotBlank(filing.storedName) ? filing.storedName : filing.fileName).left(80),
            Document__c = filing.documentId,
            Item_Id__c = filing.itemId
        );
        Database.insert(file, AccessLevel.SYSTEM_MODE);
        filing.subDocumentId = file.Id;

        Messaging.EmailFileAttachment attachment = new Messaging.EmailFileAttachment();
        attachment.setFileName(filing.fileName);
        attachment.setBody(filing.body);
        attachment.setContentType('application/pdf');
        attached.put(filing.caseId, attachment);
        filed.put(filing.caseId, filing);
        return file.Id;
    }

    /**
     * Removes the generated PDF and its data file from Salesforce - the copy that counts is in
     * SharePoint. The attachment held for the email is already in memory, so this may run after the
     * email has been queued.
     */
    public static void discardGenerated(Id caseId, String dgpId) {
        if (Test.isRunningTest() || caseId == null || String.isBlank(dgpId)) {
            return;
        }
        try {
            DocGenController.deleteGeneratedFiles(caseId, dgpId);
        } catch (Exception e) {
            // Housekeeping only - a copy left in Salesforce must never undo a confirmed step
            System.debug(LoggingLevel.WARN, 'Generated files kept for ' + caseId + ': ' + e.getMessage());
        }
    }

    // =====================================================================================
    // WHAT THE LANE EMAILS READ
    // =====================================================================================
    /** The PDF filed for this ticket in this transaction, or null if the step was closed without one. */
    public static Messaging.EmailFileAttachment attachmentFor(Id caseId) {
        return caseId == null ? null : attached.get(caseId);
    }

    public static Boolean hasAttachment(Id caseId) {
        return attachmentFor(caseId) != null;
    }

    public static void noteRefusal(Id caseId, String why) {
        if (caseId != null) {
            refusals.put(caseId, String.isBlank(why) ? 'the email was refused' : why);
        }
    }

    public static String refusalFor(Id caseId) {
        return caseId == null ? null : refusals.get(caseId);
    }

    /** Reads a send's results; any refusal is noted against the ticket. True when all went. */
    public static Boolean noteResults(Id caseId, List<Messaging.SendEmailResult> results) {
        Boolean allWent = true;
        for (Messaging.SendEmailResult result : results) {
            if (result.isSuccess()) {
                continue;
            }
            allWent = false;
            List<String> reasons = new List<String>();
            for (Messaging.SendEmailError problem : result.getErrors()) {
                reasons.add(problem.getMessage());
            }
            noteRefusal(caseId, String.join(reasons, '; '));
        }
        return allWent;
    }

    // =====================================================================================
    // EMAILING THE DOCUMENT - THE TEAM'S DocGenDelivery.sendDocumentEmail
    // =====================================================================================
    /** Someone a document goes to. A blank name means the booking's customer. */
    public class Recipient {
        public String name;
        public String email;
        public Recipient(String name, String email) {
            this.name = name;
            this.email = email;
        }
    }

    /** What a send did: the addresses it reached, and the ones it did not with the reason. */
    public class Sent {
        public List<String> reached = new List<String>();
        public List<String> missed = new List<String>();
    }

    /**
     * Emails the PDF filed for this ticket in this transaction with the team's document email. A
     * refusal - or nobody to send to - is noted against the ticket, so the screen that confirmed
     * stays open (failIfRefused).
     */
    public static Sent sendFiledDocument(Id caseId, String configKey, Id oppId, List<Recipient> recipients) {
        Filing filing = caseId == null ? null : filed.get(caseId);
        if (filing == null) {
            return new Sent();
        }
        Sent result = sendDocument(configKey, oppId, filing.fileName, filing.body, recipients);
        if (!result.missed.isEmpty()) {
            noteRefusal(caseId, String.join(result.missed, '; '));
        } else if (result.reached.isEmpty()) {
            noteRefusal(caseId, 'there is no email address for the customer');
        }
        return result;
    }

    /**
     * Every case document goes out with the team's branded email, DocGenDelivery.sendDocumentEmail,
     * once per recipient. That method writes to the booking's customer; a lane can have others (the
     * co-purchaser being added, the ticket's own contact), so each send is handed a copy of the
     * booking - in memory only, nothing is saved - with the recipient in the customer's place. The
     * team's method logs every email it sends on the booking.
     */
    public static Sent sendDocument(String configKey, Id oppId, String fileName, Blob pdf, List<Recipient> recipients) {
        Sent result = new Sent();
        Opportunity booking = bookingForEmail(oppId);
        Set<String> seen = new Set<String>();
        for (Recipient person : recipients == null ? new List<Recipient>() : recipients) {
            String address = person == null || String.isBlank(person.email) ? null : person.email.trim();
            if (address == null || !seen.add(address.toLowerCase())) {
                continue;
            }
            String name = String.isNotBlank(person.name) ? person.name
                : (booking.Account != null && String.isNotBlank(booking.Account.Name) ? booking.Account.Name : 'Customer');
            Opportunity addressed = booking.clone(true, false, false, false);
            addressed.Account = new Account(Id = booking.AccountId, Name = name, Email__c = address);
            try {
                DocGenDelivery.sendDocumentEmail(configKey, addressed, fileName, pdf);
                result.reached.add(address);
            } catch (Exception refused) {
                result.missed.add(address + ' (' + refused.getMessage() + ')');
            }
        }
        return result;
    }

    private static Opportunity bookingForEmail(Id oppId) {
        if (oppId == null) {
            return new Opportunity();
        }
        if (!bookingsForEmail.containsKey(oppId)) {
            List<Opportunity> found = [
                // Every field DocGenDelivery.sendDocumentEmail reads - an unqueried one throws there.
                // The team added the tower (Block Code) on 2026-12-23/24.
                SELECT Id, Name, AccountId, Account.Name, Account.Email__c, Project__r.Name,
                       Project__r.Company__r.Name, Unit__r.Unit_Name_Code__c,
                       Unit__r.Floor__r.Block__r.Block_Code__c
                FROM Opportunity WHERE Id = :oppId WITH SYSTEM_MODE LIMIT 1
            ];
            bookingsForEmail.put(oppId, found.isEmpty() ? new Opportunity() : found[0]);
        }
        return bookingsForEmail.get(oppId);
    }

    /**
     * After a screen has filed a document and closed its step: if the lane's email was refused, the
     * whole thing is undone so the step stays open and can be tried again (BRD DOA 09.4, ACP 05.3,
     * OAD 05.3 - the flow does not advance on a failed send).
     */
    public static void failIfRefused(Id caseId) {
        String why = refusalFor(caseId);
        if (why != null) {
            throw new ClmException('The email to the customer could not be sent (' + why + '), so nothing '
                + 'has been closed. Check the email address on the ticket and try again.');
        }
    }

    // =====================================================================================
    // SCREEN CALLS
    // =====================================================================================
    public class Filed {
        @AuraEnabled public Id subDocumentId;
        @AuraEnabled public String fileName;
        @AuraEnabled public String folderName;
    }

    /**
     * Files a generated draft without sending it anywhere - the Deed of Transfer draft (which goes to
     * Legal next) and the Deed of Cancellation (which goes to the approvers next).
     */
    @AuraEnabled
    public static Filed fileDocument(Id caseId, String dgpId, String folderName) {
        try {
            Filing filing = prepare(caseId, dgpId, folderName);
            commitFiling(filing);
            discardGenerated(caseId, dgpId);
            Filed result = new Filed();
            result.subDocumentId = filing.subDocumentId;
            result.fileName = filing.fileName;
            result.folderName = folderName;
            return result;
        } catch (Exception e) {
            throw problem(e.getMessage());
        }
    }

    /** Throws a generated document away (the screen was closed, or it was generated again). */
    @AuraEnabled
    public static void discard(Id caseId, String dgpId) {
        discardGenerated(caseId, dgpId);
    }

    /**
     * Run by the screen just before it asks for a document. The team's termination letters read the
     * reminder dates off the tranche, while this lane records them on the ticket, so they are copied
     * across first. A separate call because the generation itself calls out before it writes.
     */
    @AuraEnabled
    public static void beforeGenerate(Id caseId, String configKey) {
        try {
            if (configKey == KEY_NOTICE || configKey == KEY_LETTER
                    || configKey == KEY_REMINDER_2 || configKey == KEY_REMINDER_FINAL) {
                syncTrancheDates(new Set<Id>{ caseId });
            }
        } catch (Exception e) {
            throw problem(e.getMessage());
        }
    }

    /**
     * Copies the Deed of Cancellation ticket's dates onto its tranche, where the team's letters read
     * them: First / Second / Final Reminder Sent Date, and the Notice date the Letter of Termination
     * refers back to. Only blanks are filled, so a date already on the tranche is never moved.
     */
    public static void syncTrancheDates(Set<Id> caseIds) {
        List<Payment_Schedule__c> changes = new List<Payment_Schedule__c>();
        for (Case ticket : [
            SELECT Id, Payment_Schedule__c, First_Reminder_Sent_On__c, Second_Reminder_Sent_On__c,
                   Final_Reminder_Sent_On__c, Notice_Served_On__c,
                   Payment_Schedule__r.First_Reminder_Sent_Date__c,
                   Payment_Schedule__r.Second_Reminder_Sent_Date__c,
                   Payment_Schedule__r.Final_Reminder_Sent_Date__c,
                   Payment_Schedule__r.Termination_Letter_Sent_Date__c
            FROM Case WHERE Id IN :caseIds AND Payment_Schedule__c != null WITH SYSTEM_MODE
        ]) {
            Payment_Schedule__c tranche = ticket.Payment_Schedule__r;
            Payment_Schedule__c change = new Payment_Schedule__c(Id = ticket.Payment_Schedule__c);
            Boolean changed = false;
            if (tranche.First_Reminder_Sent_Date__c == null && ticket.First_Reminder_Sent_On__c != null) {
                change.First_Reminder_Sent_Date__c = ticket.First_Reminder_Sent_On__c;
                changed = true;
            }
            if (tranche.Second_Reminder_Sent_Date__c == null && ticket.Second_Reminder_Sent_On__c != null) {
                change.Second_Reminder_Sent_Date__c = ticket.Second_Reminder_Sent_On__c;
                changed = true;
            }
            if (tranche.Final_Reminder_Sent_Date__c == null && ticket.Final_Reminder_Sent_On__c != null) {
                change.Final_Reminder_Sent_Date__c = ticket.Final_Reminder_Sent_On__c;
                changed = true;
            }
            if (tranche.Termination_Letter_Sent_Date__c == null && ticket.Notice_Served_On__c != null) {
                change.Termination_Letter_Sent_Date__c = ticket.Notice_Served_On__c;
                changed = true;
            }
            if (changed) {
                changes.add(change);
            }
        }
        if (!changes.isEmpty()) {
            Database.update(changes, false, AccessLevel.SYSTEM_MODE);
        }
    }

    // =====================================================================================
    // HELPERS
    // =====================================================================================
    private static ContentVersion generatedPdf(Id caseId, String dgpId) {
        if (Test.isRunningTest() && testPdf != null) {
            return testPdf;
        }
        if (String.isBlank(dgpId)) {
            throw new ClmException('Generate the document first.');
        }
        List<DocumentGenerationProcess> processes = [
            SELECT Id, Status, ResponseText, ReferenceObject FROM DocumentGenerationProcess
            WHERE Id = :dgpId WITH SYSTEM_MODE LIMIT 1
        ];
        if (processes.isEmpty() || processes[0].ReferenceObject != String.valueOf(caseId)) {
            throw new ClmException('That document was not generated from this ticket. Generate it again.');
        }
        String response = processes[0].ResponseText == null ? '' : processes[0].ResponseText.trim();
        if (processes[0].Status != 'Success' || !response.startsWith('068')) {
            throw new ClmException('The document has not finished generating. Wait for the preview, then try again.');
        }
        Id versionId = Id.valueOf(response);
        List<ContentVersion> versions = [
            SELECT Id, Title, VersionData FROM ContentVersion
            WHERE Id = :versionId WITH SYSTEM_MODE LIMIT 1
        ];
        if (versions.isEmpty()) {
            throw new ClmException('The generated PDF is no longer there. Generate it again.');
        }
        return versions[0];
    }

    private static AuraHandledException problem(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}