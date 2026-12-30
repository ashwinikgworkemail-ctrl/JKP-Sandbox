public with sharing class DocGenDelivery {

    // Which documents go where
    public static final Set<String> OPP_SEND_KEYS = new Set<String>{
        'Tranche_Calling_Letter', 'Call_For_Offers', 'Sale_And_Purchase_Agreement', 'Cost_Sheet_Letter',
        'Vacant_Possession_Letter'     // generated from a QC Request; saved under its opportunity's Property Documents
    };
    public static final Set<String> CASE_SEND_KEYS = new Set<String>{
        'Tranche_Call_1_Reminder', 'Deed_Of_Transfer', 'Deed_Of_Cancellation', 'Deed_Of_Assignment', 'Addendum_To_SPA',
        'Notice_Of_Termination', 'Termination_Letter'          // upload + email
    };
    // Upload to SharePoint only, no email
    public static final Set<String> CASE_AUTO_KEYS = new Set<String>{
        'Tranche_Call_2_Reminder', 'Tranche_Call_Final_Reminder'
    };

        // Account documents -> the account's "Referral Documents" folder
    public static final Set<String> ACCOUNT_KEYS = new Set<String>{
        'Referral_Agreement_Individual', 'Referral_Agreement_Company'
    };

    // SAP_Receipt__c documents -> the booking's "Receipt Acknowledgement" folder, emailed to the receipt's customer
    public static final Set<String> RECEIPT_KEYS = new Set<String>{ 'Payment_Acknowledgement' };
    private static final String RECEIPT_FOLDER = 'Receipt Acknowledgement';

    private static final Integer MAX_UPLOAD_ATTEMPTS = 10;

    // =====================================================================
    // Send to customer (called by DocGenController.sendToCustomer)
    // =====================================================================
    public static void sendToCustomer(Id recordId, String configKey, String dgpId, String interestSelectionJson) {
        if (CASE_AUTO_KEYS.contains(configKey) || (!OPP_SEND_KEYS.contains(configKey) && !CASE_SEND_KEYS.contains(configKey) && !ACCOUNT_KEYS.contains(configKey))) {
            throw new AuraHandledException('It is not configured yet.');
        }
        try {
            if (ACCOUNT_KEYS.contains(configKey)) {
                sendReferralAgreement(recordId, dgpId, configKey);
                return;
            }
            Id oppId = DocGenController.resolveOpportunityId(recordId);
            Opportunity opp = DocGenController.getOpportunity(oppId);
            if (String.isBlank(opp.Account.Email__c)) {
                throw new DocGenController.DocGenException('The customer has no email address.');
            }
            ContentVersion pdf = saveToSharePoint(recordId, oppId, dgpId, configKey);
            sendDocumentEmail(configKey, opp, pdf.Title + '.pdf', pdf.VersionData);
            if (configKey == 'Cost_Sheet_Letter') {
                saveCostSheetRefNo(recordId, dgpId);   // after the email, so a failed email does not burn the number
            }
            if (configKey == 'Call_For_Offers') {
                markOfferLetterSent(oppId);            // SW 11.2 / 11.5: the offer letter has gone to the customer
            }
            if (configKey == 'Tranche_Calling_Letter') {
                updateSendInterest(oppId, interestSelectionJson);
            }
            if (configKey == 'Tranche_Call_1_Reminder') {
                updateFirstReminder(oppId, interestSelectionJson);
            }
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            AuraHandledException ex = new AuraHandledException(e.getMessage());
            ex.setMessage(e.getMessage());
            throw ex;
        }
    }

        // =====================================================================
    // Referral Agreement (Account)
    // =====================================================================
    private static void sendReferralAgreement(Id accountId, String dgpId, String key) {
        Account acc = [SELECT Id, Name, Email__c FROM Account WHERE Id = :accountId LIMIT 1];
        if (String.isBlank(acc.Email__c)) {
            throw new DocGenController.DocGenException('The customer has no email address.');
        }
        ContentVersion pdf = saveToSharePoint(accountId, null, dgpId, key);

        // Project and company as printed on the document, from its payload file
        DocumentGenerationProcess dgp = [SELECT TokenDataContentDocumentId FROM DocumentGenerationProcess WHERE Id = :dgpId LIMIT 1];
        ContentVersion tokenFile = [SELECT VersionData FROM ContentVersion WHERE ContentDocumentId = :dgp.TokenDataContentDocumentId AND IsLatest = true LIMIT 1];
        Map<String, Object> payload = (Map<String, Object>) JSON.deserializeUntyped(tokenFile.VersionData.toString());
        String project = DocGenController.nvl((String) payload.get('ProjectName'));
        String company = DocGenController.nvl((String) payload.get('CompanyName'));

        String fileName = pdf.Title + '.pdf';
        sendAndLog(buildEmail(contentFor(key, project), project, '', '', project, company,
            acc.Name, acc.Email__c, fileName, pdf.VersionData), acc.Id, fileName);
    }

    // Create Contract: upload only. No email, nothing deleted.
    public static void uploadReferralAgreement(Id accountId, String dgpId, String key) {
        if (!ACCOUNT_KEYS.contains(key)) {
            throw new DocGenController.DocGenException('This is not a referral agreement.');
        }
        saveToSharePoint(accountId, null, dgpId, key);
    }
    //In case of tranche calling letter ---------------------------
        private static void updateSendInterest(  Id oppId,String interestSelectionJson) {
            if (String.isBlank(interestSelectionJson)) {
                return;
                }

                Map<String, Object> interestSelection =
                    (Map<String, Object>) JSON.deserializeUntyped(
                        interestSelectionJson
                    );

                if (interestSelection.isEmpty()) {
                    return;
                }

                Set<Id> scheduleIds = new Set<Id>();

                for (String scheduleId : interestSelection.keySet()) {
                    scheduleIds.add((Id) scheduleId);
                }

                List<Payment_Schedule__c> schedules = [
                    SELECT Id,
                        Opportunity__c,
                        Send_Interest__c,
                        Demand_Letter_Sent__c,
                        Demand_Letter_Sent_Date__c
                    FROM Payment_Schedule__c
                    WHERE Id IN :scheduleIds
                    AND Opportunity__c = :oppId  WITH SYSTEM_MODE
                ];

                for (Payment_Schedule__c ps : schedules) {
                    Object selectedValue = interestSelection.get(
                        String.valueOf(ps.Id)
                    );

                    ps.Send_Interest__c = selectedValue == true;
                    ps.Demand_Letter_Sent__c = true;
                    ps.Demand_Letter_Sent_Date__c = Date.today();
                }

                    if (!schedules.isEmpty()) {
                    update as system schedules;
                }
            }

            private static void updateFirstReminder(Id oppId, String interestSelectionJson) {
            if (String.isBlank(interestSelectionJson)) { return; }
            Map<String, Object> selection = (Map<String, Object>) JSON.deserializeUntyped(interestSelectionJson);
            Set<Id> scheduleIds = new Set<Id>();
            for (String scheduleId : selection.keySet()) { scheduleIds.add((Id) scheduleId); }

            List<Payment_Schedule__c> schedules = [
            SELECT Id FROM Payment_Schedule__c
            WHERE Id IN :scheduleIds AND Opportunity__c = :oppId
            WITH SYSTEM_MODE
            ];
            for (Payment_Schedule__c ps : schedules) {
            ps.Send_Interest_For_First_Reminder__c = selection.get(String.valueOf(ps.Id)) == true;
            ps.First_Reminder_Sent_Date__c = Date.today();
            }
            if (!schedules.isEmpty()) { update as system schedules; }
            }

    // =====================================================================
    // Bulk delivery (called by DocGenBulk): SharePoint upload -> email -> delete from Salesforce.
    // Order matters: every callout runs before the first DML.
    // =====================================================================
    public class Delivery {
        Id recordId;
        String dgpId;
        String key;
        String interestSelectionJson;
        public String outcome;

        public Delivery(Id recordId, String dgpId, String key, String interestSelectionJson) {
            this.recordId = recordId;
            this.dgpId = dgpId;
            this.key = key;
            this.interestSelectionJson = interestSelectionJson;
        }
    }

    // Working data for one document
    private class Work {
        Delivery request;
        DocumentGenerationProcess dgp;
        ContentVersion pdf;
        Opportunity opp;          // opportunity and case documents
        Account acc;              // referral agreements
        Account customer;         // receipt acknowledgements
        Id caseId;                // case documents
        Id documentId;            // Document__c that receives the Sub_Document__c
        String folderId;
        String itemId;
        String storedName;
        Messaging.SingleEmailMessage mail;
    }

    public static void deliverBulk(List<Delivery> requests) {
        List<Work> items = loadDocuments(requests);
        items = loadCustomers(items);
        items = loadFolders(items);
        items = buildEmails(items);
        items = uploadFiles(items);       // callouts
        items = saveSubDocuments(items);  // first DML
        items = sendEmails(items);
        items = updateRecords(items);
        deleteFiles(items);
    }

    private static void fail(Work w, String message) {
        w.request.outcome = 'FAILED: ' + message;
    }

    // Access check, key check, generation record and PDF
    private static List<Work> loadDocuments(List<Delivery> requests) {
        Set<Id> recordIds = new Set<Id>();
        Set<String> dgpIds = new Set<String>();
        for (Delivery d : requests) {
            recordIds.add(d.recordId);
            dgpIds.add(d.dgpId);
        }
        Set<Id> readable = new Set<Id>();
        for (UserRecordAccess a : [
            SELECT RecordId, HasReadAccess FROM UserRecordAccess
            WHERE UserId = :UserInfo.getUserId() AND RecordId IN :recordIds
        ]) {
            if (a.HasReadAccess) { readable.add(a.RecordId); }
        }
        Map<Id, DocumentGenerationProcess> dgps = new Map<Id, DocumentGenerationProcess>([
            SELECT Id, Status, ResponseText, ReferenceObject, TokenDataContentDocumentId
            FROM DocumentGenerationProcess WHERE Id IN :dgpIds
        ]);

        List<Work> found = new List<Work>();
        Set<Id> versionIds = new Set<Id>();
        for (Delivery d : requests) {
            Work w = new Work();
            w.request = d;
            w.dgp = dgps.get((Id) d.dgpId);
            if (!readable.contains(d.recordId)) {
                fail(w, 'You do not have access to this record.');
            } else if (!OPP_SEND_KEYS.contains(d.key) && !CASE_SEND_KEYS.contains(d.key)
                    && !CASE_AUTO_KEYS.contains(d.key) && !ACCOUNT_KEYS.contains(d.key)
                    && !RECEIPT_KEYS.contains(d.key)) {
                fail(w, 'It is not configured yet.');
            } else if (w.dgp == null || w.dgp.ReferenceObject != String.valueOf(d.recordId) || w.dgp.Status != 'Success'
                    || String.isBlank(w.dgp.ResponseText) || !w.dgp.ResponseText.trim().startsWith('068')) {
                fail(w, 'The generated document was not found. Generate it again.');
            } else {
                versionIds.add((Id) w.dgp.ResponseText.trim());
                found.add(w);
            }
        }

        Map<Id, ContentVersion> pdfs = new Map<Id, ContentVersion>([
            SELECT Id, ContentDocumentId, Title, VersionData FROM ContentVersion WHERE Id IN :versionIds
        ]);
        List<Work> ok = new List<Work>();
        for (Work w : found) {
            w.pdf = pdfs.get((Id) w.dgp.ResponseText.trim());
            if (w.pdf == null) {
                fail(w, 'The generated PDF file could not be found.');
            } else {
                ok.add(w);
            }
        }
        return ok;
    }

    // Opportunity or account, and the email address
    private static List<Work> loadCustomers(List<Work> items) {
        Set<Id> accountIds = new Set<Id>();
        Set<Id> receiptIds = new Set<Id>();
        for (Work w : items) {
            if (ACCOUNT_KEYS.contains(w.request.key)) { accountIds.add(w.request.recordId); }
            if (RECEIPT_KEYS.contains(w.request.key)) { receiptIds.add(w.request.recordId); }
        }
        Map<Id, SAP_Receipt__c> receipts = new Map<Id, SAP_Receipt__c>([
            SELECT Id, Opportunity__c, Customer__r.Name, Customer__r.Email__c
            FROM SAP_Receipt__c WHERE Id IN :receiptIds WITH SYSTEM_MODE
        ]);
        Map<Id, Account> accounts = new Map<Id, Account>([SELECT Id, Name, Email__c FROM Account WHERE Id IN :accountIds]);
        Map<Id, Opportunity> opps = new Map<Id, Opportunity>();

        List<Work> ok = new List<Work>();
        for (Work w : items) {
            try {
                String email;
                if (ACCOUNT_KEYS.contains(w.request.key)) {
                    w.acc = accounts.get(w.request.recordId);
                    email = w.acc == null ? null : w.acc.Email__c;
                } else if (RECEIPT_KEYS.contains(w.request.key)) {
                    SAP_Receipt__c receipt = receipts.get(w.request.recordId);
                    if (!opps.containsKey(receipt.Opportunity__c)) {
                        opps.put(receipt.Opportunity__c, DocGenController.getOpportunity(receipt.Opportunity__c));
                    }
                    w.opp = opps.get(receipt.Opportunity__c);
                    w.customer = receipt.Customer__r;
                    email = w.customer?.Email__c;
                } else {
                    Id oppId = DocGenController.resolveOpportunityId(w.request.recordId);
                    if (!opps.containsKey(oppId)) {
                        opps.put(oppId, DocGenController.getOpportunity(oppId));
                    }
                    w.opp = opps.get(oppId);
                    email = w.opp.Account.Email__c;
                    if (CASE_SEND_KEYS.contains(w.request.key) || CASE_AUTO_KEYS.contains(w.request.key)) {
                        w.caseId = resolveCaseId(w.request.recordId, w.request.key);
                    }
                }
                if (String.isBlank(email)) {
                    fail(w, 'The customer has no email address.');
                } else {
                    ok.add(w);
                }
            } catch (Exception e) {
                fail(w, e.getMessage());
            }
        }
        return ok;
    }

    // SharePoint folder for every document, with one query per folder type
    private static List<Work> loadFolders(List<Work> items) {
        Set<Id> oppIds = new Set<Id>();
        Set<Id> caseIds = new Set<Id>();
        Set<Id> accountIds = new Set<Id>();
        for (Work w : items) {
            if (w.caseId != null) {
                caseIds.add(w.caseId);
            } else if (w.acc != null) {
                accountIds.add(w.acc.Id);
            } else {
                oppIds.add(w.opp.Id);
            }
        }

        Map<Id, Case> cases = new Map<Id, Case>([SELECT Id, Document_Id__c FROM Case WHERE Id IN :caseIds]);
        Map<Id, Document__c> caseDocs = new Map<Id, Document__c>();
        for (Document__c doc : [
            SELECT Id, Case__c FROM Document__c
            WHERE Case__c IN :caseIds AND Name = 'Case Documents' WITH SYSTEM_MODE
        ]) {
            caseDocs.put(doc.Case__c, doc);
        }
        Map<Id, Document__c> oppFolders = new Map<Id, Document__c>();
        for (Document__c doc : [
            SELECT Id, Document_Id__c, Opportunity__c FROM Document__c
            WHERE Opportunity__c IN :oppIds AND Name = 'Property Documents' AND Document_Id__c != null WITH SYSTEM_MODE
        ]) {
            oppFolders.put(doc.Opportunity__c, doc);
        }
        Map<Id, Document__c> accountFolders = new Map<Id, Document__c>();
        for (Document__c doc : [
            SELECT Id, Document_Id__c, Account__c FROM Document__c
            WHERE Account__c IN :accountIds AND Name = 'Referral Documents' AND Document_Id__c != null WITH SYSTEM_MODE
        ]) {
            accountFolders.put(doc.Account__c, doc);
        }

        Map<Id, Document__c> receiptFolders = new Map<Id, Document__c>();
        for (Document__c doc : [
            SELECT Id, Document_Id__c, Opportunity__c FROM Document__c
            WHERE Opportunity__c IN :oppIds AND Name = :RECEIPT_FOLDER AND Document_Id__c != null WITH SYSTEM_MODE
        ]) {
            receiptFolders.put(doc.Opportunity__c, doc);
        }

        List<Work> ok = new List<Work>();
        for (Work w : items) {
            if (w.caseId != null) {
                Case c = cases.get(w.caseId);
                if (c == null || String.isBlank(c.Document_Id__c)) {
                    fail(w, 'The case folder is not ready in SharePoint yet. Try again in a minute.');
                    continue;
                }
                w.folderId = c.Document_Id__c;
                w.documentId = caseDocs.get(w.caseId)?.Id;   // created later if missing
            } else {
                Boolean isReceipt = RECEIPT_KEYS.contains(w.request.key);
                Document__c folder = w.acc != null ? accountFolders.get(w.acc.Id)
                    : (isReceipt ? receiptFolders.get(w.opp.Id) : oppFolders.get(w.opp.Id));
                if (folder == null) {
                    fail(w, w.acc != null ? 'The Referral Documents folder was not found for this account.'
                        : 'The ' + (isReceipt ? RECEIPT_FOLDER : 'Property Documents') + ' folder was not found for this booking.');
                    continue;
                }
                w.folderId = folder.Document_Id__c;
                w.documentId = folder.Id;
            }
            ok.add(w);
        }
        return ok;
    }

    // Built before the upload, so a missing template stops the document before anything is stored
    private static List<Work> buildEmails(List<Work> items) {
        Set<Id> payloadIds = new Set<Id>();
        for (Work w : items) {
            if (w.acc != null) { payloadIds.add(w.dgp.TokenDataContentDocumentId); }
        }
        Map<Id, ContentVersion> payloads = new Map<Id, ContentVersion>();
        for (ContentVersion cv : [
            SELECT ContentDocumentId, VersionData FROM ContentVersion
            WHERE ContentDocumentId IN :payloadIds AND IsLatest = true
        ]) {
            payloads.put(cv.ContentDocumentId, cv);
        }

        List<Work> ok = new List<Work>();
        for (Work w : items) {
            try {
                String fileName = w.pdf.Title + '.pdf';
                if (w.acc != null) {
                    // Project and company as printed on the document, from its payload file
                    Map<String, Object> payload = (Map<String, Object>) JSON.deserializeUntyped(
                        payloads.get(w.dgp.TokenDataContentDocumentId).VersionData.toString());
                    String project = DocGenController.nvl((String) payload.get('ProjectName'));
                    String company = DocGenController.nvl((String) payload.get('CompanyName'));
                    w.mail = buildEmail(contentFor(w.request.key, project), project, '', '', project, company,
                        w.acc.Name, w.acc.Email__c, fileName, w.pdf.VersionData);
                } else if (w.customer != null) {
                    w.mail = buildDocumentEmail(w.request.key, w.opp, fileName, w.pdf.VersionData,
                        w.customer.Name, w.customer.Email__c);
                } else {
                    w.mail = buildDocumentEmail(w.request.key, w.opp, fileName, w.pdf.VersionData);
                }
                ok.add(w);
            } catch (Exception e) {
                fail(w, e.getMessage());
            }
        }
        return ok;
    }

    // Callouts only. No DML in this loop.
    private static List<Work> uploadFiles(List<Work> items) {
        List<Work> ok = new List<Work>();
        for (Work w : items) {
            try {
                w.itemId = SharePointDocumentManagerController.uploadBase64(
                    w.folderId, w.pdf.Title + '.pdf', EncodingUtil.base64Encode(w.pdf.VersionData), true);
                SharePointDocumentManagerController.UploadResult stored =
                    SharePointDocumentManagerController.linkFile(w.folderId, w.itemId);
                w.storedName = stored.storedName;
                ok.add(w);
            } catch (Exception e) {
                fail(w, 'SharePoint upload: ' + e.getMessage());
            }
        }
        return ok;
    }

    private static List<Work> saveSubDocuments(List<Work> items) {
        // One "Case Documents" record per case that does not have one yet
        Map<Id, Document__c> newDocs = new Map<Id, Document__c>();
        for (Work w : items) {
            if (w.documentId == null) {
                newDocs.put(w.caseId, new Document__c(Name = 'Case Documents', Case__c = w.caseId, Document_Id__c = w.folderId));
            }
        }
        Database.insert(newDocs.values(), false, AccessLevel.SYSTEM_MODE);

        List<Work> pending = new List<Work>();
        List<Sub_Document__c> subs = new List<Sub_Document__c>();
        for (Work w : items) {
            if (w.documentId == null) { w.documentId = newDocs.get(w.caseId).Id; }
            if (w.documentId == null) {
                fail(w, 'The Case Documents record could not be created.');
                continue;
            }
            String name = String.isNotBlank(w.storedName) ? w.storedName : w.pdf.Title + '.pdf';
            subs.add(new Sub_Document__c(Name = name.left(80), Document__c = w.documentId, Item_Id__c = w.itemId));
            pending.add(w);
        }

        List<Database.SaveResult> saved = Database.insert(subs, false, AccessLevel.SYSTEM_MODE);
        List<Work> ok = new List<Work>();
        for (Integer i = 0; i < saved.size(); i++) {
            if (saved[i].isSuccess()) {
                ok.add(pending[i]);
            } else {
                fail(pending[i], 'Uploaded, but not recorded in Salesforce: ' + saved[i].getErrors()[0].getMessage());
            }
        }
        return ok;
    }

    // All emails in one sendEmail call. Only accepted ones continue, so failed ones keep their files.
    private static List<Work> sendEmails(List<Work> items) {
        List<Work> sent = new List<Work>();
        if (items.isEmpty()) { return sent; }

        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        for (Work w : items) { mails.add(w.mail); }

        List<Messaging.SendEmailResult> results;
        try {
            results = Messaging.sendEmail(mails, false);
        } catch (Exception e) {
            for (Work w : items) { fail(w, 'The email could not be sent: ' + e.getMessage()); }
            return sent;
        }

        List<EmailMessage> logs = new List<EmailMessage>();
        for (Integer i = 0; i < results.size(); i++) {
            Work w = items[i];
            if (!results[i].isSuccess()) {
                fail(w, 'The email could not be sent: ' + results[i].getErrors()[0].getMessage());
                continue;
            }
            w.request.outcome = 'SENT';
            sent.add(w);
            Messaging.SingleEmailMessage m = w.mail;
            logs.add(emailLog(w.acc != null ? w.acc.Id : w.opp.Id, m.getToAddresses()[0], defaultSender().DisplayName,
                m.getSubject(), m.getHtmlBody(), m.getPlainTextBody(), w.pdf.Title + '.pdf'));
        }
        // A failed log must not undo a sent email
        for (Database.SaveResult r : Database.insert(logs, false, AccessLevel.SYSTEM_MODE)) {
            if (!r.isSuccess()) {
                System.debug(LoggingLevel.ERROR, 'A sent email could not be logged: ' + r.getErrors()[0].getMessage());
            }
        }
        return sent;
    }

    // Same after-send updates as the single send. A document whose update fails keeps its files.
    private static List<Work> updateRecords(List<Work> items) {
        Map<Id, Opportunity> offers = new Map<Id, Opportunity>();
        Map<String, Object> interest = new Map<String, Object>();
        Map<String, Id> oppBySchedule = new Map<String, Id>();
        Map<String, String> errors = new Map<String, String>();   // by dgpId
        List<Work> offerItems = new List<Work>();
        List<Work> trancheItems = new List<Work>();

        for (Work w : items) {
            try {
                if (w.request.key == 'Cost_Sheet_Letter') {
                    saveCostSheetRefNo(w.request.recordId, w.request.dgpId);   // only one cost sheet per batch
                } else if (w.request.key == 'Call_For_Offers') {
                    offers.put(w.opp.Id, new Opportunity(Id = w.opp.Id, Offer_Letter_Sent__c = true,
                        Offer_Letter_Sent_Date__c = Date.today()));
                    offerItems.add(w);
                } else if (w.request.key == 'Tranche_Calling_Letter' && String.isNotBlank(w.request.interestSelectionJson)) {
                    Map<String, Object> selection =
                        (Map<String, Object>) JSON.deserializeUntyped(w.request.interestSelectionJson);
                    for (String scheduleId : selection.keySet()) {
                        interest.put(scheduleId, selection.get(scheduleId));
                        oppBySchedule.put(scheduleId, w.opp.Id);
                    }
                    trancheItems.add(w);
                } else if (w.request.key == 'Tranche_Call_1_Reminder') {
                    updateFirstReminder(w.opp.Id, w.request.interestSelectionJson);
                }
            } catch (Exception e) {
                errors.put(w.request.dgpId, e.getMessage());
            }
        }

        try {
            Database.update(offers.values(), AccessLevel.SYSTEM_MODE);
        } catch (Exception e) {
            for (Work w : offerItems) { errors.put(w.request.dgpId, e.getMessage()); }
        }

        try {
            List<Payment_Schedule__c> schedules = new List<Payment_Schedule__c>();
            for (Payment_Schedule__c ps : [
                SELECT Id, Opportunity__c FROM Payment_Schedule__c WHERE Id IN :interest.keySet() WITH SYSTEM_MODE
            ]) {
                if (ps.Opportunity__c != oppBySchedule.get(String.valueOf(ps.Id))) { continue; }
                ps.Send_Interest__c = interest.get(String.valueOf(ps.Id)) == true;
                ps.Demand_Letter_Sent__c = true;
                ps.Demand_Letter_Sent_Date__c = Date.today();
                schedules.add(ps);
            }
            update as system schedules;
        } catch (Exception e) {
            for (Work w : trancheItems) { errors.put(w.request.dgpId, e.getMessage()); }
        }

        List<Work> ok = new List<Work>();
        for (Work w : items) {
            if (errors.containsKey(w.request.dgpId)) {
                w.request.outcome = 'SENT, but the record was not updated (files kept): ' + errors.get(w.request.dgpId);
            } else {
                ok.add(w);
            }
        }
        return ok;
    }

    // PDF + payload file of every sent document, in one delete
    private static void deleteFiles(List<Work> items) {
        Set<Id> documentIds = new Set<Id>();
        for (Work w : items) {
            documentIds.add(w.pdf.ContentDocumentId);
            if (w.dgp.TokenDataContentDocumentId != null) { documentIds.add(w.dgp.TokenDataContentDocumentId); }
        }
        if (documentIds.isEmpty()) { return; }

        Set<Id> notDeleted = new FileCleaner().remove(documentIds);
        for (Work w : items) {
            if (notDeleted.contains(w.pdf.ContentDocumentId) || notDeleted.contains(w.dgp.TokenDataContentDocumentId)) {
                w.request.outcome = 'SENT, but the files could not be deleted';
            }
        }
    }

    // Without sharing, like DocGenController.deleteGeneratedFiles. Access to each record is checked in loadDocuments.
    private without sharing class FileCleaner {
        Set<Id> remove(Set<Id> documentIds) {
            List<ContentDocument> docs = [SELECT Id FROM ContentDocument WHERE Id IN :documentIds WITH SYSTEM_MODE];
            List<Database.DeleteResult> results = Database.delete(docs, false, AccessLevel.SYSTEM_MODE);
            Set<Id> failed = new Set<Id>();
            for (Integer i = 0; i < results.size(); i++) {
                if (!results[i].isSuccess()) { failed.add(docs[i].Id); }
            }
            return failed;
        }
    }

    // =====================================================================
    // Queueable
    // =====================================================================
    public static void enqueueUpload(Id recordId, String dgpId, String key) {
        System.enqueueJob(new UploadJob(recordId, dgpId, key, 1), 1);
    }

    public class UploadJob implements Queueable, Database.AllowsCallouts {
        private Id recordId;
        private String dgpId;
        private String key;
        private Integer attempt;

        public UploadJob(Id recordId, String dgpId, String key, Integer attempt) {
            this.recordId = recordId;
            this.dgpId = dgpId;
            this.key = key;
            this.attempt = attempt;
        }

        public void execute(QueueableContext ctx) {
            List<DocumentGenerationProcess> dgps = [SELECT Status FROM DocumentGenerationProcess WHERE Id = :dgpId LIMIT 1];
            if (dgps.isEmpty()) { return; }

            String status = dgps[0].Status;
            if (status == 'Success') {
                DocGenDelivery.deliverAuto(recordId, dgpId, key);
            } else if (status == 'InProgress' && attempt < MAX_UPLOAD_ATTEMPTS) {
                System.enqueueJob(new UploadJob(recordId, dgpId, key, attempt + 1), 1);   // retry in 1 minute
            } else {
                System.debug(LoggingLevel.ERROR, 'DocGen upload gave up for DGP ' + dgpId + ', status ' + status);
            }
        }
    }


    // Auto-generated letters: upload to SharePoint, email the customer, then remove the files from Salesforce.
    // The files are deleted only after the email is accepted; if anything fails earlier they are kept.
    public static void deliverAuto(Id recordId, String dgpId, String key) {
        Id oppId = DocGenController.resolveOpportunityId(recordId);
        Opportunity opp = DocGenController.getOpportunity(oppId);
        if (String.isBlank(opp.Account.Email__c)) {
            throw new DocGenController.DocGenException('The customer has no email address.');
        }
        // Callouts + DML for SharePoint first
        ContentVersion pdf = saveToSharePoint(recordId, oppId, dgpId, key);
        // Throws if the email fails, so the delete below never runs in that case
        sendDocumentEmail(key, opp, pdf.Title + '.pdf', pdf.VersionData);
        DocGenController.deleteGeneratedFiles(recordId, dgpId);
    }

    // =====================================================================
    // SharePoint
    // =====================================================================
    // Opportunity documents -> the booking's "Property Documents" folder.
    // Case documents -> the case's own SharePoint folder (Case.Document_Id__c), with the Sub Document under a Document on the case.
    // Callouts first, DML after, so the callout-after-DML rule is never hit.
    private static ContentVersion saveToSharePoint(Id recordId, Id oppId, String dgpId, String key) {
        List<DocumentGenerationProcess> dgps = [SELECT Id, Status, ResponseText, ReferenceObject FROM DocumentGenerationProcess WHERE Id = :dgpId LIMIT 1];
        if (dgps.isEmpty() || dgps[0].ReferenceObject != String.valueOf(recordId) || dgps[0].Status != 'Success'
            || String.isBlank(dgps[0].ResponseText) || !dgps[0].ResponseText.trim().startsWith('068')) {
            throw new DocGenController.DocGenException('The generated document was not found. Generate it again.');
        }
        Id versionId = (Id) dgps[0].ResponseText.trim();
        ContentVersion pdf = [SELECT Id, Title, VersionData FROM ContentVersion WHERE Id = :versionId LIMIT 1];
        String fileName = pdf.Title + '.pdf';

        Boolean forCase = CASE_SEND_KEYS.contains(key) || CASE_AUTO_KEYS.contains(key);
        Id caseId;
        Document__c target;
        String folderId;
        if (forCase) {
            caseId = resolveCaseId(recordId, key);
            List<Case> cases = [SELECT Id, Document_Id__c FROM Case WHERE Id = :caseId LIMIT 1];
            if (cases.isEmpty() || String.isBlank(cases[0].Document_Id__c)) {
                throw new DocGenController.DocGenException('The case folder is not ready in SharePoint yet. Try again in a minute.');
            }
            folderId = cases[0].Document_Id__c;
        }else if (ACCOUNT_KEYS.contains(key)) {
            List<Document__c> folders = [SELECT Id, Document_Id__c FROM Document__c WHERE Account__c = :recordId AND Name = 'Referral Documents' AND Document_Id__c != null WITH SYSTEM_MODE LIMIT 1];
            if (folders.isEmpty()) {
                throw new DocGenController.DocGenException('The Referral Documents folder was not found for this account.');
            }
            target = folders[0];
            folderId = target.Document_Id__c;
        } else {
            List<Document__c> folders = [SELECT Id, Document_Id__c FROM Document__c WHERE Opportunity__c = :oppId AND Name = 'Property Documents' AND Document_Id__c != null WITH SYSTEM_MODE LIMIT 1];
            if (folders.isEmpty()) {
                throw new DocGenController.DocGenException('The Property Documents folder was not found for this booking.');
            }
            target = folders[0];
            folderId = target.Document_Id__c;
        }

        // Callouts
        String itemId = SharePointDocumentManagerController.uploadBase64(folderId, fileName, EncodingUtil.base64Encode(pdf.VersionData), true);
        SharePointDocumentManagerController.UploadResult stored = SharePointDocumentManagerController.linkFile(folderId, itemId);

        // DML
        if (forCase) {
            List<Document__c> docs = [SELECT Id, Document_Id__c FROM Document__c WHERE Case__c = :caseId AND Name = 'Case Documents' WITH SYSTEM_MODE LIMIT 1];
            if (docs.isEmpty()) {
                docs.add(new Document__c(Name = 'Case Documents', Case__c = caseId, Document_Id__c = folderId));
                Database.insert(docs[0], AccessLevel.SYSTEM_MODE);
            }
            target = docs[0];
        }
        Database.insert(new Sub_Document__c(
            Name = (String.isNotBlank(stored.storedName) ? stored.storedName : fileName).left(80),
            Document__c = target.Id,
            Item_Id__c = itemId
        ), AccessLevel.SYSTEM_MODE);
        return pdf;
    }

    // private static Id resolveCaseId(Id recordId) {
    //     String obj = recordId.getSObjectType().getDescribe().getName();
    //     if (obj == 'Case') { return recordId; }
    //     if (obj == 'Task') {
    //         Task t = [SELECT WhatId FROM Task WHERE Id = :recordId LIMIT 1];
    //         if (t.WhatId != null && t.WhatId.getSObjectType() == Case.SObjectType) { return t.WhatId; }
    //     }
    //     throw new DocGenController.DocGenException('This document must be generated from a Case.');
    // }

    private static Id resolveCaseId(Id recordId, String key) {
        String obj = recordId.getSObjectType().getDescribe().getName();
        if (obj == 'Case') { return recordId; }
        if (obj == 'Task') {
            Task t = [SELECT WhatId FROM Task WHERE Id = :recordId LIMIT 1];
            if (t.WhatId != null && t.WhatId.getSObjectType() == Case.SObjectType) { return t.WhatId; }
        }
        if (obj == 'Opportunity' && key == 'Tranche_Call_1_Reminder') {
            List<Case> cases = [
                SELECT Id FROM Case
                WHERE Opportunity__c = :recordId
                AND Type = 'Deed of Cancellation'
                AND Status NOT IN ('Closed', 'Issue Closed')
                WITH SYSTEM_MODE
                ORDER BY CreatedDate DESC LIMIT 1
            ];
            if (!cases.isEmpty()) { return cases[0].Id; }
            throw new DocGenController.DocGenException('No open Deed of Cancellation case was found for this booking.');
        }
        throw new DocGenController.DocGenException('This document must be generated from a Case.');
    }

    // =====================================================================
    // Cost sheet reference
    // =====================================================================
    private static void saveCostSheetRefNo(Id recordId, String dgpId) {
        List<DocumentGenerationProcess> dgps = [SELECT Id, ReferenceObject, TokenDataContentDocumentId FROM DocumentGenerationProcess WHERE Id = :dgpId LIMIT 1];
        if (dgps.isEmpty() || dgps[0].ReferenceObject != String.valueOf(recordId)) {
            throw new AuraHandledException('The document does not belong to this record.');
        }
        ContentVersion cv = [SELECT VersionData FROM ContentVersion WHERE ContentDocumentId = :dgps[0].TokenDataContentDocumentId AND IsLatest = true LIMIT 1];
        Map<String, Object> payload = (Map<String, Object>) JSON.deserializeUntyped(cv.VersionData.toString());

        List<String> p = String.valueOf(payload.get('CostSheetNo')).split('-');   // CS-TZ-2026-00418
        String refNo = p[p.size() - 2] + '/' + p[p.size() - 1].leftPad(6, '0');   // 2026/000418

        Id oppId = DocGenController.resolveOpportunityId(recordId);
        Id projectId = [SELECT Project__c FROM Opportunity WHERE Id = :oppId LIMIT 1].Project__c;

        update new Project__c(Id = projectId, Cost_Sheet_Ref_No__c = refNo);
        update new Opportunity(Id = oppId, Cost_Sheet_Shared_Count__c = Integer.valueOf(String.valueOf(payload.get('CostSheetVersion'))));
    }

    // =====================================================================
    // Email: one classic email template (DocGen_Customer_Email) for every document
    // =====================================================================
    private static final String EMAIL_TEMPLATE = 'DocGen_Customer_Email';

    // What changes from one document to the next
    private class EmailContent {
        String label;   // document name: tag, title, subject and the Document cell
        String intro;   // first paragraph
        String more;    // second paragraph
        String note;    // the "Good to know" box
    }

    private static EmailContent contentFor(String key, String what) {
        EmailContent c = new EmailContent();
        c.more = 'If anything in the document needs to be corrected, please let us know.';
        c.note = 'Please keep this document for your records.';
        switch on key {
            when 'Payment_Acknowledgement' {
                c.label = 'Payment Acknowledgement';
                c.intro = 'Thank you for your payment. Please find attached the Payment Acknowledgement for ' + what + '.';
            }
            when 'Cost_Sheet_Letter' {
                c.label = 'Cost Sheet';
                c.intro = 'Please find attached the Cost Sheet for ' + what + '.';
                c.more = 'The prices are valid for the period stated in the document.';
                c.note = 'Please review the figures and the payment plan in the attached document.';
            }
            when 'Tranche_Calling_Letter' {
                c.label = 'Payment Demand';
                c.intro = 'Please find attached the payment demand letter for your forthcoming instalment on ' + what + '.';
                c.more = 'The amount, due date and bank details are in the attached letter.';
              //  c.note = 'Please quote your unit number as the reference when you make the payment.';
            }
            when 'Call_For_Offers' {
                c.label = 'Offer Letter';
                c.intro = 'Please find attached your Offer Letter for ' + what + '.';
                c.more = 'Please read it carefully and get in touch with us if you have any questions.';
            }
            when 'Tranche_Call_1_Reminder' {
                c.label = 'Payment Reminder';
                c.intro = 'Please find attached a reminder for the payment due on ' + what + '.';
                c.more = 'Kindly disregard this reminder if you have already settled the amount.';
                c.note = 'The amount, due date and bank details are in the attached letter.';
            }
            when 'Tranche_Call_2_Reminder' {
                c.label = 'Second Payment Reminder';
                c.intro = 'Please find attached a second reminder for the payment due on ' + what + '.';
                c.more = 'Kindly disregard this reminder if you have already settled the amount.';
                c.note = 'The amount, due date and bank details are in the attached letter.';
            }
            when 'Tranche_Call_Final_Reminder' {
                c.label = 'Final Payment Reminder';
                c.intro = 'Please find attached the final reminder for the payment due on ' + what + '.';
                c.more = 'Kindly disregard this reminder if you have already settled the amount.';
                c.note = 'The amount, due date and bank details are in the attached letter.';
            }
            when 'Notice_Of_Termination' {
                c.label = 'Notice of Termination';
                c.intro = 'Please find attached the Notice of Termination for ' + what + '.';
                c.more = 'Please read the notice carefully and contact us as soon as possible.';
            }
            when 'Termination_Letter' {
                c.label = 'Letter of Termination';
                c.intro = 'Please find attached the Letter of Termination for ' + what + '.';
                c.more = 'Please read the letter carefully and contact us if you have any questions.';
            }
            when 'Vacant_Possession_Letter' {
                c.label = 'Vacant Possession Letter';
                c.intro = 'Please find attached the Vacant Possession Letter for ' + what + '.';
                c.more = 'The details of the handover are in the attached letter. Please get in touch with us if you have any questions.';
            }
            when 'Deed_Of_Transfer' {
                c.label = 'Deed of Transfer';
                c.intro = 'Please find attached the Deed of Transfer for ' + what + '.';
            }
            when 'Deed_Of_Cancellation' {
                c.label = 'Deed of Cancellation';
                c.intro = 'Please find attached the Deed of Cancellation for ' + what + '.';
            }
            when 'Deed_Of_Assignment' {
                c.label = 'Deed of Assignment';
                c.intro = 'Please find attached the Deed of Assignment for ' + what + '.';
            }
            when 'Addendum_To_SPA' {
                c.label = 'Addendum to the Sale and Purchase Agreement';
                c.intro = 'Please find attached the Addendum to the Sale and Purchase Agreement for ' + what + '.';
            }
            when 'Referral_Agreement_Individual', 'Referral_Agreement_Company' {
                c.label = 'Referral Agreement';
                c.intro = 'Please find attached the Referral Agreement for ' + what + '.';
                c.more = 'Please read it carefully and get in touch with us if you have any questions.';
            }
            when else {
                c.label = 'Sale and Purchase Agreement';
                c.intro = 'Please find attached the Sale and Purchase Agreement for ' + what + ' for your review.';
                c.more = 'Please read it carefully and get in touch with us if you have any questions.';
            }
        }
        return c;
    }

    public static void sendDocumentEmail(String key, Opportunity opp, String fileName, Blob pdf) {
        sendAndLog(buildDocumentEmail(key, opp, fileName, pdf), opp.Id, fileName);
    }

    private static Messaging.SingleEmailMessage buildDocumentEmail(String key, Opportunity opp, String fileName, Blob pdf) {
        return buildDocumentEmail(key, opp, fileName, pdf, opp.Account.Name, opp.Account.Email__c);
    }

    private static Messaging.SingleEmailMessage buildDocumentEmail(String key, Opportunity opp, String fileName, Blob pdf,
            String customerName, String toAddress) {
        String project = opp.Project__r == null ? '' : DocGenController.nvl(opp.Project__r.Name);
        String unit = opp.Unit__r == null ? '' : DocGenController.nvl(opp.Unit__r.Unit_Name_Code__c);
        String tower = DocGenController.nvl(opp.Unit__r?.Floor__r?.Block__r?.Block_Code__c);
        String what = String.isBlank(unit) ? project : project + ', Unit ' + unit;
        String company = opp.Project__r == null || opp.Project__r.Company__r == null ? '' : DocGenController.nvl(opp.Project__r.Company__r.Name);

        return buildEmail(contentFor(key, what), what, unit, tower, project, company,
            customerName, toAddress, fileName, pdf);
    }

    private static String templateHtml;                                   // cached for bulk
    private static Map<String, String> assetUrls = new Map<String, String>();

    private static Messaging.SingleEmailMessage buildEmail(EmailContent c, String what, String unit, String tower, String project,
        String company, String customerName, String toAddress, String fileName, Blob pdf) {
        if (templateHtml == null) {
            List<EmailTemplate> templates = [SELECT HtmlValue FROM EmailTemplate WHERE DeveloperName = :EMAIL_TEMPLATE AND IsActive = true LIMIT 1];
            if (templates.isEmpty() || String.isBlank(templates[0].HtmlValue)) {
                throw new DocGenController.DocGenException('The email template ' + EMAIL_TEMPLATE + ' was not found or is not active.');
            }
            templateHtml = templates[0].HtmlValue;
        }

        Map<String, String> tokens = new Map<String, String>{
            'Company'   => company,
            'Tag'       => c.label,
            'Title'     => 'Your ' + c.label + (String.isBlank(unit) ? '' : ' for ' + unit),
            'Customer'  => customerName,
            'Intro'     => c.intro,
            'More'      => c.more,
            'Property'  => String.isBlank(unit) ? '-' : unit,
            'Tower'     => String.isBlank(tower) ? '-' : tower,
            'Project'   => String.isBlank(project) ? '-' : project,
            'LogoWhite' => assetUrl('Logo_White'),
            'LogoBlue'  => assetUrl('Logo_Blue')
        };
        String html = templateHtml;
        for (String token : tokens.keySet()) {
            html = html.replace('[[' + token + ']]', DocGenController.nvl(tokens.get(token)).escapeHtml4());
        }

        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(new List<String>{ toAddress });
        mail.setSubject(c.label + ' - ' + what);
        mail.setOrgWideEmailAddressId(defaultSender().Id);   // sender name comes from the org-wide address
        mail.setHtmlBody(html);
        mail.setPlainTextBody('Dear ' + customerName + ',\n\n' + c.intro + '\n\n' + c.more + '\n\nKind regards,\n' + company);
        Messaging.EmailFileAttachment att = new Messaging.EmailFileAttachment();
        att.setFileName(fileName);
        att.setBody(pdf);
        att.setContentType('application/pdf');
        mail.setFileAttachments(new List<Messaging.EmailFileAttachment>{ att });

        return mail;
    }

    private static void sendAndLog(Messaging.SingleEmailMessage mail, Id relatedId, String fileName) {
        List<Messaging.SendEmailResult> results = Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ mail }, false);
        if (!results[0].isSuccess()) {
            throw new DocGenController.DocGenException('The email could not be sent: ' + results[0].getErrors()[0].getMessage());
        }
        logSentEmail(relatedId, mail.getToAddresses()[0], defaultSender().DisplayName, mail.getSubject(),
            mail.getHtmlBody(), mail.getPlainTextBody(), fileName);
    }

    private static OrgWideEmailAddress orgSender;                         // cached

    // The org's default organization-wide address; every DocGen email is sent from it
    public static OrgWideEmailAddress defaultSender() {
        if (orgSender == null) {
            List<OrgWideEmailAddress> addresses = [
                SELECT Id, Address, DisplayName FROM OrgWideEmailAddress
                WHERE Purpose IN ('DefaultNoreply', 'UserSelectionAndDefaultNoReply')
                LIMIT 1
            ];
            if (addresses.isEmpty()) {
                throw new DocGenController.DocGenException('No default organization-wide email address is set up.');
            }
            orgSender = addresses[0];
        }
        return orgSender;
    }

    private static String assetUrl(String developerName) {
        if (!assetUrls.containsKey(developerName)) {
            assetUrls.put(developerName, findAssetUrl(developerName));
        }
        return assetUrls.get(developerName);
    }

    private static String findAssetUrl(String developerName) {
        List<ContentAsset> assets = [SELECT Id FROM ContentAsset WHERE DeveloperName = :developerName LIMIT 1];
        if (assets.isEmpty()) {
            return '';
        }
        return URL.getOrgDomainUrl().toExternalForm() + '/file-asset-public/' + developerName
            + '?oid=' + UserInfo.getOrganizationId();
    }
    @TestVisible
    private static void logSentEmail(Id oppId, String toAddress, String fromName, String subject, String html,
            String text, String fileName) {
        try {
            Database.insert(emailLog(oppId, toAddress, fromName, subject, html, text, fileName), AccessLevel.SYSTEM_MODE);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'The sent email could not be logged on ' + oppId + ': ' + e.getMessage());
        }
    }

    private static EmailMessage emailLog(Id relatedId, String toAddress, String fromName, String subject, String html,
            String text, String fileName) {
        return new EmailMessage(
            RelatedToId = relatedId,
            Incoming = false,
            Status = '3',                                  // Sent
            MessageDate = System.now(),
            ToAddress = toAddress,
            FromName = fromName,
            FromAddress = orgSender == null ? UserInfo.getUserEmail() : orgSender.Address,
            Subject = subject == null ? null : subject.left(3000),
            HtmlBody = html == null ? null : html.left(32000),
            TextBody = ((text == null ? '' : text) + '\n\nAttachment: ' + fileName
                + ' (filed in the booking\'s SharePoint folder)').left(32000)
        );
    }

    @TestVisible
    private static void markOfferLetterSent(Id oppId) {
        Database.update(new Opportunity(Id = oppId, Offer_Letter_Sent__c = true, Offer_Letter_Sent_Date__c = Date.today()),
            AccessLevel.SYSTEM_MODE);
    }
}