/**
 * The Next Action screen of the Deed of Transfer lane (BRD QC 21 - QC 24), and the Despatch panel on
 * the ticket.
 *
 * One screen for all five tasks, because it is one flow: the Next Action wrapper hands it the CASE,
 * and the open task tells it which step to show - CS confirming the documents, Legal confirming or
 * amending, CS revising a returned draft, Finance confirming the payment position, or CS recording
 * the signing.
 *
 * Every rule is checked again by Case_DeedOfTransfer when the task saves, so a step finished here
 * and a task closed from its Status picklist are held to exactly the same standard. What comes back
 * from a refused save is turned into the sentence worth reading.
 */
public without sharing class DeedOfTransferController {

    public class Folder {
        @AuraEnabled public Id documentId;
        @AuraEnabled public String name;
        @AuraEnabled public Integer fileCount = 0;
        @AuraEnabled public Id latestFileId;
        @AuraEnabled public String latestName;
        @AuraEnabled public String latestOn;
        @AuraEnabled public Boolean hasFile { get { return fileCount > 0; } }
    }

    public class Round {
        @AuraEnabled public Integer round;
        @AuraEnabled public String outcome;     // Confirmed | Returned for amendment | With Legal
        @AuraEnabled public String comment;
        @AuraEnabled public String draft;
        @AuraEnabled public String raisedOn;
        @AuraEnabled public String closedOn;
        @AuraEnabled public String reviewer;
    }

    public class Option {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        public Option(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    public class DotView {
        @AuraEnabled public Id caseId;
        @AuraEnabled public String caseNumber;
        @AuraEnabled public Boolean isDotLane = false;
        @AuraEnabled public String status;
        @AuraEnabled public String unitName;
        @AuraEnabled public String projectName;
        @AuraEnabled public String bookingName;
        @AuraEnabled public String customerName;
        @AuraEnabled public String customerEmail;

        @AuraEnabled public String openStep;
        @AuraEnabled public String openTaskOwner;
        @AuraEnabled public Integer openForDays;
        @AuraEnabled public Boolean openTaskIsMine = false;

        @AuraEnabled public List<Folder> folders = new List<Folder>();
        @AuraEnabled public Id draftId;
        @AuraEnabled public String draftLabel;
        @AuraEnabled public Integer round;
        @AuraEnabled public String returnedComment;
        @AuraEnabled public List<Round> rounds = new List<Round>();

        @AuraEnabled public String currencyCode;
        @AuraEnabled public Decimal saleValue;
        @AuraEnabled public Decimal amountPaid;
        @AuraEnabled public Decimal amountDue;

        @AuraEnabled public String sendStatus;
        @AuraEnabled public String sentOn;
        @AuraEnabled public String sentTo;
        @AuraEnabled public String sendProblem;
        @AuraEnabled public Boolean canRetry = false;

        @AuraEnabled public Date signingDate;
        @AuraEnabled public String deedNumber;
        @AuraEnabled public Id attestedById;
        @AuraEnabled public List<Option> lawyerOptions = new List<Option>();
    }

    // ====================================================================================
    // WHAT THE SCREEN SHOWS
    // ====================================================================================
    @AuraEnabled
    public static DotView load(String recordId) {
        Id caseId = resolveCaseId(recordId);
        if (caseId == null) {
            throw problem('This screen could not work out which ticket it belongs to.');
        }
        List<Case> found = [
            SELECT Id, CaseNumber, Type, Status, Name__c, Email__c, ContactEmail, Account.Name,
                   Unit__c, Unit__r.Unit_Name_Code__c, Unit__r.Deed_Of_Transfer_No__c,
                   Unit__r.Deed_of_Transfer_Attested_By__c, Project__r.Name, Opportunity__r.Name,
                   Opportunity__r.CurrencyIsoCode, Opportunity__r.Total_Amount_Including_Tax__c,
                   Opportunity__r.Total_Amount_Paid__c, Opportunity__r.Total_Amount_Due__c,
                   Signing_Date__c, DOT_Draft_Version__c, DOT_Send_Status__c, DOT_Sent_On__c,
                   DOT_Sent_To__c, DOT_Send_Problem__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        if (found.isEmpty()) {
            throw problem('That ticket could not be read.');
        }
        Case record = found[0];
        DotView view = new DotView();
        view.caseId        = record.Id;
        view.caseNumber    = record.CaseNumber;
        view.status        = record.Status;
        view.isDotLane     = Case_DeedOfTransfer.isDOT(record);
        view.unitName      = record.Unit__r == null ? null : record.Unit__r.Unit_Name_Code__c;
        view.projectName   = record.Project__r == null ? null : record.Project__r.Name;
        view.bookingName   = record.Opportunity__r == null ? null : record.Opportunity__r.Name;
        view.customerName  = String.isNotBlank(record.Name__c) ? record.Name__c
            : (record.Account == null ? null : record.Account.Name);
        view.customerEmail = String.isNotBlank(record.ContactEmail) ? record.ContactEmail : record.Email__c;
        Opportunity sale = record.Opportunity__r;
        if (sale == null && record.Unit__c != null) {
            // Raised on the unit without the booking picked: the unit's live sale is the one to check
            List<Opportunity> onUnit = [
                SELECT Name, CurrencyIsoCode, Total_Amount_Including_Tax__c, Total_Amount_Paid__c, Total_Amount_Due__c
                FROM Opportunity WHERE Unit__c = :record.Unit__c AND StageName != 'Cancelled'
                WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 1
            ];
            sale = onUnit.isEmpty() ? null : onUnit[0];
            view.bookingName = sale == null ? null : sale.Name;
        }
        if (sale != null) {
            view.currencyCode = sale.CurrencyIsoCode;
            view.saleValue    = sale.Total_Amount_Including_Tax__c;
            view.amountPaid   = sale.Total_Amount_Paid__c;
            view.amountDue    = sale.Total_Amount_Due__c;
        }
        fillDespatch(view, record);
        view.signingDate  = record.Signing_Date__c;
        view.deedNumber   = record.Unit__r == null ? null : record.Unit__r.Deed_Of_Transfer_No__c;
        view.attestedById = record.Unit__r == null ? null : record.Unit__r.Deed_of_Transfer_Attested_By__c;
        if (!view.isDotLane) {
            return view;
        }

        Map<Id, List<Sub_Document__c>> files = Case_DeedOfTransfer.filesOf(new Set<Id>{ record.Id });
        view.folders = foldersOf(record.Id, files.get(record.Id));
        for (Sub_Document__c file : files.get(record.Id)) {
            if (file.Id == record.DOT_Draft_Version__c) {
                view.draftId = file.Id;
                view.draftLabel = Case_DeedOfTransfer.describe(file);
            }
        }
        fillTasks(view, record.Id);
        if (view.openStep == Case_DeedOfTransfer.TASK_SIGNING) {
            for (Lawyer_Detail__c lawyer : [
                SELECT Id, Name, Name__c FROM Lawyer_Detail__c WITH SYSTEM_MODE ORDER BY Name__c NULLS LAST, Name LIMIT 200
            ]) {
                // Name is an auto number (L-0001), so the lawyer's own name leads
                String label = String.isBlank(lawyer.Name__c) ? lawyer.Name : lawyer.Name__c + ' (' + lawyer.Name + ')';
                view.lawyerOptions.add(new Option(label, lawyer.Id));
            }
        }
        return view;
    }

    private static void fillDespatch(DotView view, Case record) {
        view.sendStatus  = record.DOT_Send_Status__c;
        view.sentOn      = record.DOT_Sent_On__c == null ? null : record.DOT_Sent_On__c.format('dd/MM/yyyy HH:mm');
        view.sentTo      = record.DOT_Sent_To__c;
        view.sendProblem = record.DOT_Send_Problem__c;
        view.canRetry    = record.DOT_Send_Status__c == Case_DeedOfTransfer.SEND_FAILED
            && record.Status != Case_DeedOfTransfer.ST_CLOSED
            && new Case_DeedOfTransfer.Closer().isCs;
    }

    private static void fillTasks(DotView view, Id caseId) {
        Integer round = 0;
        Task lastReturn = null;
        for (Task t : [
            SELECT Id, Subject, Status, OwnerId, Owner.Name, CreatedDate, CompletedDateTime,
                   LastModifiedDate, Decision__c, Decision_Reason__c, Description
            FROM Task WHERE WhatId = :caseId AND Subject IN :Case_DeedOfTransfer.ALL_TASKS
            WITH SYSTEM_MODE ORDER BY CreatedDate, Id
        ]) {
            Boolean closed = Case_DeedOfTransfer.isClosed(t);
            if (t.Subject == Case_DeedOfTransfer.TASK_LEGAL) {
                round++;
                Round r = new Round();
                r.round = round;
                r.reviewer = t.Owner == null ? null : t.Owner.Name;
                r.raisedOn = t.CreatedDate.format('dd/MM/yyyy HH:mm');
                Datetime closedAt = t.CompletedDateTime != null ? t.CompletedDateTime : t.LastModifiedDate;
                r.closedOn = closed ? closedAt.format('dd/MM/yyyy HH:mm') : null;
                r.outcome = !closed ? 'With Legal'
                    : (t.Decision__c == Case_DeedOfTransfer.DECISION_CONFIRM ? 'Confirmed' : 'Returned for amendment');
                r.comment = t.Decision_Reason__c;
                r.draft = t.Description == null ? null
                    : t.Description.substringBetween('Draft under review: ', '\n');
                view.rounds.add(r);
                if (closed && t.Decision__c == Case_DeedOfTransfer.DECISION_AMEND) {
                    lastReturn = t;
                }
            }
            if (!closed && view.openStep == null) {
                view.openStep = t.Subject;
                view.openTaskOwner = t.Owner == null ? null : t.Owner.Name;
                view.openTaskIsMine = t.OwnerId == UserInfo.getUserId();
                view.openForDays = t.CreatedDate.date().daysBetween(Date.today());
            }
        }
        view.round = round;
        view.returnedComment = lastReturn == null ? null : lastReturn.Decision_Reason__c;
    }

    /** The ticket's folders with what is in each, so the screen can show what is still missing. */
    private static List<Folder> foldersOf(Id caseId, List<Sub_Document__c> files) {
        List<Folder> folders = new List<Folder>();
        Map<String, Folder> byName = new Map<String, Folder>();
        for (Document__c doc : [
            SELECT Id, Name FROM Document__c WHERE Case__c = :caseId WITH SYSTEM_MODE ORDER BY CreatedDate, Name
        ]) {
            Folder folder = new Folder();
            folder.documentId = doc.Id;
            folder.name = doc.Name;
            folders.add(folder);
            byName.put(doc.Name, folder);
        }
        for (Sub_Document__c file : files == null ? new List<Sub_Document__c>() : files) {
            Folder folder = file.Document__r == null ? null : byName.get(file.Document__r.Name);
            if (folder == null) {
                continue;
            }
            if (folder.fileCount == 0) {   // files come newest first
                folder.latestFileId = file.Id;
                folder.latestName = file.Name;
                folder.latestOn = file.CreatedDate.format('dd/MM/yyyy HH:mm');
            }
            folder.fileCount++;
        }
        return folders;
    }

    @AuraEnabled
    public static List<Folder> refreshFolders(String recordId) {
        Id caseId = resolveCaseId(recordId);
        return foldersOf(caseId, Case_DeedOfTransfer.filesOf(new Set<Id>{ caseId }).get(caseId));
    }

    /** An address that opens a file of this ticket in the browser (SharePoint's own viewer). */
    @AuraEnabled
    public static String getFileLink(String recordId, String fileId) {
        Id caseId = resolveCaseId(recordId);
        List<Sub_Document__c> files = [
            SELECT Id, Item_Id__c FROM Sub_Document__c
            WHERE Id = :fileId AND Document__r.Case__c = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        if (files.isEmpty()) {
            throw problem('That file is not on this ticket.');
        }
        String address = SharePointLinks.viewUrlFor(files[0]);
        if (String.isBlank(address)) {
            throw problem('SharePoint did not return a link for that file. Try again in a moment.');
        }
        return address;
    }

    // ====================================================================================
    // THE STEPS
    // ====================================================================================
    /** QC 21.5: CS confirms both documents are on file. */
    @AuraEnabled
    public static Id completeDocuments(String recordId) {
        return closeOpenTask(recordId, Case_DeedOfTransfer.TASK_DOCUMENTS, null, null, null);
    }

    /** QC 22.3 / 22.4: Legal's two routes. */
    @AuraEnabled
    public static Id legalDecision(String recordId, String route, String comment) {
        if (route == 'amend') {
            if (String.isBlank(comment)) {
                throw problem('Write what has to change. Customer Service has nothing to act on without it.');
            }
            return closeOpenTask(recordId, Case_DeedOfTransfer.TASK_LEGAL,
                Case_DeedOfTransfer.DECISION_AMEND, comment.trim(), null);
        }
        if (route == 'confirm') {
            return closeOpenTask(recordId, Case_DeedOfTransfer.TASK_LEGAL,
                Case_DeedOfTransfer.DECISION_CONFIRM, String.isBlank(comment) ? null : comment.trim(), null);
        }
        throw problem('Choose Confirm & send, or Return for amendment.');
    }

    /** QC 22.4: CS sends the revised draft back to Legal. */
    @AuraEnabled
    public static Id resubmitDraft(String recordId, String note) {
        return closeOpenTask(recordId, Case_DeedOfTransfer.TASK_REVISE, null, null, note);
    }

    /** QC 23.5: Finance confirms nothing is outstanding. */
    @AuraEnabled
    public static Id confirmPayment(String recordId, Boolean nothingOutstanding, String remarks) {
        if (nothingOutstanding != true) {
            throw problem('Tick the confirmation that nothing is outstanding. Where a balance is '
                + 'outstanding, tell Customer Service and leave this task open.');
        }
        return closeOpenTask(recordId, Case_DeedOfTransfer.TASK_PAYMENT, null, null,
            'Confirmed: nothing is outstanding on the unit.'
                + (String.isBlank(remarks) ? '' : '\n' + remarks.trim()));
    }

    /** QC 24.3: CS records the signing; the ticket closes with the task. */
    @AuraEnabled
    public static Id recordSigning(String recordId, String signingDate, String deedNumber, String attestedById) {
        Id caseId = resolveCaseId(recordId);
        Savepoint before = Database.setSavepoint();
        try {
            Case ticket = [SELECT Id, Unit__c FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1];
            Database.update(new Case(Id = caseId, Signing_Date__c = asDate(signingDate)), AccessLevel.SYSTEM_MODE);
            if (ticket.Unit__c != null && (String.isNotBlank(deedNumber) || String.isNotBlank(attestedById))) {
                Unit__c unit = new Unit__c(Id = ticket.Unit__c);
                if (String.isNotBlank(deedNumber)) {
                    unit.Deed_Of_Transfer_No__c = deedNumber.trim();
                }
                if (String.isNotBlank(attestedById)) {
                    unit.Deed_of_Transfer_Attested_By__c = attestedById;
                }
                Database.update(unit, AccessLevel.SYSTEM_MODE);
            }
            closeTask(caseId, Case_DeedOfTransfer.TASK_SIGNING, null, null, null);
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    // ====================================================================================
    // DESPATCH (QC 23.7)
    // ====================================================================================
    @AuraEnabled
    public static DotView getDespatch(String recordId) {
        Id caseId = resolveCaseId(recordId);
        List<Case> found = [
            SELECT Id, CaseNumber, Type, Status, DOT_Send_Status__c, DOT_Sent_On__c, DOT_Sent_To__c,
                   DOT_Send_Problem__c, DOT_Draft_Version__c, DOT_Draft_Version__r.Name,
                   DOT_Draft_Version__r.CreatedDate, DOT_Draft_Version__r.CreatedBy.Name
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        DotView view = new DotView();
        if (found.isEmpty()) {
            return view;
        }
        view.caseId = found[0].Id;
        view.caseNumber = found[0].CaseNumber;
        view.status = found[0].Status;
        view.isDotLane = Case_DeedOfTransfer.isDOT(found[0]);
        view.draftId = found[0].DOT_Draft_Version__c;
        view.draftLabel = found[0].DOT_Draft_Version__c == null ? null
            : Case_DeedOfTransfer.describe(found[0].DOT_Draft_Version__r);
        fillDespatch(view, found[0]);
        return view;
    }

    /** Sends the confirmed deed again after a failure. Only Customer Service may. */
    @AuraEnabled
    public static DotView retrySend(String recordId) {
        Id caseId = resolveCaseId(recordId);
        Case ticket = [
            SELECT Id, Type, Status, DOT_Send_Status__c FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        if (!Case_DeedOfTransfer.isDOT(ticket)) {
            throw problem('This is not a Deed of Transfer ticket.');
        }
        if (ticket.DOT_Send_Status__c != Case_DeedOfTransfer.SEND_FAILED) {
            throw problem('Only a failed send can be retried. This deed\'s send status is '
                + (ticket.DOT_Send_Status__c == null ? 'not sent' : ticket.DOT_Send_Status__c) + '.');
        }
        if (!new Case_DeedOfTransfer.Closer().isCs) {
            throw problem('Only Customer Service can retry the send.');
        }
        DeedOfTransferSender.Outcome result = DeedOfTransferSender.sendNow(caseId);
        DotView view = getDespatch(caseId);
        if (!result.sent) {
            throw problem('It did not go this time either: ' + result.problem);
        }
        return view;
    }

    // ====================================================================================
    // SHARED
    // ====================================================================================
    private static Id closeOpenTask(String recordId, String subject, String decision, String reason, String note) {
        Id caseId = resolveCaseId(recordId);
        Savepoint before = Database.setSavepoint();
        try {
            closeTask(caseId, subject, decision, reason, note);
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    /**
     * Closes the open task of that step. Updating it - rather than inserting a closed one - is what
     * makes Case_DeedOfTransfer check the step and raise the next one.
     */
    private static void closeTask(Id caseId, String subject, String decision, String reason, String note) {
        List<Task> open = [
            SELECT Id, Status, Description FROM Task
            WHERE WhatId = :caseId AND Subject = :subject AND Status != 'Completed' AND Status != 'Closed'
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC, Id DESC LIMIT 1
        ];
        if (open.isEmpty()) {
            throw problem('There is no open "' + subject + '" task on this ticket. It may already have '
                + 'been completed - refresh the ticket to see where it has got to.');
        }
        Task t = open[0];
        t.Status = 'Completed';
        if (decision != null) {
            t.Decision__c = decision;
            t.Decision_Reason__c = reason;
        }
        if (String.isNotBlank(note)) {
            t.Description = (String.isBlank(t.Description) ? '' : t.Description)
                + '\n\n--- Completed ' + System.now().format('dd/MM/yyyy HH:mm') + ' by '
                + UserInfo.getName() + ' ---\n' + note.trim();
        }
        Database.update(t, AccessLevel.SYSTEM_MODE);
    }

    public static Id resolveCaseId(String recordId) {
        if (String.isBlank(recordId)) {
            return null;
        }
        Id given = (Id) recordId;
        if (given.getSObjectType() == Task.SObjectType) {
            List<Task> tasks = [SELECT WhatId FROM Task WHERE Id = :given WITH SYSTEM_MODE LIMIT 1];
            return tasks.isEmpty() ? null : tasks[0].WhatId;
        }
        return given;
    }

    private static Date asDate(String given) {
        if (String.isBlank(given)) {
            return null;
        }
        try {
            return Date.valueOf(given.trim().left(10));
        } catch (Exception notADate) {
            throw problem('"' + given + '" is not a date this screen can read.');
        }
    }

    /** The sentence a validation put on the record, without the machinery around it. */
    private static String plainly(Exception thrown) {
        String message = thrown.getMessage();
        if (String.isBlank(message)) {
            return 'That step could not be completed.';
        }
        if (message.contains('FIELD_CUSTOM_VALIDATION_EXCEPTION,')) {
            message = message.substringAfter('FIELD_CUSTOM_VALIDATION_EXCEPTION,');
        } else if (message.contains('first error:')) {
            message = message.substringAfter('first error:');
        }
        message = message.trim();
        if (message.endsWith(': []')) {
            message = message.removeEnd(': []').trim();
        }
        return message;
    }

    private static AuraHandledException problem(String message) {
        AuraHandledException toThrow = new AuraHandledException(message);
        toThrow.setMessage(message);
        return toThrow;
    }
}