// without sharing (2026-12-22): a deed reads the booking behind a ticket, and bookings are private, so Legal
// could not generate for tickets they can open. Every entry point that takes a record checks that the
// user can open that record first (assertCanRead), and every query and write runs in system mode.
public without sharing class DocGenController {
    public class DocGenException extends Exception {}
    private static Set<Id> logoLoadedProjectIds = new Set<Id>();
    private static Id attestationSignatoryId;
    private static final String CT_LIST_PRICE = 'ZJPS';
    private static final String CT_LAND_VALUE = 'ZJPL';
    private static final String CT_JKP_COST   = 'ZJPQ';
    private static final Set<String> CT_DISCOUNTS = new Set<String>{ 'ZJPD', 'ZJPV', 'ZJPX', 'ZJPZ' };
    /** The only record-level gate left in this class: the user must be able to open the record they start from. */
    private static void assertCanRead(Id recordId) {
        if (recordId == null) { return; }
        List<UserRecordAccess> access = [
            SELECT RecordId, HasReadAccess FROM UserRecordAccess
            WHERE UserId = :UserInfo.getUserId() AND RecordId = :recordId
        ];
        if (access.isEmpty() || access[0].HasReadAccess != true) {
            String message = 'You do not have access to this record, so its documents cannot be generated or opened.';
            AuraHandledException denied = new AuraHandledException(message);
            denied.setMessage(message);
            throw denied;
        }
    }
    private static Map<Id, Map<String, Object>> projectLogoCache = new Map<Id, Map<String, Object>>();
    public class GenerateResult {
        @AuraEnabled public Boolean isSuccess;
        @AuraEnabled public String dgpId;
        @AuraEnabled public String errorMessage;
    }
    public class StatusResult {
        @AuraEnabled public String status;
        @AuraEnabled public String message;
    }
    public class DocConfig {
        String templateName;
        String titlePrefix;
        DocConfig(String templateName, String titlePrefix) {
            this.templateName = templateName;
            this.titlePrefix = titlePrefix;
        }
    }
    public class BankInfo {
        String accountName   = '';
        String accountNumber = '';
        String bankName      = '';
        String swiftCode     = '';
        String branchName    = '';
    }
    public class AccountInfo {
        @AuraEnabled public String name;
        @AuraEnabled public String registrationType;
        @AuraEnabled public String recordTypeName;
        @AuraEnabled public Boolean isChannelPartner;
        @AuraEnabled public Boolean isCustomer;
    }
   @AuraEnabled
    public static GenerateResult generateDocument(Id recordId, String configKey, Id lawyerId, String deedNumber) {
        GenerateResult result = new GenerateResult();
        Savepoint sp;
        try {
            if (recordId == null) {
                throw new DocGenException('Record Id is required.');
            }
            if (String.isBlank(configKey)) {
                throw new DocGenException('Config key is required.');
            }
            assertCanRead(recordId);
            String key = configKey;
            DocConfig cfg = DOCS.get(key);
            if (cfg == null) {
                throw new DocGenException('No document is configured for key ' + key + '.');
            }
            // The offer letter maps the collection account, starts the deposit clock and books the
            // unit, so it is only ever generated through that step (BRD SW 10 - 12).
            if (key == OpportunityDepositStage.OFFER_LETTER_KEY && !OpportunityDepositStage.issuing && offerCostSheetId == null) {
                throw new DocGenException('Generate the offer letter from the Issue Offer Letter step: it maps the collection account and starts the deposit clock.');
            }
            List<DocumentTemplate> templates = [ SELECT Id  FROM DocumentTemplate  WHERE Name = :cfg.templateName AND Status = 'Active'   WITH SYSTEM_MODE LIMIT 1  ];
            if (templates.isEmpty()) {
                throw new DocGenException('Active Document Template ' + cfg.templateName + ' was not found.');
            }

            Id oppId = resolveOpportunityId(recordId);
            if (requiresProjectLogo(key)) {
                Opportunity logoOpp = getOpportunity(oppId);
                getProjectLogoToken(logoOpp);
            }
            sp = Database.setSavepoint();
            if (lawyerId != null) {
                saveDeedNumber(lawyerId, deedNumber);
            }
            Map<String, Object> payload = buildPayload(key, oppId, lawyerId);

            ContentVersion tokenFile = new ContentVersion();
            tokenFile.Title = key + '_Payload_' + Datetime.now().getTime();
            tokenFile.PathOnClient = key + 'Payload.json';
            tokenFile.VersionData = Blob.valueOf(JSON.serialize(payload));
            tokenFile.IsMajorVersion = true;
            insert as system tokenFile;

            ContentVersion savedFile = [
                SELECT ContentDocumentId
                FROM ContentVersion
                WHERE Id = :tokenFile.Id
                WITH SYSTEM_MODE LIMIT 1
            ];

            Map<String, Object> requestMap = new Map<String, Object>{
                'title' => pdfTitle(key, cfg, payload),
                'keepIntermediate' => false,
                'downloadFileFormat' => 'pdf'
            };

            DocumentGenerationProcess dgp = new DocumentGenerationProcess();
            dgp.Type = 'GenerateAndConvert';
            dgp.DocumentTemplateId = templates[0].Id;
            dgp.DocGenAdditionalInput = oppId;
            dgp.DocGenAdditionalInputType = 'ContextService';
            dgp.DocumentInputType = 'DocumentTemplate';
            dgp.ReferenceObject = recordId;
            dgp.DocGenApiVersionType = 'Advanced';
            dgp.Status = 'InProgress';
            dgp.RequestText = JSON.serialize(requestMap);
            dgp.TokenDataContentDocumentId = savedFile.ContentDocumentId;

            insert as system dgp;

            result.isSuccess = true;
            result.dgpId = dgp.Id;

            if (DocGenDelivery.CASE_AUTO_KEYS.contains(key) && !DocGenBulk.isRunning) {
                DocGenDelivery.enqueueUpload(recordId, dgp.Id, key);
            }
        } catch (Exception e) {

            if (sp != null) {
                Database.rollback(sp);
            }

            result.isSuccess = false;
            result.errorMessage = e.getMessage() + ' (Line: ' + e.getLineNumber() + ')';
        }

        return result;
    }

    // PDF name per document. Blank parts are skipped; characters that are not allowed in file names become _
    private static String pdfTitle(String key, DocConfig cfg, Map<String, Object> payload) {
        String ts = Datetime.now().format('yyyyMMdd_HHmmss');
        List<String> parts;
        switch on key {
            when 'Payment_Acknowledgement' {
                parts = new List<String>{ 'Receipt', s(payload.get('AcknowledgementNo')), ts };
            }
            when 'Call_For_Offers' {
                parts = new List<String>{ 'Offer Letter', s(payload.get('RefNo')), ts };
            }
            when 'Cost_Sheet_Letter' {
                String v = s(payload.get('CostSheetVersion'));
                parts = new List<String>{ 'Cost Sheet', String.isBlank(v) ? '' : 'V_' + v, ts };
            }
            when 'Sale_And_Purchase_Agreement' {
                parts = new List<String>{ 'Sale_And_Purchase_Agreement', s(payload.get('SpaNo')), ts };
            }
            when 'Tranche_Calling_Letter' {
                String seq = s(payload.get('CurrentSeq'));
                parts = new List<String>{ 'Tranche_Calling_Letter', String.isBlank(seq) ? '' : 'Ins_' + seq, ts };
            }
            when 'Referral_Agreement_Individual', 'Referral_Agreement_Company' {
                parts = new List<String>{ 'Referral_Agreement', s(payload.get('ProjectName')), ts };
            }
             when 'Tranche_Call_1_Reminder' {
                parts = new List<String>{ 'Tranche_Call_Reminder_1', ts };
            }
             when 'Tranche_Call_2_Reminder' {
                parts = new List<String>{ 'Tranche_Call_Reminder_2',  ts };
            }
            when else {
                // every other document keeps its current name
                return cfg.titlePrefix + ' - ' + (offerCostSheetName == null ? '' : offerCostSheetName + ' - ') + ts;
            }
        }
        return joinNonBlank(parts, '-').replaceAll('[\\\\/:*?"<>|]', '_');
    }
    // The cost sheet a Negotiation offer letter is generated for (Generate Offer Letter Doc); null
    // for every other document, and for the issued offer letter, which uses the finalised one.
    private static Id offerCostSheetId;
    private static String offerCostSheetName;

    /**
     * An offer letter for a cost sheet Sales picked at Negotiation (BRD SW 11). Only through
     * OpportunityDepositStage.generateNegotiationLetter, which checks the stage and the cost sheet.
     */
    public static GenerateResult generateOfferLetterForCostSheet(Id oppId, Id costSheetId) {
        List<Cost_Sheet__c> sheets = [SELECT Id, Name FROM Cost_Sheet__c WHERE Id = :costSheetId AND Opportunity__c = :oppId WITH SYSTEM_MODE LIMIT 1];
        if (sheets.isEmpty()) {
            GenerateResult missing = new GenerateResult();
            missing.isSuccess = false;
            missing.errorMessage = 'The cost sheet was not found on this booking.';
            return missing;
        }
        offerCostSheetId = sheets[0].Id;
        offerCostSheetName = sheets[0].Name;
        try {
            return generateDocument(oppId, OpportunityDepositStage.OFFER_LETTER_KEY, null, null);
        } finally {
            offerCostSheetId = null;
            offerCostSheetName = null;
        }
    }

    /**
     * Fetches and caches the project logo a document needs, before the caller writes anything:
     * the logo is a callout, and a callout after uncommitted DML fails. OpportunityDepositStage
     * calls it before it stamps the booking for the offer letter.
     */
    public static void prefetchLogo(Id recordId, String key) {
        if (recordId != null && requiresProjectLogo(key)) {
            getProjectLogoToken(getOpportunity(resolveOpportunityId(recordId)));
        }
    }

    private static Boolean requiresProjectLogo(String key) {
        Set<String> logoDocumentKeys = new Set<String>{
            'Tranche_Call_1_Reminder',
            'Tranche_Call_2_Reminder',
            'Tranche_Call_Final_Reminder',
            'Notice_Of_Termination',
            'Tranche_Calling_Letter',
            'Termination_Letter',
            'Vacant_Possession_Letter',
            'Call_For_Offers'
        };

        return logoDocumentKeys.contains(key);
    }

    private static void saveDeedNumber(Id lawyerId, String deedNumber) {
        if (lawyerId == null || deedNumber == null) { return; }

        String newValue = deedNumber.trim();
        List<Lawyer_Detail__c> rows = [SELECT Id, Deed_Number__c FROM Lawyer_Detail__c WHERE Id = :lawyerId WITH SYSTEM_MODE LIMIT 1];
        if (rows.isEmpty() || rows[0].Deed_Number__c == newValue) { return; }

        if (!Schema.sObjectType.Lawyer_Detail__c.fields.Deed_Number__c.isUpdateable()) {
            throw new DocGenException('You do not have permission to edit the Deed Number.');
        }
        rows[0].Deed_Number__c = newValue;
        update as system rows[0];
    }

    @AuraEnabled
    public static StatusResult getStatus(String dgpId) {
        if (String.isBlank(dgpId)) {
            throw new AuraHandledException('DGP ID is required.');
        }
        try {
            DocumentGenerationProcess dgp = [SELECT Status, ResponseText FROM DocumentGenerationProcess WHERE Id = :dgpId WITH SYSTEM_MODE LIMIT 1];
            StatusResult r = new StatusResult();
            r.status = dgp.Status;
            r.message = dgp.ResponseText;
            return r;
        } catch (Exception e) {
            throw new AuraHandledException('Unable to retrieve DGP status: ' + e.getMessage());
        }
    }

    @AuraEnabled
    public static String getPreviewUrl(Id recordId, String dgpId) {
        if (recordId == null || String.isBlank(dgpId)) {
            throw new AuraHandledException('Record Id and DGP Id are required.');
        }
        assertCanRead(recordId);

        List<DocumentGenerationProcess> processes = [SELECT Status, ResponseText, ReferenceObject FROM DocumentGenerationProcess WHERE Id = :dgpId WITH SYSTEM_MODE LIMIT 1];
        if (processes.isEmpty()) {
            throw new AuraHandledException('Document Generation Process was not found.');
        }
        DocumentGenerationProcess dgp = processes[0];

        if (dgp.ReferenceObject != String.valueOf(recordId)) {
            throw new AuraHandledException('The DGP does not belong to this record.');
        }
        if (dgp.Status != 'Success') {
            throw new AuraHandledException('The document has not finished generating successfully.');
        }

        String responseValue = dgp.ResponseText == null ? null : dgp.ResponseText.trim();
        if (String.isBlank(responseValue) || !responseValue.startsWith('068')) {
            throw new AuraHandledException('The DGP ResponseText does not contain a valid PDF ContentVersion Id.');
        }
        Id versionId;
        try {
            versionId = (Id) responseValue;
        } catch (Exception e) {
            throw new AuraHandledException('The generated PDF version Id is invalid.');
        }

        List<ContentVersion> versions = [SELECT Id, ContentDocumentId, FileType FROM ContentVersion WHERE Id = :versionId WITH SYSTEM_MODE LIMIT 1];
        if (versions.isEmpty() || versions[0].FileType != 'PDF') {
            throw new AuraHandledException('The generated PDF file could not be found.');
        }

        List<ContentDocumentLink> fileLinks = [SELECT Id FROM ContentDocumentLink WHERE ContentDocumentId = :versions[0].ContentDocumentId AND LinkedEntityId = :recordId WITH SYSTEM_MODE LIMIT 1];
        if (fileLinks.isEmpty()) {
            throw new AuraHandledException('The generated PDF is not linked to this record.');
        }
        return '/sfc/servlet.shepherd/version/renditionDownload?rendition=ORIGINAL_Pdf&versionId='+ String.valueOf(versions[0].Id);
    }

    private static final Map<String, DocConfig> DOCS = new Map<String, DocConfig>{
        'Tranche_Call_1_Reminder'     => new DocConfig('Tranche_Call_1_ReminderLetter', 'Tranche Reminder 1'),
        'Tranche_Call_2_Reminder'     => new DocConfig('Tranche_Call_2_ReminderLetter', 'Tranche Reminder 2'),
        'Tranche_Call_Final_Reminder' => new DocConfig('Tranche_Final_ReminderLetter', 'Tranche Final Reminder'),
        'Notice_Of_Termination'       => new DocConfig('Notice_Of_Termination', 'Notice Of Termination'),
        'Tranche_Calling_Letter'      => new DocConfig('TrancheCallingLetter', 'Tranche Payment Demand Letter'),
        'Termination_Letter'          => new DocConfig('LetterOFTermination', 'Letter of Termination'),
        'Vacant_Possession_Letter'    => new DocConfig('VacantPossessionLetter', 'Vacant Possession Letter'),
        'Deed_Of_Transfer'            => new DocConfig('DeedOfTransfer', 'Deed of Transfer'),
        'Deed_Of_Cancellation'        => new DocConfig('DeedOfCancellation', 'Deed of Cancellation'),
        'Call_For_Offers'             => new DocConfig('OfferLetter_Generation', 'Call for Offers'),
        'Deed_Of_Assignment'          => new DocConfig('DOASpecimen', 'Deed of Assignment'),
        'Sale_And_Purchase_Agreement' => new DocConfig('Sale_Purchase_Agreement', 'Sale and Purchase Agreement'),
        'Addendum_To_SPA'             => new DocConfig('AddendumToSPA', 'Addendum to Sale and Purchase Agreement'),
        'Referral_Agreement_Individual' => new DocConfig('ReferralAgreementIndividual', 'Referral Agreement'),
        'Referral_Agreement_Company'    => new DocConfig('ReferralAgreementCompany', 'Referral Agreement'),
        'Attestation' => new DocConfig('Attestation', 'Attestation'),
        'Cost_Sheet_Letter' => new DocConfig('Cost_Sheet_Letter', 'Cost Sheet'),
        'Payment_Acknowledgement' => new DocConfig('Payment_Acknowledgement', 'Receipt')
    };

    public static Id resolveOpportunityId(Id recordId) {
        String obj = recordId.getSObjectType().getDescribe().getName();
        if (obj == 'Opportunity') { return recordId; }
        if (obj == 'Case') {
            return getOppFromCase(recordId);
        }
        if (obj == 'Task') {
            Task t = [SELECT WhatId FROM Task WHERE Id = :recordId WITH SYSTEM_MODE LIMIT 1];
            if (t.WhatId != null) {
                Schema.SObjectType what = t.WhatId.getSObjectType();
                if (what == Opportunity.SObjectType) { return t.WhatId; }
                if (what == Case.SObjectType)        { return getOppFromCase(t.WhatId); }
            }
            throw new DocGenException('This Task is not related to an Opportunity or a Case.');
        }
        if (obj == 'QC_Request__c') {
            QC_Request__c qc = [SELECT Id, Opportunity__c FROM QC_Request__c WHERE Id = :recordId WITH SYSTEM_MODE LIMIT 1];
            if (qc.Opportunity__c != null) { return qc.Opportunity__c; }
            throw new DocGenException('No Opportunity is associated with this QC Request.');
        }
        throw new DocGenException('Unsupported record type: ' + obj);
    }

    private static Id getOppFromCase(Id caseId) {
        List<Case> cases = [SELECT Id, Opportunity__c FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1];
        if (!cases.isEmpty() && cases[0].Opportunity__c != null) {
            return cases[0].Opportunity__c;
        }
        throw new DocGenException('No Opportunity is associated with this Case.');
    }

    private static Map<String, Object> buildPayload(String key, Id oppId, Id lawyerId) {
        switch on key {
            when 'Tranche_Call_1_Reminder'     { return trancheReminder1Payload(oppId); }
            when 'Tranche_Call_2_Reminder'     { return trancheReminder2Payload(oppId); }
            when 'Tranche_Call_Final_Reminder' { return trancheFinalReminderPayload(oppId); }
            when 'Notice_Of_Termination'       { return noticeOfTerminationPayload(oppId); }
            when 'Tranche_Calling_Letter'      { return trancheCallingLetterPayload(oppId); }
            when 'Termination_Letter'          { return terminationLetterPayload(oppId); }
            when 'Vacant_Possession_Letter'    { return vacantPossessionPayload(oppId); }
            when 'Deed_Of_Transfer'            { return deedOfTransferPayload(oppId, lawyerId); }
            when 'Deed_Of_Cancellation'        { return deedOfCancellationPayload(oppId, lawyerId); }
            when 'Deed_Of_Assignment'          { return deedOfAssignmentPayload(oppId, lawyerId); }
            when 'Addendum_To_SPA'             { return addendumToSpaPayload(oppId, lawyerId); }
            when 'Call_For_Offers'             { return callForOffersPayload(oppId); }
            when 'Sale_And_Purchase_Agreement' { return spaPayload(oppId, lawyerId); }
            when 'Cost_Sheet_Letter'           { return costSheetPayload(oppId); }
            when 'Attestation' { return attestationPayload(oppId, lawyerId); }
            when else { throw new DocGenException('No payload builder for ' + key); }
        }
    }

    // =====================================================================
    // Tranche letters
    // =====================================================================
    // private static Map<String, Object> trancheReminder1Payload(Id oppId) {
    //     Payment_Schedule__c ps = getDueSchedule(oppId);
    //     Map<String, Object> payload = buildTrancheBasePayload(oppId, ps);
    //     payload.put('InstalmentPercent', fmtPercent(ps.Installment__c));
    //     payload.put('CumulativePercent', fmtPercent(getCumulativePercent(oppId, ps)));
    //     return payload;
    // }
    private static Map<String, Object> trancheReminder1Payload(Id oppId) {
        Payment_Schedule__c ps = getReminderSchedule(oppId);
        Map<String, Object> payload = buildTrancheBasePayload(oppId, ps);
        payload.put('InstalmentPercent', fmtPercent(ps.Installment__c));
        payload.put('CumulativePercent', fmtPercent(getCumulativePercent(oppId, ps)));
        List<Map<String, Object>> overdue = getOverdueInterestRows(oppId, ps, 'Send_Interest_For_First_Reminder__c',true);
        payload.put('OverdueInterest', overdue);
        payload.put('IF_HasOverdue', !overdue.isEmpty());
        return payload;
    }

    private static Payment_Schedule__c getReminderSchedule(Id oppId) {
        if (selectedScheduleId == null) { return getDueSchedule(oppId); }
        List<Payment_Schedule__c> rows = [
            SELECT Id, Installment__c, Installment_Sequence__c, Pay_Date__c, Total_Due_Amount__c, Due_Date__c,Total_Due_Amounts__c
            FROM Payment_Schedule__c
            WHERE Id = :selectedScheduleId AND Opportunity__c = :oppId
            WITH SYSTEM_MODE
        ];
        if (rows.isEmpty() || rows[0].Due_Date__c == null) {
            throw new DocGenException('The selected payment schedule was not found or has no Due Date.');
        }
        return rows[0];
    }
    private static Map<String, Object> trancheReminder2Payload(Id oppId) {
        Payment_Schedule__c ps = getDueSchedule(oppId);
        Map<String, Object> payload = buildTrancheBasePayload(oppId, ps);
        payload.put('FirstReminderDate', fmtDate(ps.First_Reminder_Sent_Date__c));

        List<Map<String, Object>> overdue = getOverdueInterestRows(oppId, ps,'Send_Interest_For_First_Reminder__c' ,true);
        payload.put('OverdueInterest', overdue);
        payload.put('IF_HasOverdue', !overdue.isEmpty());

        return payload;
    }

    private static Map<String, Object> trancheFinalReminderPayload(Id oppId) {
        Payment_Schedule__c ps = getDueSchedule(oppId);
        Map<String, Object> payload = buildTrancheBasePayload(oppId, ps);
        Project__c prj = getOpportunity(oppId).Project__r;
        payload.put('SecondReminderDate', fmtDate(ps.Second_Reminder_Sent_Date__c));
        payload.put('Clause', prj == null ? '' : nvl(prj.Clause__c));
        payload.put('Part', prj == null ? '' : nvl(prj.Part__c));

        List<Map<String, Object>> overdue = getOverdueInterestRows(oppId,ps,'Send_Interest_For_First_Reminder__c',true);
        payload.put('OverdueInterest', overdue);
        payload.put('IF_HasOverdue', !overdue.isEmpty());

        return payload;
    }

    public static Payment_Schedule__c getDueSchedule(Id oppId) {
        Date today = Date.today();
        List<Payment_Schedule__c> due = [
            SELECT Id, Installment__c, Installment_Sequence__c, Pay_Date__c, Total_Due_Amount__c, Due_Date__c,Total_Due_Amounts__c,
                   First_Reminder_Sent_Date__c, Second_Reminder_Sent_Date__c, Late_Interest_Amount__c,
                   Termination_Letter_Sent_Date__c
            FROM Payment_Schedule__c
            WHERE Opportunity__c = :oppId AND Due_Date__c < :today AND Total_Due_Amount__c != 0
            WITH SYSTEM_MODE ORDER BY Due_Date__c DESC
            LIMIT 1
        ];
        if (due.isEmpty()) {
            throw new DocGenException('No Payment Schedule with a demand date was found on this Opportunity.');
        }
        return due[0];
    }

    private static Decimal getCumulativePercent(Id oppId, Payment_Schedule__c ps) {
        Decimal cumulative = 0;
        if (ps.Installment_Sequence__c != null) {
            for (Payment_Schedule__c p : [SELECT Installment__c FROM Payment_Schedule__c WHERE Opportunity__c = :oppId AND Installment_Sequence__c <= :ps.Installment_Sequence__c WITH SYSTEM_MODE]) {
                cumulative += (p.Installment__c == null ? 0 : p.Installment__c);
            }
        }
        return cumulative;
    }

    private static Map<String, Object> buildTrancheBasePayload(Id oppId, Payment_Schedule__c ps) {
        Opportunity opp = getOpportunity(oppId);
        // Due date = demand date + Demand Window Days (Case Setting metadata)
        Case_Setting__mdt setting = Case_Setting__mdt.getInstance('Default');
        Integer windowDays = (setting != null && setting.Reminder_Window_Days__c != null) ? Integer.valueOf(setting.Reminder_Window_Days__c) : 7;
        Date dueDate = ps.Due_Date__c.addDays(windowDays - 1);
        BankInfo bank = getBankInfo(opp);

        Map<String, Object> payload = new Map<String, Object>();
        payload.putAll(getCustomerPayload(opp));
        payload.putAll(getProjectPayload(opp));
        payload.put('UnitNumber', opp.Unit__r == null ? '' : opp.Unit__r.Unit_Name_Code__c);
        payload.put('PreviousDemandDate', fmtDate(ps.Pay_Date__c));
        payload.put('InstalmentSequence', ps.Installment_Sequence__c == null ? '' : ordinal(Integer.valueOf(ps.Installment_Sequence__c)));
        payload.put('DueDate', fmtDate(dueDate));
        payload.put('InstalmentAmount', ps.Total_Due_Amount__c == null ? '' : ps.Total_Due_Amount__c.setScale(2).format());
        payload.put('BankAccountName', bank.accountName);
        payload.put('BankAccountNumber', bank.accountNumber);
        payload.put('BankName', bank.bankName);
        payload.put('SwiftCode', bank.swiftCode);
        payload.putAll(getCrContactPayload(opp));
        payload.putAll(getFooterPayload(opp));

        return payload;
    }

    @AuraEnabled
    public static void saveSendInterest(List<Id> scheduleIds, Boolean sendInterest) {
        List<Payment_Schedule__c> rows = new List<Payment_Schedule__c>();
        for (Id sid : scheduleIds) {
            rows.add(new Payment_Schedule__c(Id = sid, Send_Interest__c = sendInterest == true));
        }
        if (!rows.isEmpty()) { update as system rows; }
    }
    private static Map<String, Boolean> interestOverride;

    private static Id selectedScheduleId;

    // @AuraEnabled
    // public static GenerateResult generateTrancheLetter(String recordId, String interestSelectionJson, String paymentScheduleId) {
    //     interestOverride = new Map<String, Boolean>();
    //     if (String.isNotBlank(interestSelectionJson)) {
    //         Map<String, Object> raw = (Map<String, Object>) JSON.deserializeUntyped(interestSelectionJson);
    //         for (String k : raw.keySet()) { interestOverride.put(k, raw.get(k) == true); }
    //     }
    //     selectedScheduleId = String.isBlank(paymentScheduleId) ? null : (Id) paymentScheduleId;
    //     try {
    //         return generateDocument(recordId, 'Tranche_Calling_Letter', null, null);
    //     } finally {
    //         interestOverride = null;
    //         selectedScheduleId = null;
    //     }
    // }
    @AuraEnabled
    public static GenerateResult generateTrancheLetter(String recordId, String interestSelectionJson, String paymentScheduleId) {
        return generateWithInterest(recordId, 'Tranche_Calling_Letter', interestSelectionJson, paymentScheduleId);
    }

    @AuraEnabled
    public static GenerateResult generateFirstReminderLetter(String recordId, String interestSelectionJson, String paymentScheduleId) {
        return generateWithInterest(recordId, 'Tranche_Call_1_Reminder', interestSelectionJson, paymentScheduleId);
    }

    private static GenerateResult generateWithInterest(String recordId, String key, String interestSelectionJson, String paymentScheduleId) {
        interestOverride = new Map<String, Boolean>();
        if (String.isNotBlank(interestSelectionJson)) {
            Map<String, Object> raw = (Map<String, Object>) JSON.deserializeUntyped(interestSelectionJson);
            for (String k : raw.keySet()) { interestOverride.put(k, raw.get(k) == true); }
        }
        selectedScheduleId = String.isBlank(paymentScheduleId) ? null : (Id) paymentScheduleId;
        try {
            return generateDocument(recordId, key, null, null);
        } finally {
            interestOverride = null;
            selectedScheduleId = null;
        }
    }
    private static List<Map<String, Object>> getOverdueInterestRows(Id oppId, Payment_Schedule__c current,String interestField,Boolean includeCurrent) {
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        if (current.Installment_Sequence__c == null) { return rows; }
        Boolean sendInterest = false;
        if (interestOverride != null && interestOverride.containsKey(String.valueOf(current.Id))) {
            sendInterest = interestOverride.get(String.valueOf(current.Id)) == true;
        } else {
            List<Payment_Schedule__c> saved = [SELECT Send_Interest__c, Send_Interest_For_First_Reminder__c
                FROM Payment_Schedule__c WHERE Id = :current.Id WITH SYSTEM_MODE];
            sendInterest = !saved.isEmpty() && saved[0].get(interestField) == true;
        }
        if (!sendInterest) { return rows; }

        String asOf = fmtDate(Date.today());
        for (Payment_Schedule__c p : [
            SELECT Installment_Sequence__c, Total_Due_Amount__c,Total_Due_Amounts__c
            FROM Payment_Schedule__c
            WHERE Opportunity__c = :oppId
            AND Installment_Sequence__c < :current.Installment_Sequence__c
            AND Total_Due_Amounts__c != 0
            AND Total_Due_Amounts__c != null
            WITH SYSTEM_MODE ORDER BY Installment_Sequence__c ASC
        ]) {
            rows.add(new Map<String, Object>{
                'OverdueSeq'    => ordinal(Integer.valueOf(p.Installment_Sequence__c)),
                'OverdueAmount' => fmtAmount(p.Total_Due_Amounts__c),
                'OverdueAsOf'   => asOf
            });
        }
          if (includeCurrent == true &&
            current.Total_Due_Amounts__c != null &&
            current.Total_Due_Amounts__c != 0) {

            rows.add(new Map<String, Object>{
                'OverdueSeq' => ordinal(Integer.valueOf(current.Installment_Sequence__c)),
                'OverdueAmount' => fmtAmount(current.Total_Due_Amounts__c),
                'OverdueAsOf' => asOf
            });
        }
        return rows;
    }

    private static Map<String, Object> noticeOfTerminationPayload(Id oppId) {
        Payment_Schedule__c ps = getDueSchedule(oppId);
        Opportunity opp = getOpportunity(oppId);

        Decimal dueAmount = ps.Total_Due_Amount__c == null ? 0 : ps.Total_Due_Amount__c;
        Decimal interest  = ps.Late_Interest_Amount__c == null ? 0 : ps.Late_Interest_Amount__c;

        Map<String, Object> payload = new Map<String, Object>();
        payload.putAll(getCustomerPayload(opp));
        payload.putAll(getProjectPayload(opp));
        payload.put('UnitNumber', opp.Unit__r == null ? '' : opp.Unit__r.Unit_Name_Code__c);
        payload.put('SecondReminderDate', fmtDate(ps.Second_Reminder_Sent_Date__c));
        payload.put('InstalmentSequence', ps.Installment_Sequence__c == null ? '' : ordinal(Integer.valueOf(ps.Installment_Sequence__c)));
        payload.put('Clause', opp.Project__r == null ? '' : nvl(opp.Project__r.Clause__c));
        payload.put('DueAmount', fmtAmount(dueAmount));
        payload.put('lateInterestAmount', fmtAmount(interest));
        payload.put('LastLateInterestCalculatedDate', fmtDate(getLastLateInterestDate(ps.Id)));
        payload.put('TotalDueIncludingInterest', fmtAmount(dueAmount + interest));
        payload.putAll(getCrContactPayload(opp));
        payload.putAll(getFooterPayload(opp));
        return payload;
    }

    private static Map<String, Object> trancheCallingLetterPayload(Id oppId) {
        Opportunity opp = getOpportunity(oppId);

        // Demand Date = Today + 14 Days
        Date demandDate = Date.today().addDays(14);
                List<Payment_Schedule__c> schedules = selectedScheduleId != null
            ? [SELECT Id, Name, Tranche_Info__c, Pay_Date__c, Installment_Sequence__c, Total_Due_Amount__c,Total_Due_Amounts__c
            FROM Payment_Schedule__c WHERE Id = :selectedScheduleId WITH SYSTEM_MODE LIMIT 1]
            : [SELECT Id, Name, Tranche_Info__c, Pay_Date__c, Installment_Sequence__c, Total_Due_Amount__c,Total_Due_Amounts__c
            FROM Payment_Schedule__c WHERE Opportunity__c = :oppId
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 1];
        if (schedules.isEmpty()) {
            throw new DocGenException('No Payment Schedule found for Demand Date: ' + demandDate.format());
        }
        Payment_Schedule__c ps = schedules[0];
        BankInfo bank = getBankInfo(opp);

        
        Map<String, Object> payload = new Map<String, Object>();
        payload.putAll(getCustomerPayload(opp));

        List<Map<String, Object>> overdue = getOverdueInterestRows(oppId, ps, 'Send_Interest__c',false);
        payload.put('OverdueInterest', overdue);
        payload.put('CurrentSeq', ps.Installment_Sequence__c == null ? '' : ordinal(Integer.valueOf(ps.Installment_Sequence__c)));
        payload.put('IF_HasOverdue', !overdue.isEmpty());

        payload.put('tranche_name', ps.Name == null ? '' : String.valueOf(ps.Name));
        payload.put('unitNo', opp.Unit__r == null ? '' : nvl(opp.Unit__r.Unit_Name_Code__c));
        payload.put('InstalmentAmount', fmtAmount(ps.Total_Due_Amount__c));
        payload.put('BankAccountName', bank.accountName);
        payload.put('BankAccountNumber', bank.accountNumber);
        payload.put('BankName', bank.bankName);
        payload.put('SwiftCode', bank.swiftCode);
        payload.put('Project_Info', ps.Tranche_Info__c);
        payload.putAll(getCrContactPayload(opp));
        payload.putAll(getFooterPayload(opp));
        return payload;
    }

    private static Map<String, Object> terminationLetterPayload(Id oppId) {
        Opportunity opp = getOpportunity(oppId);
        Payment_Schedule__c ps = getDueSchedule(oppId);

        Map<String, Object> payload = new Map<String, Object>();
        payload.put('PROJECT_LOGO', opp.Project__r == null ? null : imageToken(findFileId(opp.Project__r.Id, 'Tri zen%'), 150, 75));
        payload.putAll(getCustomerPayload(opp));
        payload.put('Project_Name', opp.Project__r == null ? '' : nvl(opp.Project__r.Name));
        payload.put('Unit_No', opp.Unit__r == null ? '' : nvl(opp.Unit__r.Unit_Name_Code__c));
        payload.put('termination_sent', fmtDate(ps.Termination_Letter_Sent_Date__c));
        payload.put('installment_seq', ps.Installment_Sequence__c == null ? '' : ordinal(Integer.valueOf(ps.Installment_Sequence__c)));
        payload.put('due_amount', fmtAmount(ps.Total_Due_Amount__c));
        payload.putAll(getCrContactPayload(opp));
        payload.putAll(getFooterPayload(opp));
        payload.put('IMG_SIGN', null);   
        return payload;
    }

    // =====================================================================
    // Shared data
    // =====================================================================

    public static Opportunity getOpportunity(Id oppId) {
        List<Opportunity> opps = [
            SELECT Id, Name, Amount,Account.Business_Registraion_Number__c,Account.Place_Of_Registration__c,Account.Same_As_Permanent_Address__c,
                Account.Name,    Account.BillingStreet, Account.BillingCity, Account.BillingStateCode,  Account.BillingPostalCode, Account.BillingCountryCode,Account.BillingState, 
                Account.ShippingStreet, Account.ShippingCity ,Account.ShippingStateCode, Account.ShippingPostalCode, Account.ShippingState, Account.ShippingCountry, Account.ShippingCountryCode ,
                TotalOpportunityQuantity, SPA_Signed_Date__c,SPA_No__c,No_Of_Car_Parks__c,SPA_Attested_by__r.Name__c,Total_Amount_Excluding_Tax__c,Total_Amount_Including_Tax__c,
                Unit__c, Unit__r.Unit_Name_Code__c, Bank_Detail__c, Deposit_Due_Date__c, Deposit_Window_Days__c, Unit__r.Condominium_Unit_No__c, Unit__r.Deed_of_Transfer_Attested_By__r.Name__c,
                Unit__r.Deed_Of_Transfer_Date__c, Unit__r.Deed_Of_Transfer_No__c, Unit__r.East__c, Unit__r.Folio_Con_D__c, Unit__r.North__c,
                Unit__r.Share_Value__c, Unit__r.South__c, Unit__r.Stamp_Duty__c, Unit__r.Nadir_By__c, Unit__r.Super_Built_Up_Area_sq_ft__c,
                Unit__r.West__c, Unit__r.Zenith_By__c, Unit__r.Floor__r.Condominium_Floor_No__c, Unit__r.Floor__r.Block__c, Unit__r.Floor__r.Block__r.Block_Code__c,
                Unit__r.Floor__r.Block__r.Condominium_Block_No__c,Unit__r.Floor__r.Floor_No__c,Unit__r.Assessment_No__c,
                CS_Member__r.Name, CS_Member__r.Phone, CS_Member__r.MobilePhone,
                Project__r.Name, Project__r.Clause__c, Project__r.Part__c,Sales_Member__r.Name,Sales_Member__r.Street,Sales_Member__r.City,Sales_Member__r.State,
                Sales_Member__r.PostalCode,Sales_Member__r.Country,Sales_Member__r.Phone,Sales_Member__r.MobilePhone,Sales_Member__r.Email,
                Project__r.Email__c, Project__r.Phone__c, Project__r.Website__c,
                Project__r.Project_Location__Street__s, Project__r.Project_Location__City__s,
                Project__r.Project_Location__StateCode__s, Project__r.Project_Location__PostalCode__s,Project__r.Project_Assessment_No__c,
                Project__r.Project_Location__CountryCode__s, Project__r.Land_Registry_Area__c, Project__r.Grama_Niladari_Division__c,
                Project__r.Divisional_Secretary__c, Project__r.Condominium_Date__c, Project__r.Condominium_Plan_No__c,Project__r.Plan_No__c,Project__r.Plan_Date__c,
                Project__r.Company__r.Name, Project__r.Local_Authority__c, Project__r.Surveyor_Name__c,Project__r.Lot_No__c,Project__r.Land_Schedule__c,
                Project__r.Deed_of_Declaration_Attested_By__c, Project__r.Deed_of_Declaration_No__c,
                Project__r.Municipal_Council_Area__c, Project__r.Municipal_Council_Name__c, Project__r.Project_Area__c,
                Project__r.Project_Location__c, Project__r.Ward_No__c,Account.Phone,Account.Email__c,
                Project__r.Company__r.Registration_Number__c,Account.Customer_Type__c,Account.NIC_Number__c,Account.Passport__c,Account.Nationality__c,
                CurrencyIsoCode,  Cost_Sheet_Opportunity_Ref_No__c, Cost_Sheet_Shared_Count__c,
                Channel_Partner__r.Name, Referred_By__r.Name,Unit__r.UOM__c,
                Unit__r.Unit_Type__c, Unit__r.Unit_Layout_Series__c, Unit__r.Facing__c,
                Project__r.Project_Codes__c, Project__r.Cost_Sheet_Ref_No__c, Project__r.Cost_Sheet_Price_Validation_Period__c,
                Project__r.Possession__c
            FROM Opportunity
            WHERE Id = :oppId
            WITH SYSTEM_MODE LIMIT 1
        ];
        if (opps.isEmpty()) {
            throw new DocGenException('Opportunity was not found.');
        }
        return opps[0];
    }

    public static BankInfo getBankInfo(Opportunity opp) {
        BankInfo info = new BankInfo();

        if (opp.Bank_Detail__c != null) {
            List<Bank_Detail__c> bankDetails = [SELECT Id, Account_Holder_Name__c, Account_Number__c, Bank_Name__c, Branch_Name__c, Swift_Code__c FROM Bank_Detail__c WHERE Id = :opp.Bank_Detail__c WITH SYSTEM_MODE LIMIT 1];
            if (!bankDetails.isEmpty()) {
                Bank_Detail__c bd = bankDetails[0];
                info.accountName   = nvl(bd.Account_Holder_Name__c);
                info.accountNumber = nvl(bd.Account_Number__c);
                info.bankName      = nvl(bd.Bank_Name__c);
                info.swiftCode     = nvl(bd.Swift_Code__c);
                info.branchName    = nvl(bd.Branch_Name__c);
            }
            return info;
        }

        List<Escrow_Account__c> escrowAccounts = [SELECT Id, Name, Account_Number__c, Bank_Name__c, Branch_Name__c, Swift_Code__c FROM Escrow_Account__c WHERE Opportunity__c = :opp.Id AND Status__c = :true WITH SYSTEM_MODE ORDER BY Status__c DESC, CreatedDate DESC LIMIT 1];
        if (!escrowAccounts.isEmpty()) {
            Escrow_Account__c ea = escrowAccounts[0];
            info.accountName   = nvl(ea.Name);
            info.accountNumber = ea.Account_Number__c == null ? '' : ea.Account_Number__c.toPlainString();
            info.bankName      = nvl(ea.Bank_Name__c);
            info.swiftCode     = nvl(ea.Swift_Code__c);
            info.branchName    = nvl(ea.Branch_Name__c);
        }
        return info;
    }

    public static Map<String, Object> getFooterPayload(Opportunity opp) {
        Project__c prj = opp.Project__r;
        Company__c co  = prj == null ? null : prj.Company__r;

        String officeAddress = '';
        if (prj != null) {
            String stateLbl   = Utility.getLabelFromCode(prj.Project_Location__StateCode__s, Account.BillingStateCode);
            String countryLbl = Utility.getLabelFromCode(prj.Project_Location__CountryCode__s, Account.BillingCountryCode);
            officeAddress = joinNonBlank(new List<String>{
                prj.Project_Location__Street__s,
                prj.Project_Location__City__s,
                String.isNotBlank(stateLbl) ? stateLbl : prj.Project_Location__StateCode__s,
                prj.Project_Location__PostalCode__s,
                String.isNotBlank(countryLbl) ? countryLbl : prj.Project_Location__CountryCode__s
            }, ', ');
        }

        return new Map<String, Object>{
            'FooterCompanyName'        => co  == null ? '' : nvl(co.Name),
            'FooterRegistrationNumber' => co  == null ? '' : nvl(co.Registration_Number__c),
            'FooterEmail'              => prj == null ? '' : nvl(prj.Email__c),
            'FooterPhone'              => prj == null ? '' : nvl(prj.Phone__c),
            'FooterWebsite'            => prj == null ? '' : nvl(prj.Website__c),
            'FooterOfficeAddress'      => officeAddress,
            'IMG_LOGO'                 => getProjectLogoToken(opp)
        };
    }

    // Customer (account on the opportunity)
    public static Map<String, Object> getCustomerPayload(Opportunity opp) {
        String nic = s(opp.Account.NIC_Number__c);
        String passport = s(opp.Account.Passport__c);
        String nationality = s(opp.Account.Nationality__c);

        return new Map<String, Object>{
            'LetterDate'          => fmtLetterDate(Date.today()),
            'CustomerName'        => opp.Account.Name,
            'CustomerAddress'     => fmtAccountAddress(opp.Account),
            'PassportNumber'      => passport,
            'PassportNo'          => passport,
            'Nationality'         => nationality,
            'CustomerNationality' => nationality,
            'NicNo'               => nic,
            'NIC'                 => nic,
            'CustomerNicNo'       => nic,
            'CustomerEmail'       => s(opp.Account.Email__c),
            'CustomerPhone'       => s(opp.Account.Phone)
        };
    }

    // Shows the individual block or the company block depending on the account's customer type
    // private static Map<String, Object> getCustomerDetailSections(Opportunity opp) {
    //     String t = opp.Account.Customer_Type__c == null ? '' : String.valueOf(opp.Account.Customer_Type__c).toLowerCase();
    //     Boolean isCompany = t.contains('company') || t.contains('corporate') || t.contains('body');

    //     String address = fmtAccountAddress(opp.Account);

    //     // Individual block (tokens inside the loop read from this row)
    //     Map<String, Object> indRow = new Map<String, Object>{
    //         'CustomerName'         => nvl(opp.Account.Name),
    //         'CustomerAddress'      => address,
    //         'CommunicationAddress' => '',  
    //         'Nationality'          => s(opp.Account.Nationality__c),
    //         'NicNo'                => s(opp.Account.NIC_Number__c),
    //         'PassportNumber'       => s(opp.Account.Passport__c),
    //         'CustomerEmail'        => s(opp.Account.Email__c),
    //         'CustomerPhone'        => s(opp.Account.Phone)
    //     };

    //     // Company block
    //     Map<String, Object> coRow = new Map<String, Object>{
    //         'CustomerName'                => nvl(opp.Account.Name),
    //         'CustomerAddress'             => address,
    //         'CustomerPlaceOfRegistration' => '',   // TODO
    //         'CustomerRegistrationNumber'  => '',   // TODO
    //         'CommunicationAddress'        => '',   // TODO
    //         'CustomerEmail'               => s(opp.Account.Email__c),
    //         'CustomerPhone'               => s(opp.Account.Phone)
    //     };

    //     List<Map<String, Object>> individual = new List<Map<String, Object>>();
    //     List<Map<String, Object>> company    = new List<Map<String, Object>>();
    //     if (isCompany) { company.add(coRow); } else { individual.add(indRow); }

    //     return new Map<String, Object>{
    //         'IndividualSection' => individual,
    //         'CompanySection'    => company
    //     };
    // }
    private static void addRow(List<Map<String, Object>> rows, String label, String value) {
         if (String.isNotBlank(value)) {  
            rows.add(new Map<String, Object>{ 'Label' => label, 'Value' => value });
        }
    }

    // One list, filled according to the account's customer type
    private static Map<String, Object> getCustomerDetailSections(Opportunity opp) {
        String t = opp.Account.Customer_Type__c == null ? '' : String.valueOf(opp.Account.Customer_Type__c).toLowerCase();
        Boolean isCompany = t.contains('company') || t.contains('corporate') || t.contains('body');

        String address = fmtAccountAddress(opp.Account);
        String contactAddress = '';
        if (opp.Account.Same_As_Permanent_Address__c == false) {
            contactAddress = fmtshippingAccountAddress(opp.Account);
        }
        List<Map<String, Object>> rows = new List<Map<String, Object>>();

        if (isCompany) {
            addRow(rows, 'Name', nvl(opp.Account.Name));
            addRow(rows, 'Registered Address', address);
            addRow(rows, 'Place of Registration', nvl(opp.Account.Place_Of_Registration__c));
            addRow(rows, 'Registration No', nvl(opp.Account.Business_Registraion_Number__c));
            addRow(rows, 'Contact Details', s(opp.Account.Phone));      
            addRow(rows, 'Electronic Mail Address', s(opp.Account.Email__c));
            addRow(rows, 'Telephone No.', s(opp.Account.Phone)); 
        } else {
            addRow(rows, 'Name/s in full', nvl(opp.Account.Name));
            addRow(rows, 'Permanent Address', address);
            addRow(rows, 'Contact Address', contactAddress);
            addRow(rows, 'Nationality', s(opp.Account.Nationality__c));
            addRow(rows, 'NIC', s(opp.Account.NIC_Number__c));
            addRow(rows, 'Passport No', s(opp.Account.Passport__c));
            addRow(rows, 'Electronic Mail Address', s(opp.Account.Email__c));
            addRow(rows, 'Telephone No.', s(opp.Account.Phone));
        }

        return new Map<String, Object>{ 'CustomerDetails' => rows };
    }

    // Project / company details shared by all documents
    public static Map<String, Object> getProjectPayload(Opportunity opp) {
        Project__c prj = opp.Project__r;
        Company__c co  = prj == null ? null : prj.Company__r;
        String coName  = co == null ? '' : nvl(co.Name);

        return new Map<String, Object>{
            'ProjectName'           => prj == null ? '' : nvl(prj.Name),
            'CompanyName'           => coName,
            'ComapanyName'          => coName,   
            'CompanyRegNo'          => co == null ? '' : nvl(co.Registration_Number__c),
            'LocalAuthority'        => prj == null ? '' : s(prj.Local_Authority__c),
            'GramaNiladariDivision' => prj == null ? '' : s(prj.Grama_Niladari_Division__c),
            'DivisionSecretary'     => prj == null ? '' : s(prj.Divisional_Secretary__c),
            'SurveyorName'          => prj == null ? '' : s(prj.Surveyor_Name__c),
            'LandRegistry'          => prj == null ? '' : nvl(prj.Land_Registry_Area__c),
            'LandRegistryArea'      => prj == null ? '' : nvl(prj.Land_Registry_Area__c),
            'LandRegistryName'      => prj == null ? '' : nvl(prj.Land_Registry_Area__c),
            'ProjectArea'           => prj == null ? '' : s(prj.Project_Area__c),
            'WardNo'                => prj == null ? '' : s(prj.Ward_No__c),
            'MuncipalCouncilName'   => prj == null ? '' : s(prj.Municipal_Council_Name__c),
            'MuncipalCouncilArea'   => prj == null ? '' : s(prj.Municipal_Council_Area__c),
            'CondominiumPlanNo'     => prj == null ? '' : s(prj.Condominium_Plan_No__c),
            'CondominiumPlanDate'   => prj == null ? '' : s(prj.Condominium_Date__c),
            'DeclarationNo'         => prj == null ? '' : s(prj.Deed_of_Declaration_No__c),
            'DeclarationLawyer'     => prj == null ? '' : s(prj.Deed_of_Declaration_Attested_By__c),
            'LotNo'                 => prj == null ? '' : s(prj.Lot_No__c),
            'PlanNo'                => prj == null ? '' : s(prj.Plan_No__c),
            'PlanDate'              => prj == null ? '' : s(prj.Plan_Date__c),
            'LandSchedule'          => prj == null ? '' : s(prj.Land_Schedule__c),
            'ProjectAssessmentNo'   => prj == null ? '' : s(prj.Project_Assessment_No__c)
        };
    }

    // Opportunity / SPA details
    public static Map<String, Object> getOpportunityPayload(Opportunity opp) {
        Date spaDate = toDate(opp.SPA_Signed_Date__c);
        String spaLawyer = s(opp.SPA_Attested_by__r.Name__c);

        return new Map<String, Object>{
            'SpaNo'                 => s(opp.SPA_No__c),
            'spaNo'                 => s(opp.SPA_No__c),
            'SpaDate'               => s(spaDate),
            'spaDate'              => s(spaDate),
            'SPADATE' => spaDate == null ? '' :Datetime.newInstance(spaDate, Time.newInstance(0, 0, 0, 0)).format('dd MMMM yyyy').toUpperCase(),
            'SpaLawyer'             => spaLawyer,
            'SpaAttestedBy'         => spaLawyer,
            'SpaAttestedLawyer'     => spaLawyer,
            'SpaAttestedLawyerName' => spaLawyer,
            'spaLawyer'             => spaLawyer,
            // Deed of Assignment: "5th March" and the year words after "Two Thousand and"
            'SpaSignDateAndMonth'   => spaDate == null ? '' : ordinal(spaDate.day()) + ' ' + Datetime.newInstance(spaDate, Time.newInstance(0,0,0,0)).format('MMMM'),
            'SpaSignYear'           => spaDate == null ? '' : intToWords(spaDate.year() - 2000)
        };
    }

    // Unit details
    public static Map<String, Object> getUnitPayload(Opportunity opp) {
        Unit__c u = opp.Unit__r;
        String floorNo = (u == null || u.Floor__r == null) ? '' : s(u.Floor__r.Floor_No__c);
        String condominiumFloorNo = (u == null || u.Floor__r == null)  ? '' : s(u.Floor__r.Condominium_Floor_No__c);
        String towerNo = (u == null || u.Floor__r == null ||   u.Floor__r.Block__r == null) ? '' : s(u.Floor__r.Block__r.Condominium_Block_No__c);
        String condominiumBlockNo = (u == null || u.Floor__r == null ||  u.Floor__r.Block__r == null) ? '' : s(u.Floor__r.Block__r.Condominium_Block_No__c);
        String blockCode = (u == null || u.Floor__r == null || u.Floor__r.Block__r == null) ? '' : s(u.Floor__r.Block__r.Block_Code__c);
        Decimal sqFt = u == null ? null : u.Super_Built_Up_Area_sq_ft__c;
        Decimal sqM = sqFt == null ? null : (sqFt * 0.09290304).setScale(2);

        return new Map<String, Object>{
        'UnitNo'                => u == null ? '' : nvl(u.Unit_Name_Code__c),
        'UnitNumber'            => u == null ? '' : nvl(u.Unit_Name_Code__c),
        'UnitNameCode'          => u == null ? '' : nvl(u.Unit_Name_Code__c),
        'CondominiumUnitNo'     => u == null ? '' : nvl(u.Condominium_Unit_No__c),

        'FloorNo'               => floorNo,
        'FloorNumber'            => floorNo,
        'CondominiumFloorNo'    => condominiumFloorNo,
        'FloorNumberInWords'    => floorToWords(floorNo),

        'TowerNo'               => blockCode,
        'TowerName'             => blockCode, 
        'CondominiumTowerNo'    => towerNo,
        'CondominiumBlockNo'    => condominiumBlockNo,
        'BlockCode'             => blockCode,

        'FolioConD'            => u == null ? '' : s(u.Folio_Con_D__c),
        'ShareValue'           => u == null ? '' : s(u.Share_Value__c),
        'ShareValueInWords'    => u == null ? '' : decimalToWords(u.Share_Value__c),
        'UnitNorthBoundary'    => u == null ? '' : s(u.North__c),
        'UnitEastBoundary'     => u == null ? '' : s(u.East__c),
        'UnitSouthBoundary'    => u == null ? '' : s(u.South__c),
        'UnitWestBoundary'     => u == null ? '' : s(u.West__c),
        'UnitZenithBoundary'   => u == null ? '' : s(u.Zenith_By__c),
        'UnitNadirBoundary'    => u == null ? '' : s(u.Nadir_By__c),
        'UnitFloorArea'        => sqM == null ? '' : s(sqM),      // sq m (deed of transfer, offer form)
        'UnitFloorAreaInWords' => decimalToWords(sqM),
        'FloorUnitArea'        => sqFt == null ? '' : s(sqFt),    // sq ft (SPA)
        'superBuildUpArea'     => sqFt == null ? '' : s(sqFt),    // sq ft (assignment)
        'StampDuty'            => u == null ? '' : amt(u.Stamp_Duty__c),
        'AssessmentNo'         => u == null ? '' : s(u.Assessment_No__c),
        'DOTNo'                => u == null ? '' : s(u.Deed_Of_Transfer_No__c),
        'DOTDated'             => u == null ? '' : s(u.Deed_Of_Transfer_Date__c),
        'DOTAttestedBy'        => u == null ? '' : s(u.Deed_of_Transfer_Attested_By__r.Name__c)
        };
    }

    // Account address with state and country labels
    // private static String fmtAccountAddress(Account a) {
    //     if (a == null) { return ''; }
    //     String stateLbl   = Utility.getLabelFromCode(a.BillingStateCode, Account.BillingStateCode);
    //     String countryLbl = Utility.getLabelFromCode(a.BillingCountryCode, Account.BillingCountryCode);
    //     return joinNonBlank(new List<String>{
    //         a.BillingStreet,
    //         a.BillingCity,
    //         String.isNotBlank(stateLbl) ? stateLbl : a.BillingStateCode,
    //         a.BillingPostalCode,
    //         String.isNotBlank(countryLbl) ? countryLbl : a.BillingCountryCode
    //     }, ', ');
    // }
        private static String fmtAccountAddress(Account a) {
            if (a == null) { return ''; }
            String stateLbl = Utility.getStateLabel(a.BillingStateCode,a.BillingCountryCode,Account.BillingStateCode,Account.BillingCountryCode );
            String countryLbl = Utility.getLabelFromCode( a.BillingCountryCode,  Account.BillingCountryCode);

            return joinNonBlank(new List<String>{a.BillingStreet, a.BillingCity,
                String.isNotBlank(stateLbl) ? stateLbl : a.BillingStateCode,a.BillingPostalCode,
                String.isNotBlank(countryLbl) ? countryLbl  : a.BillingCountryCode }, ', ');
    }
     private static String fmtshippingAccountAddress(Account a) {
            if (a == null) { return ''; }
            String stateLbl = Utility.getStateLabel(a.ShippingStateCode,a.ShippingCountryCode,Account.ShippingStateCode,Account.ShippingCountryCode );
            String countryLbl = Utility.getLabelFromCode( a.ShippingCountryCode,  Account.ShippingCountryCode);

            return joinNonBlank(new List<String>{a.ShippingStreet, a.ShippingCity,
                String.isNotBlank(stateLbl) ? stateLbl : a.ShippingStateCode,a.ShippingPostalCode,
                String.isNotBlank(countryLbl) ? countryLbl  : a.ShippingCountryCode }, ', ');
    }
   // ["A"] -> "A"; ["A","B"] -> "A and B"; ["A","B","C"] -> "A, B and C"
        private static String joinWithAnd(List<String> items) {
            if (items == null || items.isEmpty()) { return ''; }
            if (items.size() == 1) { return items[0]; }
            List<String> head = new List<String>();
            for (Integer i = 0; i < items.size() - 1; i++) { head.add(items[i]); }
            return String.join(head, ', ') + ' and ' + items[items.size() - 1];
        }
    // New buyers from Applicant__c: any number of records, primary first, then oldest first
        public static Map<String, Object> getApplicantPayload(Id oppId) {
            List<Applicant__c> apps = [
                 SELECT Id, Account__r.Name, Account__r.NIC_Number__c, Account__r.BillingStreet,  Account__r.BillingCity, Account__r.BillingStateCode, 
                  Account__r.BillingPostalCode, Account__r.BillingCountryCode
                FROM Applicant__c  WHERE Opportunity__c = :oppId AND Account__c != null  WITH SYSTEM_MODE ORDER BY IsPrimary__c DESC, CreatedDate ASC  LIMIT 50 ];

            List<String> names = new List<String>();
            List<String> introParts = new List<String>();
            List<String> addresses = new List<String>();
            List<Map<String, Object>> rows = new List<Map<String, Object>>();
            Boolean sameAddress = true;

            for (Applicant__c ap : apps) {
                Account acc = ap.Account__r;
                String name = nvl(acc.Name);
                String nic  = s(acc.NIC_Number__c);
                String addr = fmtAccountAddress(acc);

                if (!addresses.isEmpty() && addr != addresses[0]) { sameAddress = false; }
                names.add(name);
                addresses.add(addr);
                introParts.add(name + ' (holder of National Identity Card No. ' + nic + ')');

                rows.add(new Map<String, Object>{
                    'BuyerName' => name, 'BuyerNicNo' => nic, 'BuyerAddress' => addr
                });
            }

            // "A (holder of ...) and B (holder of ...) both of <address>"
            String intro = '';
            if (!apps.isEmpty()) {
                if (sameAddress) {
                    String together = apps.size() == 1 ? '' : (apps.size() == 2 ? 'both ' : 'all ');
                    intro = joinWithAnd(introParts) + ' ' + together + 'of ' + addresses[0];
                } else {
                    List<String> withAddr = new List<String>();
                    for (Integer i = 0; i < introParts.size(); i++) {
                        withAddr.add(introParts[i] + ' of ' + addresses[i]);
                    }
                    intro = joinWithAnd(withAddr);
                }
            }

            String first  = names.size() > 0 ? names[0] : '';
            String second = names.size() > 1 ? names[1] : '';

            return new Map<String, Object>{
                'NewBuyersIntro'     => intro,                  // third-part paragraph
                'NewBuyerNames'      => joinWithAnd(names),     // "A", "A and B", "A, B and C"
                'NewBuyers'          => rows,                   // for loops, one row per buyer
                'NewBuyerName'       => first,
                'NewBuyerNicNo'      => rows.size() > 0 ? rows[0].get('BuyerNicNo') : '',
                'NewBuyerAddress'    => addresses.size() > 0 ? addresses[0] : '',
                'NewBuyeraddress'    => addresses.size() > 0 ? addresses[0] : '',
                'SecondNewBuyerName' => second,
                'SecondNewBuyerNicNo' => rows.size() > 1 ? rows[1].get('BuyerNicNo') : ''
            };
        }

        public static Map<String, Object> getCrContactPayload(Opportunity opp) {
            User cs = opp.CS_Member__r;
            String primaryName = cs == null ? '' : nvl(cs.Name);
            String primaryNumber = cs == null ? '' : (String.isNotBlank(cs.Phone) ? cs.Phone : nvl(cs.MobilePhone));
            String primaryPhoneKey = primaryNumber.replaceAll('[^0-9]', '');
            Set<String> usedNames = new Set<String>();
            Set<String> usedNumbers = new Set<String>();

            if (String.isNotBlank(primaryName)) {
                usedNames.add(primaryName.trim().toLowerCase());
            }
            if (String.isNotBlank(primaryPhoneKey)) {
                usedNumbers.add(primaryPhoneKey);
            }
            String alternateName1 = '';
            String alternateNumber1 = '';
            String alternateName2 = '';
            String alternateNumber2 = '';
            List<Assignment_Group__c> groups = [SELECT Id FROM Assignment_Group__c
                WHERE Project__c = :opp.Project__c
                AND Supported_Sobject__c = 'Opportunity'
                AND Type__c = 'Sales' WITH SYSTEM_MODE LIMIT 1  ];

            if (!groups.isEmpty()) {

                List<Assignment_Group_Member__c> members = [
                    SELECT Id, Group_Member__c, Group_Member__r.Name, Group_Member__r.Phone,Group_Member__r.MobilePhone
                    FROM Assignment_Group_Member__c
                    WHERE Assignment_Group__c = :groups[0].Id
                    AND Active__c = true
                    WITH SYSTEM_MODE ORDER BY CreatedDate ASC
                ];

                for (Assignment_Group_Member__c member : members) {
                    User memberUser = member.Group_Member__r;
                    if (memberUser == null) {
                        continue;
                    }
                    String memberName = nvl(memberUser.Name);
                    String memberNumber = String.isNotBlank(memberUser.Phone) ? memberUser.Phone   : nvl(memberUser.MobilePhone);

                    String nameKey = memberName.trim().toLowerCase();
                    String phoneKey = memberNumber.replaceAll('[^0-9]', '');
                    if (String.isBlank(memberName) ||  String.isBlank(phoneKey) || usedNames.contains(nameKey) || usedNumbers.contains(phoneKey)) {
                        continue;
                    }

                    if (String.isBlank(alternateName1)) {
                        alternateName1 = memberName;
                        alternateNumber1 = memberNumber;
                    } else if (String.isBlank(alternateName2)) {
                        alternateName2 = memberName;
                        alternateNumber2 = memberNumber;
                    } else {
                        break;
                    }

                    usedNames.add(nameKey);
                    usedNumbers.add(phoneKey);
                }
            }

            return new Map<String, Object>{
                'CRContactName'       => primaryName,
                'CRContactNumber'     => primaryNumber,
                'CRAlternateName1'    => alternateName1,
                'CRAlternateNumber1'  => alternateNumber1,
                'CRAlternateName2'    => alternateName2,
                'CRAlternateNumber2'  => alternateNumber2
            };
        }
    //vaccant possession letter
    private static Map<String, Object> vacantPossessionPayload(Id oppId) {
            Opportunity opp = getOpportunity(oppId);
            Map<String, Object> footer = getFooterPayload(opp);

            Map<String, Object> payload = new Map<String, Object>();
            payload.putAll(getCustomerPayload(opp));
            payload.putAll(getProjectPayload(opp));
            payload.putAll(getUnitPayload(opp));
            payload.put('CompanyAddress', footer.get('FooterOfficeAddress'));
            payload.putAll(getCrContactPayload(opp));

            List<User> ccoUsers = [SELECT Id, Name, Title FROM User WHERE UserRole.Name = 'Chief Commercial Officer' AND IsActive = true WITH SYSTEM_MODE ORDER BY LastModifiedDate DESC LIMIT 1];
            payload.put('CCOName', ccoUsers.isEmpty() ? '' : nvl(ccoUsers[0].Name));
            payload.put('CCODesignation', ccoUsers.isEmpty() ? '' : nvl(ccoUsers[0].Title));
            return payload;
        }
    // =====================================================================
    // Deeds and agreements
    // =====================================================================

    private static Map<String, Object> deedOfTransferPayload(Id oppId, Id lawyerId) {
        Lawyer_Detail__c lw = getLawyer(lawyerId);
        Opportunity opp = getOpportunity(oppId);
        Project__c prj = opp.Project__r;
        Unit__c u = opp.Unit__r;

        Date deedDate = u == null ? null : toDate(u.Deed_Of_Transfer_Date__c);
        if (deedDate == null) { deedDate = Date.today(); }

        Map<String, Object> payload = new Map<String, Object>();
        payload.putAll(getCustomerPayload(opp));
        payload.putAll(getProjectPayload(opp));
        payload.putAll(getOpportunityPayload(opp));
        payload.putAll(getUnitPayload(opp));
        payload.putAll(getLawyerPayload(lw));

        // payload.put('TotalLineItem', s(opp.TotalOpportunityQuantity));

        // Price
        payload.put('PurchasePrice', amt(opp.Total_Amount_Including_Tax__c));
        payload.put('PurchasePriceInWords', amountToWords(opp.Total_Amount_Including_Tax__c));

        // {{#TableA}} ... {{/TableA}}  (parking parcels)
        String landRegistry = prj == null ? '' : nvl(prj.Land_Registry_Area__c);
        List<Map<String, Object>> tableA = new List<Map<String, Object>>();
        List<String> parcelNos = new List<String>();

        for (Parking__c pk : getParkings(opp)) {
            Map<String, Object> row = new Map<String, Object>();
            row.put('AccessoryParcelNo',       nvl(pk.Accessory_Parcel_No__c));
            row.put('ParkingNorthBoundary',    nvl(pk.North_By__c));
            row.put('ParkingEastBoundary',     nvl(pk.East_By__c));
            row.put('ParkingSouthBoundary',    nvl(pk.South_By__c));
            row.put('ParkingWestBoundary',     nvl(pk.West_By__c));
            row.put('ParkingZenithBoundary',   nvl(pk.Zenith_By__c));
            row.put('ParkingNadirBoundary',    nvl(pk.Nadir_By__c));
            row.put('ParkingFolioConD',        nvl(pk.Folio_Con_D__c));
            row.put('ParkingFloorArea',        nvl(pk.Floor_Area__c));  
           row.put('ParkingFloorAreaInWords', decimalToWords(pk.Floor_Area__c));
            row.put('LandRegistryArea',        landRegistry);  
            tableA.add(row);
            if (String.isNotBlank(pk.Accessory_Parcel_No__c)) { parcelNos.add(pk.Accessory_Parcel_No__c); }
        }
        payload.put('TableA', tableA);
        payload.put('AccessoryParcelNo', String.join(parcelNos, ', '));
        payload.put('TotalLineItem', s(tableA.size() + 1));
        // Execution date
        payload.put('DateInWords', DAY_WORDS[deedDate.day()]);
        payload.put('Date',        ordinal(deedDate.day()));
        payload.put('Month',       Datetime.newInstance(deedDate, Time.newInstance(0,0,0,0)).format('MMMM'));
        payload.put('YearInWords', intToWords(deedDate.year()));
        payload.put('Year',        String.valueOf(deedDate.year()));

        return payload;
    }
    

    private static Map<String, Object> addendumToSpaPayload(Id oppId, Id lawyerId) {
        Lawyer_Detail__c lw = getLawyer(lawyerId);
        Opportunity opp = getOpportunity(oppId);

        Map<String, Object> payload = new Map<String, Object>();
        payload.putAll(getCustomerPayload(opp));
        payload.putAll(getProjectPayload(opp));
        payload.putAll(getOpportunityPayload(opp));
        payload.putAll(getUnitPayload(opp));
        payload.putAll(getApplicantPayload(oppId));
        payload.putAll(getLawyerPayload(lw));

        // Tax records decide paragraph 5
        List<Cost_Sheet_Payment_Schedule__c> taxes = [
            SELECT Id, Agreement_Value__c
            FROM Cost_Sheet_Payment_Schedule__c
            WHERE Opportunity__c = :oppId
            WITH SYSTEM_MODE ORDER BY CreatedDate ASC
        ];

       payload.put('PurchasePrice', amt(opp.Total_Amount_Including_Tax__c));
        payload.put('PurchasePriceInWords', amountToWords(opp.Total_Amount_Including_Tax__c));

        List<Map<String, Object>> adj = new List<Map<String, Object>>();
        if (taxes.size() >= 2) {
            Decimal adjusted = taxes[taxes.size() - 1].Agreement_Value__c;
            adj.add(new Map<String, Object>{
                'ParaNo'                  => '5',
                'TaxAdjustedPriceInWords' => amountToWords(adjusted),
                'TaxAdjustedPriceI'       => amt(adjusted)
            });
        }
        payload.put('AdjustedPriceSection', adj);
        payload.put('NextParaNo', taxes.size() >= 2 ? '6' : '5');

        payload.put('SIGNATORYNAME', '');   
        payload.put('CustomerNmae', payload.get('CustomerName'));   
        Date todayDate = Date.today();
        payload.put('DateInWords', DAY_WORDS[todayDate.day()]);
        payload.put('Date',        ordinal(todayDate.day()));
        payload.put('Month',       Datetime.newInstance(todayDate, Time.newInstance(0,0,0,0)).format('MMMM'));
        payload.put('YearInWords', intToWords(todayDate.year()));
        payload.put('Year',        String.valueOf(todayDate.year()));
        return payload;
    }

    // OL/TRZ/26/000001: OL fixed, project code, 2-digit year, 6-digit counter per project per year
    private static String generateOfferRefNo(Id projectId) {
        if (projectId == null) {
            throw new DocGenException('No Project is linked to this Opportunity, so a reference number cannot be generated.');
        }

        List<Project__c> rows = [
            SELECT Id, Project_Codes__c, For_Ref_No__c
            FROM Project__c
            WHERE Id = :projectId
            WITH SYSTEM_MODE LIMIT 1
            FOR UPDATE
        ];
        if (rows.isEmpty()) {
            throw new DocGenException('Project was not found.');
        }
        Project__c prj = rows[0];

        if (String.isBlank(prj.Project_Codes__c)) {
            throw new DocGenException('Project Code is missing on the Project.');
        }

        String yy = String.valueOf(Date.today().year()).right(2);

        Integer seq = 0;
        String last = prj.For_Ref_No__c;
        if (String.isNotBlank(last) && last.contains('/')) {
            List<String> parts = last.split('/');
            if (parts.size() == 2 && parts[0].trim() == yy && parts[1].trim().isNumeric()) {
                seq = Integer.valueOf(parts[1].trim());
            }
        }
        seq++;

        String refPart = yy + '/' + String.valueOf(seq).leftPad(6, '0');
        prj.For_Ref_No__c = refPart;
        update as system prj;

        return 'OL/' + prj.Project_Codes__c.trim() + '/' + refPart;
    }

    private static Map<String, Object> callForOffersPayload(Id oppId) {
        Opportunity opp = getOpportunity(oppId);
        // The cost sheet the letter quotes: the one picked at Negotiation, else the finalised one.
        Boolean negotiation = offerCostSheetId != null;
        Cost_Sheet__c sheet = offerLetterCostSheet(oppId);
        if (sheet != null && sheet.Unit__c != null && sheet.Unit__c != opp.Unit__c) {
            useUnit(opp, sheet.Unit__c);
        }
        BankInfo bank = getBankInfo(opp);
        Integer unitCount = 0;

        if (opp.Project__c != null) {
            unitCount = [
                SELECT COUNT()
                FROM Unit__c
                WHERE Floor__r.Block__r.Project__c = :opp.Project__c WITH SYSTEM_MODE
            ];
        }

        Integer dueDays = 5;
        Date dueDate = Date.today().addDays(dueDays);

        Map<String, Object> footer = getFooterPayload(opp);

        Map<String, Object> payload = new Map<String, Object>();
        payload.putAll(getCustomerPayload(opp));
        payload.putAll(getProjectPayload(opp));
        payload.putAll(getUnitPayload(opp));
        payload.putAll(getCrContactPayload(opp));
        payload.putAll(footer);
        // Sales Member / Offeror details
        User salesMember = opp.Sales_Member__r;

        String salesMemberAddress = '';

        if (salesMember != null) {
            salesMemberAddress = joinNonBlank( new List<String>{
                    salesMember.Street, salesMember.City, salesMember.State,salesMember.PostalCode,salesMember.Country
                },
                ', '
            );
        }

        String salesMemberPhone = '';
        if (salesMember != null) {
            salesMemberPhone = String.isNotBlank(salesMember.Phone)  ? salesMember.Phone : nvl(salesMember.MobilePhone);
        }

        payload.put('SalesMemberName',salesMember == null ? '' : nvl(salesMember.Name));
        payload.put('SalesMemberAddress', salesMemberAddress);
        payload.put('SalesMemberPhn', salesMemberPhone);
        payload.put('SalesMemberEmail', salesMember == null ? '' : nvl(salesMember.Email));

        payload.put('CompanyAddress', footer.get('FooterOfficeAddress'));
        payload.put('ProjectAddress', footer.get('FooterOfficeAddress'));
        payload.put('UnitCount', String.valueOf(unitCount));

        payload.put('ListPrice', amt(sheet != null ? sheet.Total_Pricing_Value_Excluding_Tax__c : opp.Total_Amount_Excluding_Tax__c));
        payload.put('PurchasePrice', amt(sheet != null ? sheet.Total_Pricing_Value__c : opp.Total_Amount_Including_Tax__c));

        // Bank
        payload.put('BankAccountType', opp.Bank_Detail__c != null ? 'Bank' : 'Escrow');
        payload.put('BankAccountName', bank.accountName);
        payload.put('BankAccountNumber', bank.accountNumber);
        payload.put('BankName', bank.bankName);
        payload.put('BankDetails', bank.bankName);
        payload.put('SwiftCode', bank.swiftCode);

        // Deadlines / booking
        payload.put('DocumentSubmissionDueDays', String.valueOf(dueDays));
        payload.put('DocumentSubmissionDueDate', fmtDate(dueDate)); // need to change 5 day from offerlettergeneration day
       
       payload.put('RefNo', generateOfferRefNo(opp.Project__c));
        payload.putAll(getCustomerDetailSections(opp));
        List<Payment_Schedule__c> paymentSchedules = [
            SELECT Id, Total_Amount_Inclusive_Of_Tax__c
            FROM Payment_Schedule__c
            WHERE Opportunity__c = :opp.Id
            WITH SYSTEM_MODE ORDER BY Installment_Sequence__c ASC NULLS LAST, CreatedDate ASC
            LIMIT 1
        ];

        String bookingAmount = '';

        if (!paymentSchedules.isEmpty() &&
            paymentSchedules[0].Total_Amount_Inclusive_Of_Tax__c != null) {
            bookingAmount = String.valueOf(
                paymentSchedules[0].Total_Amount_Inclusive_Of_Tax__c
            );
        }

        List<Payment_Schedule__c> sheetRows = negotiation ? costSheetScheduleRows(sheet.Id) : null;
        if (negotiation) {
            // Nothing is generated for the booking yet: the payment schedule is worked out from the cost sheet.
            Payment_Schedule__c first = sheetRows.isEmpty() ? null : sheetRows[0];
            bookingAmount = first == null ? '' : String.valueOf(nzd(first.Agreement_Value__c) + nzd(first.Tax_Amount__c));
        }
        payload.put('BookingAmount', bookingAmount);
         payload.put('bookingAmount', bookingAmount);
        // The deposit due date stamped when the letter issued, and the window it came from (SW 11.3, 12.4a).
        // A Negotiation letter has no due date yet: only the project's window.
        Decimal window = opp.Deposit_Window_Days__c;
        if (window == null && opp.Project__c != null) {
            window = [SELECT Deposit_Collection_Threshold__c FROM Project__c WHERE Id = :opp.Project__c WITH SYSTEM_MODE LIMIT 1].Deposit_Collection_Threshold__c;
        }
        payload.put('DepositDueDate', opp.Deposit_Due_Date__c == null ? '' : fmtDate(opp.Deposit_Due_Date__c));
        payload.put('DepositDueDays', window == null ? '' : String.valueOf(window.intValue()));

        // Signatory
        List<User> ccoUsers = [
            SELECT Id, Name, Title FROM User
            WHERE UserRole.Name = 'Chief Commercial Officer' AND IsActive = true
            WITH SYSTEM_MODE ORDER BY LastModifiedDate DESC LIMIT 1
        ];
        payload.put('CCOName',        ccoUsers.isEmpty() ? '' : nvl(ccoUsers[0].Name));
        payload.put('CCODesignation', ccoUsers.isEmpty() ? '' : nvl(ccoUsers[0].Title));
        payload.put('CCOComapanyName', payload.get('CompanyName'));
        payload.put('CCOCompanyName',  payload.get('CompanyName'));

        payload.put('TableA', negotiation ? scheduleRows(sheetRows) : getPaymentScheduleRows(oppId, true));
        System.debug('IMG_LOGO is ' + (payload.get('IMG_LOGO') == null ? 'NULL' : 'SET'));
        return payload;
    }

    /** The Negotiation letter's cost sheet, else the booking's finalised one; null when neither. */
    private static Cost_Sheet__c offerLetterCostSheet(Id oppId) {
        List<Cost_Sheet__c> found = offerCostSheetId != null
            ? [SELECT Id, Name, Unit__c, Total_Pricing_Value__c, Total_Pricing_Value_Excluding_Tax__c
               FROM Cost_Sheet__c WHERE Id = :offerCostSheetId WITH SYSTEM_MODE LIMIT 1]
            : [SELECT Id, Name, Unit__c, Total_Pricing_Value__c, Total_Pricing_Value_Excluding_Tax__c
               FROM Cost_Sheet__c WHERE Opportunity__c = :oppId AND finalize_CostSheet__c = true
               WITH SYSTEM_MODE ORDER BY LastModifiedDate DESC LIMIT 1];
        return found.isEmpty() ? null : found[0];
    }

    /** Puts the cost sheet's unit on the booking in memory, with the fields getUnitPayload reads. */
    private static void useUnit(Opportunity opp, Id unitId) {
        List<Unit__c> units = [
            SELECT Id,Unit_Type__c, Unit_Layout_Series__c,Facing__c,UOM__c, Unit_Name_Code__c, Condominium_Unit_No__c, Assessment_No__c, Deed_of_Transfer_Attested_By__r.Name__c,
                   Deed_Of_Transfer_Date__c, Deed_Of_Transfer_No__c, East__c, North__c, South__c, West__c,
                   Folio_Con_D__c, Nadir_By__c, Zenith_By__c, Share_Value__c, Stamp_Duty__c, Super_Built_Up_Area_sq_ft__c,
                   Floor__r.Floor_No__c, Floor__r.Condominium_Floor_No__c, Floor__r.Block__c,
                   Floor__r.Block__r.Block_Code__c, Floor__r.Block__r.Condominium_Block_No__c
            FROM Unit__c WHERE Id = :unitId WITH SYSTEM_MODE LIMIT 1
        ];
        if (!units.isEmpty()) {
            opp.Unit__c = unitId;
            opp.putSObject('Unit__r', units[0]);
        }
    }

    /** The payment schedule a cost sheet would generate (FinaliseCostSheetController's preview), in sequence. */
    private static List<Payment_Schedule__c> costSheetScheduleRows(Id costSheetId) {
        List<Payment_Schedule__c> rows = FinaliseCostSheetController.generatePaymentSchedulePreview(costSheetId);
        List<Payment_Schedule__c> sorted = new List<Payment_Schedule__c>();
        for (Payment_Schedule__c row : rows) {
            Integer at = sorted.size();
            for (Integer i = 0; i < sorted.size(); i++) {
                if (nzd(row.Installment_Sequence__c) < nzd(sorted[i].Installment_Sequence__c)) {
                    at = i;
                    break;
                }
            }
            if (at == sorted.size()) {
                sorted.add(row);
            } else {
                sorted.add(at, row);
            }
        }
        return sorted;
    }

    private static List<Map<String, Object>> scheduleRows(List<Payment_Schedule__c> rows) {
        List<Map<String, Object>> result = new List<Map<String, Object>>();
        for (Payment_Schedule__c ins : rows) {
            result.add(new Map<String, Object>{
                'PaymentScheduleName' => nvl(ins.Name),
                'InstallmentDate' => '',
                'Percentage' => ins.Installment__c == null ? '' : fmtPercent(ins.Installment__c) + '%'
            });
        }
        return result;
    }

    private static Decimal nzd(Decimal value) {
        return value == null ? 0 : value;
    }

    private static Map<String, Object> deedOfAssignmentPayload(Id oppId, Id lawyerId) {
        Lawyer_Detail__c lw = getLawyer(lawyerId);
        Opportunity opp = getOpportunity(oppId);

        Date today = Date.today();
        String monthName = Datetime.newInstance(today, Time.newInstance(0,0,0,0)).format('MMMM');

        Map<String, Object> payload = new Map<String, Object>();
        payload.putAll(getCustomerPayload(opp));
        payload.putAll(getProjectPayload(opp));
        payload.putAll(getOpportunityPayload(opp));
        payload.putAll(getUnitPayload(opp));
        payload.putAll(getApplicantPayload(oppId));
        payload.putAll(getLawyerPayload(lw));

        // Assignor (current customer)
        payload.put('AccountName',    payload.get('CustomerName'));
        payload.put('Accountaddress', payload.get('CustomerAddress'));

        // "6th day of December 2026"
        putExecutionDate(payload, today);
        payload.put('currentDate', ordinal(today.day()) + ' day of ' + monthName + ' ' + today.year());
        return payload;
    }

    private static Map<String, Object> deedOfCancellationPayload(Id oppId, Id lawyerId) {
        Lawyer_Detail__c lw = getLawyer(lawyerId);
        Opportunity opp = getOpportunity(oppId);
        Payment_Schedule__c ps = getDueSchedule(oppId);

        Map<String, Object> payload = new Map<String, Object>();
        payload.putAll(getCustomerPayload(opp));
        payload.putAll(getProjectPayload(opp));
        payload.putAll(getOpportunityPayload(opp));
        payload.putAll(getUnitPayload(opp));
        payload.putAll(getLawyerPayload(lw));

        payload.put('SpaClause', '');   // TODO: SPA clause field

        payload.put('DefaultedAmount', fmtPercent(getCumulativePercent(oppId, ps)));
        payload.put('DueDate', fmtDate(ps.Due_Date__c));

        putExecutionDate(payload, Date.today());
        return payload;
    }

    private static Map<String, Object> spaPayload(Id oppId, Id lawyerId) {
        Lawyer_Detail__c lw = getLawyer(lawyerId);
        Opportunity opp = getOpportunity(oppId);

        Date spaDate =Date.today();
        String spaWords = dateInWords(spaDate);

        Map<String, Object> payload = new Map<String, Object>();
        payload.putAll(getCustomerPayload(opp));
        payload.putAll(getProjectPayload(opp));
        payload.putAll(getOpportunityPayload(opp));
        payload.putAll(getUnitPayload(opp));
        payload.putAll(getLawyerPayload(lw));
        putExecutionDate(payload, Date.today());

        // Dates
        payload.put('SpaDateInWords', spaWords);
        payload.put('SPASignDateInWords', spaWords);

        payload.put('NoOfCarParks', opp.No_Of_Car_Parks__c == null ? '' : String.valueOf(opp.No_Of_Car_Parks__c));

        payload.put('PurchasePrice', amt(opp.Total_Amount_Including_Tax__c));
        payload.put('PurchasePriceInWords', amountToWords(opp.Total_Amount_Including_Tax__c));

        payload.put('SIGNATORYNAME', '');   // TODO: company signatory

        payload.put('TableA', getPaymentScheduleRows(oppId, false));
        return payload;
    }

    // {{#TableA}} rows for the instalment schedule
    private static List<Map<String, Object>> getPaymentScheduleRows(Id oppId, Boolean withPercentSign) {
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        for (Payment_Schedule__c ins : [
            SELECT Id, Name, Due_Date__c, Installment__c
            FROM Payment_Schedule__c
            WHERE Opportunity__c = :oppId
            WITH SYSTEM_MODE ORDER BY CreatedDate ASC
        ]) {
            Map<String, Object> row = new Map<String, Object>();
            row.put('PaymentScheduleName', nvl(ins.Name));
            row.put('InstallmentDate',     fmtDate(ins.Due_Date__c));
            row.put('Percentage', ins.Installment__c == null ? '' : fmtPercent(ins.Installment__c) + (withPercentSign ? '%' : ''));
            rows.add(row);
        }
        return rows;
    }

    // Execution date tokens, reusable by any deed
    private static void putExecutionDate(Map<String, Object> payload, Date d) {
        String monthName = Datetime.newInstance(d, Time.newInstance(0,0,0,0)).format('MMMM');
        payload.put('DateInWords',  DAY_WORDS[d.day()]);
        payload.put('Date',         ordinal(d.day()));
        payload.put('monthInWords', monthName);
        payload.put('Month',        monthName);
        payload.put('YearInWords',  intToWords(d.year()));
        payload.put('Years',        String.valueOf(d.year()));
        payload.put('Year',         String.valueOf(d.year()));
    }

    private static String dateInWords(Date d) {
        if (d == null) { return ''; }

        String month = Datetime.newInstance(d, Time.newInstance(0,0,0,0)).format('MMMM');
        String dayWords = DAY_WORDS[d.day()];

        Integer rem = d.year() - 2000;
        String yearWords = 'Two Thousand' + (rem > 0 ? ' ' + below1000(rem).replace(' and ', ' ') : '');

        return dayWords + ' (' + ordinal(d.day()) + ') day of ' + month + ' '
            + yearWords + ' (' + d.year() + ')';
    }

    private static String floorToWords(String floorNo) {
        if (String.isBlank(floorNo)) { return ''; }
        try {
            Integer n = Integer.valueOf(floorNo.trim());
            if (n >= 1 && n <= 31) { return DAY_WORDS[n]; }
        } catch (Exception e) { }
        return floorNo;
    }

    private static Date getLastLateInterestDate(Id paymentScheduleId) {
        List<Late_Interest__c> li = [SELECT CreatedDate FROM Late_Interest__c WHERE Payment_Schedule__c = :paymentScheduleId WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 1];
        return li.isEmpty() ? null : li[0].CreatedDate.date();
    }

    // =====================================================================
    // Formatting helpers
    // =====================================================================

    private static String fmtAmount(Decimal d) {
        return d == null ? '' : d.setScale(2).format();
    }

    public static String nvl(String value) {
        return value == null ? '' : value;
    }

    private static String fmtLetterDate(Date d) {
        return d == null ? '' : Datetime.newInstance(d, Time.newInstance(0, 0, 0, 0)).format('dd MMM yyyy').toUpperCase();
    }

    private static String fmtDate(Date d) {
        return d == null ? '' : Datetime.newInstance(d, Time.newInstance(0, 0, 0, 0)).format('dd MMMM yyyy');
    }

    private static String fmtPercent(Decimal p) {
        return p == null ? '' : p.stripTrailingZeros().toPlainString();
    }

    private static String ordinal(Integer n) {
        Integer m100 = Math.mod(n, 100);
        Integer m10 = Math.mod(n, 10);
        String suffix = (m100 >= 11 && m100 <= 13) ? 'th'
                      : (m10 == 1) ? 'st'
                      : (m10 == 2) ? 'nd'
                      : (m10 == 3) ? 'rd' : 'th';
        return String.valueOf(n) + suffix;
    }

    private static String countryName(String isoCode) {
        if (String.isBlank(isoCode)) { return ''; }
        for (Schema.PicklistEntry pe : Schema.Account.BillingCountryCode.getDescribe().getPicklistValues()) {
            if (pe.getValue() == isoCode) { return pe.getLabel(); }
        }
        return isoCode;
    }

    private static String joinNonBlank(List<String> parts, String sep) {
        List<String> out = new List<String>();
        for (String p : parts) {
            if (String.isNotBlank(p)) { out.add(p); }
        }
        return String.join(out, sep);
    }

    private static String s(Object o) {
        if (o == null) { return ''; }
        if (o instanceof Date) { return fmtDate((Date) o); }
        if (o instanceof Decimal) { return ((Decimal) o).stripTrailingZeros().toPlainString(); }
        return String.valueOf(o);
    }

    private static String amt(Object o) {
        return o instanceof Decimal ? fmtAmount((Decimal) o) : s(o);
    }

    private static Date toDate(Object o) {
        if (o instanceof Date) { return (Date) o; }
        if (o instanceof Datetime) { return ((Datetime) o).date(); }
        return null;
    }

    // =====================================================================
    // Images
    // =====================================================================

    private static Id findFileId(Id parentId, String titleLike) {
        if (parentId == null) { return null; }
        List<ContentDocumentLink> links = [SELECT ContentDocumentId FROM ContentDocumentLink WHERE LinkedEntityId = :parentId AND ContentDocument.Title LIKE :titleLike WITH SYSTEM_MODE ORDER BY ContentDocument.CreatedDate DESC LIMIT 1];
        return links.isEmpty() ? null : links[0].ContentDocumentId;
    }

    private static Map<String, Object> imageToken(Id contentDocumentId, Integer width, Integer height) {
        if (contentDocumentId == null) { return null; }
        return new Map<String, Object>{
            'src' => String.valueOf(contentDocumentId), 'width' => width, 'height' => height
        };
    }

    private static Integer hexInt(String hex, Integer byteOffset, Integer nBytes) {
        Integer v = 0;
        for (Integer k = byteOffset * 2; k < (byteOffset + nBytes) * 2; k++) {
            v = v * 16 + '0123456789abcdef'.indexOf(hex.substring(k, k + 1));
        }
        return v;
    }

    // returns {width, height} for PNG or JPEG, else null
    private static List<Integer> imageSize(Blob b) {
        String h = EncodingUtil.convertToHex(b);
        Integer len = h.length() / 2;
        if (h.startsWith('89504e47') && len >= 24) {
            return new List<Integer>{ hexInt(h, 16, 4), hexInt(h, 20, 4) };
        }
        if (h.startsWith('ffd8')) {
            Integer i = 2;
            while (i + 9 < len) {
                if (hexInt(h, i, 1) != 255) { i++; continue; }
                Integer m = hexInt(h, i + 1, 1);
                if (m == 255) { i++; continue; }
                if (m >= 192 && m <= 207 && m != 196 && m != 200 && m != 204) {
                    return new List<Integer>{ hexInt(h, i + 7, 2), hexInt(h, i + 5, 2) };
                }
                if (m == 1 || (m >= 208 && m <= 215)) { i += 2; continue; }
                i += 2 + hexInt(h, i + 2, 2);
            }
        }
        return null;
    }

    // private static Map<String, Object> getProjectLogoToken(Opportunity opp) {
    //     if (opp.Project__r == null) {  System.debug('LOGO: no project');  return null; }

    //     List<Sub_Document__c> subDocs = [
    //         SELECT Id, Name, Item_Id__c, Document__c
    //         FROM Sub_Document__c
    //         WHERE Document__r.Name = 'Project Logo For Documents'
    //         AND Document__r.Project__c = :opp.Project__r.Id
    //         WITH SYSTEM_MODE
    //         ORDER BY CreatedDate DESC
    //         LIMIT 1
    //     ];
    //     System.debug('LOGO: subDocs found = ' + subDocs.size());
    //     if (subDocs.isEmpty()) {  System.debug('LOGO: no subDocs found');  return null; }

    //     String url = SharePointLinks.urlsFor(subDocs).get(subDocs[0].Id);
    //     System.debug('LOGO: url = ' + url);
    //     if (String.isBlank(url)) { System.debug('LOGO: url is blank'); return null; }

    //     HttpRequest req = new HttpRequest();
    //     req.setEndpoint(url);
    //     req.setMethod('GET');
    //     req.setTimeout(30000);
    //     HttpResponse res = new Http().send(req);
    //     System.debug('LOGO: status = ' + res.getStatusCode());
    //     if (res.getStatusCode() != 200) { System.debug('LOGO: unexpected status'); return null; }

    //     Blob logo = res.getBodyAsBlob();
    //     String b64 = EncodingUtil.base64Encode(logo);

    //     Integer ht = 110;                        // fixed height, change as needed
    //     Integer w  = 110;                        // fallback if the size can't be read
    //     List<Integer> size = imageSize(logo);    // {width, height}
    //     if (size != null && size[1] > 0) {
    //         w = Math.round(ht * (Decimal) size[0] / size[1]);
    //     }

    //     return new Map<String, Object>{
    //         'src' => b64,
    //         'width' => w,
    //         'height' => ht
    //     };
    // }
    private static Map<String, Object> getProjectLogoToken(Opportunity opp) {
        if (opp.Project__c == null) {
            return null;
        }
        Id projectId = opp.Project__c;

        if (logoLoadedProjectIds.contains(projectId)) {
            return projectLogoCache.get(projectId);
        }
        Map<String, Object> logoToken = loadProjectLogoToken(opp);
        logoLoadedProjectIds.add(projectId);
        projectLogoCache.put(projectId, logoToken);

        return logoToken;
    }


    private static Map<String, Object> loadProjectLogoToken(Opportunity opp) {
        if (opp.Project__c == null) {
            return null;
        }
        List<Sub_Document__c> subDocs = [
            SELECT Id, Name, Item_Id__c, Document__c
            FROM Sub_Document__c
            WHERE Document__r.Name = 'Project Logo For Documents'
            AND Document__r.Project__c = :opp.Project__c
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];

        System.debug('LOGO: subDocs found = ' + subDocs.size());
        if (subDocs.isEmpty()) {
            return null;
        }
        String url = SharePointLinks.urlsFor(subDocs).get(subDocs[0].Id);
        System.debug('LOGO: url = ' + url);
        if (String.isBlank(url)) {
            return null;
        }

        HttpRequest req = new HttpRequest();
        req.setEndpoint(url);
        req.setMethod('GET');
        req.setTimeout(30000);

        HttpResponse res = new Http().send(req);
        System.debug('LOGO: status = ' + res.getStatusCode());
        if (res.getStatusCode() != 200) {
            return null;
        }
        Blob logo = res.getBodyAsBlob();
        String b64 = EncodingUtil.base64Encode(logo);
        Integer ht = 110;
        Integer w = 110;

        List<Integer> size = imageSize(logo);

        if (size != null && size[1] > 0) {
            w = Math.round(ht * (Decimal) size[0] / size[1]);
        }
        return new Map<String, Object>{
            'src' => b64,
            'width' => w,
            'height' => ht
        };
    }

    // =====================================================================
    // Lawyer
    // =====================================================================

    @AuraEnabled
    public static List<Lawyer_Detail__c> searchLawyers(String searchKey) {
        if (String.isBlank(searchKey)) {
            return [
                SELECT Id, Name, Name__c, Code_No__c, Attorney_And_Notary_Number__c,
                       Deed_Number__c, Duplicate_Sent_To__c, Judicial_Province__c,
                       Judicial_Zone_Of_Notary__c, Phone__c
                FROM Lawyer_Detail__c
                WITH SYSTEM_MODE ORDER BY Name__c
                LIMIT 7
            ];
        }
        String searchValue = '%' + searchKey.trim() + '%';
        return [
            SELECT Id, Name, Name__c, Code_No__c, Attorney_And_Notary_Number__c, Deed_Number__c,
                   Duplicate_Sent_To__c, Judicial_Province__c, Judicial_Zone_Of_Notary__c, Phone__c
            FROM Lawyer_Detail__c
            WHERE Name__c LIKE :searchValue
            WITH SYSTEM_MODE ORDER BY Name__c
            LIMIT 7
        ];
    }

    private static Lawyer_Detail__c getLawyer(Id lawyerId) {
        if (lawyerId == null) {
            throw new DocGenException('Please select a lawyer before generating the document.');
        }
        List<Lawyer_Detail__c> rows = [
            SELECT Id, Name__c, Code_No__c, Attorney_And_Notary_Number__c, Deed_Number__c, Phone__c,Serial_No_Of_Notary__c,
                   Duplicate_Sent_To__c, Judicial_Province__c, Judicial_Zone_Of_Notary__c, Address__c
            FROM Lawyer_Detail__c
            WHERE Id = :lawyerId
            WITH SYSTEM_MODE LIMIT 1
        ];
        if (rows.isEmpty()) {
            throw new DocGenException('Selected lawyer was not found.');
        }
        return rows[0];
    }

   @AuraEnabled
    public static List<User> searchSignatories(String searchKey) {
        if (String.isBlank(searchKey) || searchKey.trim().length() < 2) { return new List<User>(); }

        Set<String> roles = new Set<String>();
        for (String r : Label.Signatory_Details.split(',')) {
            if (String.isNotBlank(r)) { roles.add(r.trim()); }
        }
        String likeValue = '%' + searchKey.trim() + '%';
        return [
            SELECT Id, Name, Title, Email, UserRole.Name
            FROM User
            WHERE IsActive = true AND UserRole.Name IN :roles AND Name LIKE :likeValue
            ORDER BY Name
            LIMIT 50
        ];
    }

    @AuraEnabled
    public static GenerateResult generateAttestation(Id recordId, Id lawyerId, Id signatoryId) {
        if (signatoryId == null) {
            GenerateResult r = new GenerateResult();
            r.isSuccess = false;
            r.errorMessage = 'Please select a signatory.';
            return r;
        }
        attestationSignatoryId = signatoryId;
        try {
            return generateDocument(recordId, 'Attestation', lawyerId, null);
        } finally {
            attestationSignatoryId = null;
        }
    }



    private static String fmtAddress(System.Address a) {
        if (a == null) { return ''; }
        return joinNonBlank(new List<String>{
            a.getStreet(), a.getCity(), a.getState(), a.getPostalCode(), a.getCountry()
        }, ', ');
    }

    public static Map<String, Object> getLawyerPayload(Lawyer_Detail__c lw) {
        System.Address a = lw.Address__c;
        return new Map<String, Object>{
            'LawyerName'         => nvl(lw.Name__c),
            'NotaryNo'           => nvl(lw.Attorney_And_Notary_Number__c),
            'LawyerAddress'      => fmtAddress(a),
            'LawyerAddressLine1' => a == null ? '' : nvl(a.getStreet()),
            'LawyerAddressLine2' => a == null ? '' : joinNonBlank(new List<String>{ a.getCity(), a.getState() }, ', '),
            'LawyerAddressLine3' => a == null ? '' : joinNonBlank(new List<String>{ a.getPostalCode(), a.getCountry() }, ', '),
            'CodeNo'             => nvl(lw.Code_No__c),
            'DeedNo'             => nvl(lw.Deed_Number__c),
            'JudicialProvince'   => nvl(lw.Judicial_Province__c),
            'JudicialZone'       => nvl(lw.Judicial_Zone_Of_Notary__c),
            'DuplicateSentTo'    => nvl(lw.Duplicate_Sent_To__c),
            'LawyerPhoneNo'      => nvl(lw.Phone__c),
            'SerialNoOfNotary'   => nvl(lw.Serial_No_Of_Notary__c)
        };
    }

    // =====================================================================
    // Parking
    // =====================================================================

    private static List<Parking__c> getParkings(Opportunity opp) {

        List<Parking__c> parkingList = new List<Parking__c>();

        for (Parking__c pki : [
            SELECT Unit__c, Id,  Name,Accessory_Parcel_No__c,Floor_Area__c,
                North_By__c, East_By__c, South_By__c, West_By__c,Zenith_By__c, Nadir_By__c, Folio_Con_D__c
            FROM Parking__c
            WHERE Unit__c != null
            AND Unit__c = :opp.Unit__c WITH SYSTEM_MODE
        ]) {
            parkingList.add(pki);
        }

        return parkingList;
    }
    //-------------------------------------------------------------------------
    //Account Info

    @AuraEnabled(cacheable=true)
    public static AccountInfo getAccountInfo(Id accountId) {
        assertCanRead(accountId);
        Account a = [SELECT Name, Registration_Type__c, RecordType.Name,Customer_Type__c,Business_Registraion_Number__c FROM Account WHERE Id = :accountId WITH SYSTEM_MODE LIMIT 1];
        AccountInfo i = new AccountInfo();
        i.name = a.Name;
        i.registrationType = a.Registration_Type__c;
        i.recordTypeName = a.RecordType == null ? '' : a.RecordType.Name;
        i.isChannelPartner = i.recordTypeName.toLowerCase().contains('channel');
        i.isCustomer =i.recordTypeName.toLowerCase().contains('customer');
        return i;
    }

    @AuraEnabled(cacheable=true)
    public static List<Project__c> getProjects() {
        return [SELECT Id, Name FROM Project__c WITH SYSTEM_MODE ORDER BY Name ];
    }

    @AuraEnabled
    public static GenerateResult generateReferralDocument( Id accountId,Id projectId, String paymentFrequency) {
        GenerateResult result = new GenerateResult();
        Savepoint sp;
        try {
            assertCanRead(accountId);
            if (accountId == null) {
                throw new DocGenException('Account Id is required.');
            }
            if (projectId == null) {
                throw new DocGenException('Please select a project.');
            }
            Account acc = [ SELECT Id, Name, Registration_Type__c, RecordType.Name,
                    NIC_Number__c, Passport__c, Phone, Email__c,
                    Business_Registraion_Number__c, BillingStreet, BillingCity,
                    BillingStateCode, BillingPostalCode,  BillingCountryCode
                FROM Account
                WHERE Id = :accountId
                WITH SYSTEM_MODE LIMIT 1
            ];

            String accountRecordType = acc.RecordType == null? ''  : acc.RecordType.Name.toLowerCase();
            String registrationType = acc.Registration_Type__c == null   ? '': acc.Registration_Type__c.toLowerCase();
            String key;

            if (accountRecordType.contains('channel')) {
                if (registrationType.contains('company')) {
                    key = 'Referral_Agreement_Company';
                } else if (registrationType.contains('individual')) {
                    key = 'Referral_Agreement_Individual';
            
                } else {
                    throw new DocGenException(
                        'Registration Type must be Company or Individual for Channel Partner.'
                    );
                }
            }

            else if (accountRecordType.contains('customer')) {
                key = 'Referral_Agreement_Individual';
            
            } else {
                throw new DocGenException( 'Unsupported Account Record Type: ' + acc.RecordType.Name );
            }

            // A channel partner's document is their agent contract, saved as their Contract by Create Contract
            // (saveReferralContract): the contract rules decide first whether it may be generated (who, which project),
            // and give the commission % it prints (PartnerContractService)
            PartnerContractService.Generation generation;
            if (accountRecordType.contains('channel')) {
                generation = PartnerContractService.checkGeneration(accountId, projectId);
            }

            Project__c prj = [SELECT Id, Name, Email__c, Phone__c, Company__r.Name, Company__r.Registration_Number__c,Project_Assessment_No__c,
                     Project_Location__Street__s,  Project_Location__City__s,  Project_Location__PostalCode__s, Project_Location__CountryCode__s,Payment_Frequency__c 
                     FROM Project__c WHERE Id = :projectId WITH SYSTEM_MODE LIMIT 1 ];
     
            sp = Database.setSavepoint();
            prj.Payment_Frequency__c = paymentFrequency;
            update as system prj;

            Date todayDate = Date.today();
            List<Commission_Config__c> configs = [SELECT Id, Start_Date__c, End_Date__c  FROM Commission_Config__c
                WHERE Project__c = :projectId
                AND Status__c = 'Approved' AND Start_Date__c <= :todayDate AND End_Date__c >= :todayDate
                WITH SYSTEM_MODE ORDER BY Start_Date__c DESC LIMIT 1 ];

            if (configs.isEmpty()) {
                throw new DocGenException('No approved Commission Configuration found for this Project that is currently effective.' );
            }
            Commission_Config__c config = configs[0];
            // String accountRecordType = acc.RecordType == null ? '' : acc.RecordType.Name.toLowerCase();
            // String registrationType = acc.Registration_Type__c == null ? '' : acc.Registration_Type__c.toLowerCase();

            String referralFeeText = '';
            // CHANNEL PARTNER: the commission % of the contract (the project's CP External rate in force today, or the %
            // of the contract whose next draft this is), so the document and the Contract always agree
            if (accountRecordType.contains('channel')) {
                Decimal referralFee = generation.commission;
                if (referralFee == null) {
                    throw new DocGenException('The contract has no commission %.');
                }
                referralFeeText = referralFee.stripTrailingZeros().toPlainString() + '%';
            }

            // CUSTOMER
            else if (accountRecordType.contains('customer')) {

                List<Commission_Rate__c> rates = [  SELECT Id, Designation_Label__c, Rate_Type__c, Flat_Amount__c
                    FROM Commission_Rate__c WHERE Config__c = :config.Id
                    AND Designation_Label__c = 'Referral fee' WITH SYSTEM_MODE LIMIT 1
                ];
                if (rates.isEmpty()) {
                    throw new DocGenException('Referral fee Rate not found for Customer.');
                }
                Commission_Rate__c rate = rates[0];
                if (rate.Rate_Type__c == 'Flat') {
                    if (rate.Flat_Amount__c == null) {
                        throw new DocGenException('Flat Amount is blank for Referral fee.');
                    }
                    Decimal flatAmount = rate.Flat_Amount__c.setScale(0, RoundingMode.HALF_UP );

                    // Amount in words and figures
                    referralFeeText = 'Sri Lankan Rupees ' + intToWords(Long.valueOf(String.valueOf(flatAmount))) +  ' (Rs. ' +  flatAmount.format() +  '/-) only ';

                } else {
                    throw new DocGenException( 'Referral fee Rate Type must be Flat.');
                }

            } else {
                throw new DocGenException('Unsupported Account Record Type: ' + acc.RecordType.Name);
            }
           Date contractStartDate;

            if (accountRecordType.contains('channel partner') &&
                registrationType == 'company') {

                List<Contract> contracts = [
                    SELECT Id, Contract_Start__c
                    FROM Contract
                    WHERE AccountId = :accountId
                    AND Contract_Start__c != null
                    WITH SYSTEM_MODE ORDER BY Contract_Start__c DESC
                    LIMIT 1
                ];

                // A partner's first contract has no start date yet: its document is dated today
                contractStartDate = contracts.isEmpty() ? Date.today() : contracts[0].Contract_Start__c;
            }

            Date startD = config.Start_Date__c;
            Date endD = config.End_Date__c;

            if (startD == null || endD == null) {
                throw new DocGenException('Commission Configuration Start Date or End Date is missing.' );
            }

            Map<String, Object> payload = referralPayload( acc, prj, startD, endD,  contractStartDate, referralFeeText, paymentFrequency);
            result.dgpId = createDgp(key, accountId, payload);
            result.isSuccess = true;

            } catch (PartnerContractService.ContractException e) {
                    // Why this partner's contract cannot be generated: shown to the CP Manager as it is
                    if (sp != null) {
                        Database.rollback(sp);
                    }
                    result.isSuccess = false;
                    result.errorMessage = e.getMessage();
            } catch (Exception e) {
                    if (sp != null) {
                        Database.rollback(sp);
                    }
                    result.isSuccess = false;
                    result.errorMessage =  e.getMessage() + ' (Line: ' + e.getLineNumber() + ')';
                }
         return result;
    }

    public class ContractResult {
        @AuraEnabled public Id contractId;
        @AuraEnabled public String message;
    }

    // Create Contract (ReferralAgreementLetter on a channel partner): the generated agent contract becomes the partner's
    // Contract, or the next draft of their contract for the project that was not signed. PartnerContractService applies
    // the contract rules again and sends it to the CP Manager and the Head of Sales for verification; the file moves to
    // the contract's folder in SharePoint (ContractDocumentService).
    @AuraEnabled
    public static ContractResult saveReferralContract(Id accountId, Id projectId, String dgpId) {
        try {
            assertCanRead(accountId);
            List<DocumentGenerationProcess> processes = String.isBlank(dgpId) ? new List<DocumentGenerationProcess>() : [
                SELECT Status, ResponseText, ReferenceObject FROM DocumentGenerationProcess WHERE Id = :dgpId WITH SYSTEM_MODE LIMIT 1
            ];
            String versionId = processes.isEmpty() || processes[0].ResponseText == null ? '' : processes[0].ResponseText.trim();
            if (accountId == null || processes.isEmpty() || processes[0].ReferenceObject != String.valueOf(accountId)
                    || processes[0].Status != 'Success' || !versionId.startsWith('068')) {
                throw new DocGenException('The generated document was not found. Generate it again.');
            }
            List<ContentVersion> versions = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :versionId WITH SYSTEM_MODE LIMIT 1];
            if (versions.isEmpty()) {
                throw new DocGenException('The generated document was not found. Generate it again.');
            }
            Contract saved = PartnerContractService.saveGeneratedDraft(accountId, projectId, versions[0].ContentDocumentId);
            String forProject = saved.Project__r == null ? '' : ' for ' + saved.Project__r.Name;
            ContractResult result = new ContractResult();
            result.contractId = saved.Id;
            result.message = saved.Draft_Version__c != null && saved.Draft_Version__c > 1
                ? 'Draft ' + saved.Draft_Version__c.intValue() + ' of contract ' + saved.ContractNumber + forProject
                    + ' is saved. It goes to the CP Manager and the Head of Sales for verification.'
                : 'Contract ' + saved.ContractNumber + forProject
                    + ' is created. The draft goes to the CP Manager and the Head of Sales for verification.';
            return result;
        } catch (DmlException e) {
            throw referralError(e.getDmlMessage(0));
        } catch (Exception e) {
            throw referralError(e.getMessage());
        }
    }

    private static AuraHandledException referralError(String message) {
        AuraHandledException error = new AuraHandledException(message);
        error.setMessage(message);
        return error;
    }
   private static Map<String, Object> attestationPayload(Id oppId, Id lawyerId) {
        Lawyer_Detail__c lw = getLawyer(lawyerId);
        Opportunity opp = getOpportunity(oppId);

        List<User> sig = [
            SELECT Name, Title, Email, UserRole.Name, NIC_Number__c   
            FROM User WHERE Id = :attestationSignatoryId LIMIT 1
        ];
        if (sig.isEmpty()) { throw new DocGenException('Selected signatory was not found.'); }

        Map<String, Object> payload = new Map<String, Object>();
        payload.putAll(getCustomerPayload(opp));   // CustomerName, CustomerNicNo, LetterDate
        payload.putAll(getProjectPayload(opp));    // CompanyName
        payload.putAll(getLawyerPayload(lw));      // LawyerName, DeedNo

        payload.put('SignatoryName', nvl(sig[0].Name));
        payload.put('SignatoryNicNo', s(sig[0].NIC_Number__c));

        payload.put('CompanyResolutionDate', '');

        putExecutionDate(payload, Date.today());   
        return payload;
    }
    private static Map<String, Object> referralPayload(Account acc,   Project__c prj,  Date startD,  Date endD,   Date contractStartDate,String referralFeeText,  String frequency ){
        Company__c co = prj.Company__r;
        String coName = co == null ? '' : nvl(co.Name);
        String coReg  = co == null ? '' : nvl(co.Registration_Number__c);
        String prjAddress = joinNonBlank(new List<String>{
            prj.Project_Location__Street__s, prj.Project_Location__City__s, prj.Project_Location__PostalCode__s,
            Utility.getLabelFromCode(prj.Project_Location__CountryCode__s, Account.BillingCountryCode)
        }, ', ');
        String accAddress = fmtAccountAddress(acc);
        String nic = s(acc.NIC_Number__c);
        String startTxt = fmtDate(startD);
        String endTxt = endD == null ? '' : fmtDate(endD);

        List<User> cco = [SELECT Name, Title, Email FROM User WHERE UserRole.Name = 'Chief Commercial Officer' AND IsActive = true WITH SYSTEM_MODE ORDER BY LastModifiedDate DESC LIMIT 1];
        List<User> cfo = [SELECT Name, Title FROM User WHERE UserRole.Name = 'Chief Financial Officer – Property Group' AND IsActive = true WITH SYSTEM_MODE ORDER BY LastModifiedDate DESC LIMIT 1];
        List<User> dsm = [SELECT Id, Name, Email, Title FROM User WHERE UserRole.Name = 'Senior Manager Sales' AND IsActive = true WITH SYSTEM_MODE ORDER BY LastModifiedDate DESC LIMIT 1];
        List<User> sectorHead = [ SELECT Id, Name, Email, Title FROM User WHERE UserRole.Name = 'Sector Head' AND IsActive = true WITH SYSTEM_MODE ORDER BY LastModifiedDate DESC LIMIT 1];
        List<User> sales = [SELECT Name, Title, Email FROM User WHERE UserRole.Name = 'Manager Sales Partnerships' AND IsActive = true WITH SYSTEM_MODE ORDER BY LastModifiedDate DESC LIMIT 1];
        Map<String, Object> p = new Map<String, Object>();
        // Company / project
        p.put('CompanyName', coName);
        p.put('CompanyRegNo', coReg);
        p.put('CompanyAddress', prjAddress); 
        p.put('CompanyNo', nvl(prj.Phone__c));
        p.put('ComanyEmail', nvl(prj.Email__c));
        p.put('ProjectName', nvl(prj.Name));
        p.put('ProjectAddress', prjAddress);
        p.put('ProjectAssessmentNo', nvl(prj.Project_Assessment_No__c));
        p.put('ProjectLocation', prjAddress);

        // Referrer (the account), individual template
        p.put('ReferrerName', nvl(acc.Name));
        p.put('ReferrerNicNo', nic);               
        p.put('ReferrerAddress', accAddress);

        // Referrer (the account), company template
        p.put('AccountName', nvl(acc.Name));
        p.put('ReferralCompanyName', nvl(acc.Name));
        p.put('ReferrerCompanyName', nvl(acc.Name));
        p.put('ReferralCompanyRegNo', s(acc.Business_Registraion_Number__c));         
        p.put('ReferalCompanyAddress', accAddress);
        p.put('ReferrerCompanyAddress', accAddress);
        p.put('ReferrerContactAddress', accAddress);
        p.put('ReferrerNo', s(acc.Phone));
        p.put('ReferrerEmail', s(acc.Email__c));

        // Term
        String contractStartTxt = fmtDate(contractStartDate);

        p.put('CommenceningDate', startTxt);
        p.put('CommencingDate', startTxt);
        p.put('EffectiveDate', contractStartTxt);
        p.put('EndDate', endTxt);
        p.put('monthCount',String.valueOf(startD.monthsBetween(endD)));
        p.put('LetterDate', fmtLetterDate(Date.today()));
        p.put('ReferralFee', referralFeeText);
        p.put('PaymentFrequency', frequency == null ? '' : frequency);

        // Signatories
        p.put('CCOName', cco.isEmpty() ? '' : nvl(cco[0].Name));
        p.put('CCOEmail', cco.isEmpty() ? '' : nvl(cco[0].Email));
        p.put('CCOSignatoryName', cco.isEmpty() ? '' : nvl(cco[0].Name));
        p.put('CCOSignatoryDesignation', cco.isEmpty() ? '' : nvl(cco[0].Title));
        p.put('CFOSignatoryName', cfo.isEmpty() ? '' : nvl(cfo[0].Name));
        p.put('CFOSignatoryDesignation', cfo.isEmpty() ? '' : nvl(cfo[0].Title));
        p.put('DirectSaleManagerName', dsm.isEmpty() ? '' : nvl(dsm[0].Name));
        p.put('DirectSaleManagerEmail',dsm.isEmpty() ? '' : nvl(dsm[0].Email));
        p.put('SectorHead', sectorHead.isEmpty() ? '' : nvl(sectorHead[0].Name));
        p.put('SectorHeadEmail', sectorHead.isEmpty() ? '' : nvl(sectorHead[0].Email));
         p.put('SalesPartnershipEmail', sales.isEmpty() ? '' : nvl(sales[0].Email));
        return p;
    }

    // Shared by document types that do not start from an Opportunity
    // =====================================================================
    // Payment Acknowledgement (SAP_Receipt__c), called by DocGenBulk
    // =====================================================================
    public static GenerateResult generateReceiptAcknowledgement(Id receiptId) {
        GenerateResult result = new GenerateResult();
        Savepoint sp = Database.setSavepoint();
        try {
            assertCanRead(receiptId);
            SAP_Receipt__c receipt = [
                SELECT Id, Acknowledgement_Number__c, Document_Date__c, Reference__c, Transaction_type__c,
                       CurrencyIsoCode, Amount__c, Opportunity__c, Customer__c, Customer__r.Name,
                       Customer__r.SAP_Customer_Code__c, Unit__r.Unit_Name_Code__c,
                       Unit__r.Floor__r.Block__r.Block_Code__c
                FROM SAP_Receipt__c
                WHERE Id = :receiptId
                WITH SYSTEM_MODE LIMIT 1
            ];
            Opportunity opp = getOpportunity(receipt.Opportunity__c);
            BankInfo bank = getBankInfo(opp);
            Decimal amount = receipt.Amount__c;

            Map<String, Object> payload = new Map<String, Object>{
                'AcknowledgementNo'  => s(receipt.Acknowledgement_Number__c),
                'DocumentDate'       => fmtDate(receipt.Document_Date__c),
                'PaymentReferenceNo' => s(receipt.Reference__c),
                'CustomerName'       => s(receipt.Customer__r?.Name),
                'SAPCustomerCode'    => s(receipt.Customer__r?.SAP_Customer_Code__c),
                'ProjectName'        => s(opp.Project__r?.Name),
                'TowerNo'            => s(receipt.Unit__r?.Floor__r?.Block__r?.Block_Code__c),
                'unitNumber'         => s(receipt.Unit__r?.Unit_Name_Code__c),
                'TransactionType'    => s(receipt.Transaction_type__c),
                'CurrencyCode'       => s(receipt.CurrencyIsoCode),
                'Amount'             => fmtAmount(amount),
                'AmountinWords'      => amount == null ? '' : amountToWords(amount) + ' Only',
                'CompanyName'        => s(opp.Project__r?.Company__r?.Name),
                'SFCustomerID'       => s(receipt.Customer__c),
                'BankAccountNumber'  => bank.accountNumber,
                'BankName'           => bank.bankName,
                'BranchName'         => bank.branchName,
                'BankAccountName'    => bank.accountName
            };
            payload.putAll(getCrContactPayload(opp));   // CRContactName, CRContactNumber

            result.dgpId = createDgp('Payment_Acknowledgement', receiptId, payload);
            result.isSuccess = true;
        } catch (Exception e) {
            Database.rollback(sp);
            result.isSuccess = false;
            result.errorMessage = e.getMessage() + ' (Line: ' + e.getLineNumber() + ')';
        }
        return result;
    }

    private static String createDgp(String key, Id recordId, Map<String, Object> payload) {
        DocConfig cfg = DOCS.get(key);
        List<DocumentTemplate> templates = [SELECT Id FROM DocumentTemplate WHERE Name = :cfg.templateName AND Status = 'Active' WITH SYSTEM_MODE LIMIT 1];
        if (templates.isEmpty()) {
            throw new DocGenException('Active Document Template ' + cfg.templateName + ' was not found.');
        }

        ContentVersion tokenFile = new ContentVersion();
        tokenFile.Title = key + '_Payload_' + Datetime.now().getTime();
        tokenFile.PathOnClient = key + 'Payload.json';
        tokenFile.VersionData = Blob.valueOf(JSON.serialize(payload));
        tokenFile.IsMajorVersion = true;
        insert as system tokenFile;
        ContentVersion saved = [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :tokenFile.Id WITH SYSTEM_MODE LIMIT 1];

        DocumentGenerationProcess dgp = new DocumentGenerationProcess();
        dgp.Type = 'GenerateAndConvert';
        dgp.DocumentTemplateId = templates[0].Id;
        dgp.DocGenAdditionalInput = recordId;
        dgp.DocGenAdditionalInputType = 'ContextService';
        dgp.DocumentInputType = 'DocumentTemplate';
        dgp.ReferenceObject = recordId;
        dgp.DocGenApiVersionType = 'Advanced';
        dgp.Status = 'InProgress';
        dgp.RequestText = JSON.serialize(new Map<String, Object>{
            'title' => pdfTitle(key, cfg, payload),
            'keepIntermediate' => false,
            'downloadFileFormat' => 'pdf'
        });
        dgp.TokenDataContentDocumentId = saved.ContentDocumentId;
        insert as system dgp;
        return dgp.Id;
    }
    // =====================================================================
    // Number / date to words
    // =====================================================================

    private static final List<String> ONES = new List<String>{
        'Zero','One','Two','Three','Four','Five','Six','Seven','Eight','Nine','Ten','Eleven',
        'Twelve','Thirteen','Fourteen','Fifteen','Sixteen','Seventeen','Eighteen','Nineteen'};
    private static final List<String> TENS = new List<String>{
        '','','Twenty','Thirty','Forty','Fifty','Sixty','Seventy','Eighty','Ninety'};
    private static final List<String> DAY_WORDS = new List<String>{
        '','First','Second','Third','Fourth','Fifth','Sixth','Seventh','Eighth','Ninth','Tenth',
        'Eleventh','Twelfth','Thirteenth','Fourteenth','Fifteenth','Sixteenth','Seventeenth',
        'Eighteenth','Nineteenth','Twentieth','Twenty First','Twenty Second','Twenty Third',
        'Twenty Fourth','Twenty Fifth','Twenty Sixth','Twenty Seventh','Twenty Eighth',
        'Twenty Ninth','Thirtieth','Thirty First'};

    private static String below1000(Integer n) {
        String r = '';
        if (n >= 100) { r += ONES[n / 100] + ' Hundred'; n = Math.mod(n, 100); if (n > 0) { r += ' and '; } }
        if (n >= 20) { r += TENS[n / 10]; if (Math.mod(n, 10) > 0) { r += ' ' + ONES[Math.mod(n, 10)]; } }
        else if (n > 0) { r += ONES[n]; }
        return r;
    }

    private static String intToWords(Long n) {
        if (n == null || n == 0) { return 'Zero'; }
        List<Long> sizes = new List<Long>{ 1000000000L, 1000000L, 1000L };
        List<String> names = new List<String>{ 'Billion', 'Million', 'Thousand' };
        List<String> parts = new List<String>();
        for (Integer i = 0; i < sizes.size(); i++) {
            if (n >= sizes[i]) { parts.add(below1000(Integer.valueOf(n / sizes[i])) + ' ' + names[i]); n = Math.mod(n, sizes[i]); }
        }
        if (n > 0) { parts.add(below1000(Integer.valueOf(n))); }
        return String.join(parts, ' ');
    }

    // 12.5 -> "Twelve point Five"
    private static String decimalToWords(Decimal d) {
        if (d == null) { return ''; }
        String plain = d.abs().stripTrailingZeros().toPlainString();
        List<String> p = plain.split('\\.');
        String out = intToWords(Long.valueOf(p[0]));
        if (p.size() > 1) {
            List<String> digits = new List<String>();
            for (Integer i = 0; i < p[1].length(); i++) {
                digits.add(ONES[Integer.valueOf(p[1].substring(i, i + 1))]);
            }
            out += ' point ' + String.join(digits, ' ');
        }
        return out;
    }

    // For Text fields that hold a number, e.g. "0.75" or "1,250.50"
    private static String decimalToWords(String text) {
        if (String.isBlank(text)) { return ''; }
        try {
            return decimalToWords(Decimal.valueOf(text.replace(',', '').replace('%', '').trim()));
        } catch (Exception e) {
            return text;   
        }
    }
    // 1250000.50 -> "One Million Two Hundred and Fifty Thousand and Fifty Cents"
    private static String amountToWords(Decimal d) {
        if (d == null) { return ''; }
        Decimal v = d.abs().setScale(2);
        Long whole = Long.valueOf(v.toPlainString().split('\\.')[0]);
        Integer cents = Integer.valueOf(((v - whole) * 100).setScale(0));
        return intToWords(whole) + (cents > 0 ? ' and ' + below1000(cents) + ' Cents' : '');
    }

    private static Map<String, Object> costSheetPayload(Id oppId) {
        Opportunity opp = getOpportunity(oppId);
        List<Cost_Sheet__c> sheets = [SELECT Id, Unit__c, Payment_Scheme__r.Name FROM Cost_Sheet__c WHERE Id = :offerCostSheetId WITH SYSTEM_MODE LIMIT 1];
        if (sheets.isEmpty()) { throw new DocGenException('The cost sheet was not found.'); }
        Cost_Sheet__c sheet = sheets[0];
        if (sheet.Unit__c != null && sheet.Unit__c != opp.Unit__c) { useUnit(opp, sheet.Unit__c); }

        Decimal period = opp.Project__r == null ? null : opp.Project__r.Cost_Sheet_Price_Validation_Period__c;
        Integer days = period == null ? 0 : period.intValue();

        String partner = opp.Channel_Partner__r != null ? opp.Channel_Partner__r.Name
                    : opp.Referred_By__r != null ? opp.Referred_By__r.Name : 'Direct Sales';

        Map<String, Object> payload = new Map<String, Object>();
        payload.putAll(getCustomerPayload(opp));
        payload.putAll(getProjectPayload(opp));
        payload.putAll(getUnitPayload(opp));
        String floor = String.valueOf(payload.get('FloorNo'));
        if (String.isNotBlank(floor) && floor.trim().isNumeric()) {
            payload.put('FloorNo', ordinal(Integer.valueOf(floor.trim())));   // 1 -> 1st, 2 -> 2nd, 11 -> 11th
        }
        payload.put('CostSheetNo', generateCostSheetRefNo(opp.Project__c));
        Integer sharedCount = opp.Cost_Sheet_Shared_Count__c == null ? 0 : opp.Cost_Sheet_Shared_Count__c.intValue();
        payload.put('CostSheetVersion', String.valueOf(sharedCount + 1));
        payload.put('PriceValidityDays', String.valueOf(days));
        payload.put('PriceValidityDate', fmtDate(Date.today().addDays(days)));
        payload.put('CurrencyCode', opp.CurrencyIsoCode);
        payload.put('SalesMemberName', opp.Sales_Member__r == null ? '' : nvl(opp.Sales_Member__r.Name));
        payload.put('CostSheetOpportunityRef', s(opp.Cost_Sheet_Opportunity_Ref_No__c));
        payload.put('CustomerType', s(opp.Account.Customer_Type__c));
        payload.put('ChannelPartner/Referral', partner);
        payload.put('UnitType', opp.Unit__r == null ? '' : s(opp.Unit__r.Unit_Type__c));
        payload.put('unitType', payload.get('UnitType'));          // the heading line uses lowercase
        payload.put('UnitLayout', opp.Unit__r == null ? '' : s(opp.Unit__r.Unit_Layout_Series__c));
        payload.put('PossesionDate', opp.Project__r == null ? '' : s(opp.Project__r.Possession__c));
        payload.put('UOM', opp.Unit__r == null ? '' : s(opp.Unit__r.UOM__c));
        payload.put('Facing', opp.Unit__r == null ? '' : s(opp.Unit__r.Facing__c));
        payload.put('NoOfCarParks', s(opp.No_Of_Car_Parks__c));
        payload.put('PaymentSchemeName', sheet.Payment_Scheme__r == null ? '' : nvl(sheet.Payment_Scheme__r.Name));

        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        Decimal sumPct = 0;
        Decimal sumAmt = 0;
        Integer n = 1;
        for (Cost_Sheet_Payment_Schedule__c c : [
            SELECT Name, Installment__c, Total_Amount_Inclusive_Of_Tax__c
            FROM Cost_Sheet_Payment_Schedule__c
            WHERE Cost_Sheet__c = :sheet.Id
            WITH SYSTEM_MODE ORDER BY Installment_Sequence__c ASC NULLS LAST, CreatedDate ASC
        ]) {
            sumPct += nzd(c.Installment__c);
            sumAmt += nzd(c.Total_Amount_Inclusive_Of_Tax__c);
            rows.add(new Map<String, Object>{
                'SlNo' => String.valueOf(n++),
                'CSPSName' => nvl(c.Name),
                'CSPSInstallment' => fmtPercent(c.Installment__c),
                'CSPSAmount' => fmtAmount(c.Total_Amount_Inclusive_Of_Tax__c)
            });
        }
        payload.put('TableA', rows);
        payload.put('SumOfInstallment', fmtPercent(sumPct));
        payload.put('SumOInstallmentAmount', fmtAmount(sumAmt));
        addPriceTable(payload, sheet.Id, opp.CurrencyIsoCode);
        return payload;
    }

    // Section 4 of the Cost Sheet: the customer's price, tax included, from the cost sheet lines
    private static void addPriceTable(Map<String, Object> payload, Id costSheetId, String currencyCode) {
        Decimal listed = 0;       Decimal listedNet = 0;
        Decimal discount = 0;     Decimal discountNet = 0;
        Decimal land = 0;         Boolean hasLand = false;
        Decimal jkpCost = 0;      Boolean hasCost = false;
        Decimal extraParking = 0;
        Set<Id> extraParks = new Set<Id>();
        Boolean hasDefaultPark = false;

        for (Pricing_Element__c pe : [
            SELECT Condition_Type__c, Amount__c, Tax_Amount__c, Parking__c, Parking__r.Allocation__c
            FROM Pricing_Element__c
            WHERE Cost_Sheet__c = :costSheetId AND Statistical__c = false
            WITH SYSTEM_MODE
        ]) {
            Decimal net = nzd(pe.Amount__c);
            Decimal gross = net + nzd(pe.Tax_Amount__c);
            String ct = pe.Condition_Type__c;

            if (pe.Parking__c != null && pe.Parking__r.Allocation__c != CarParkAllocation.DEFAULT_ALLOCATION) {
                extraParking += gross;
                extraParks.add(pe.Parking__c);
            } else if (ct == CT_LIST_PRICE) {
                listed += gross;
                listedNet += net;
                if (pe.Parking__c != null) { hasDefaultPark = true; }
            } else if (CT_DISCOUNTS.contains(ct)) {
                discount += gross;
                discountNet += net;
            } else if (ct == CT_LAND_VALUE) {
                land += gross;
                hasLand = true;
            } else if (ct == CT_JKP_COST) {
                jkpCost += gross;
                hasCost = true;
            }
        }

        String size = String.valueOf(payload.get('FloorUnitArea'));
        String listedLabel = 'Listed Price of Unit' + (hasDefaultPark ? ' (with Car Park)' : '')
            + (String.isBlank(size) ? '' : ' - ' + size + ' ' + payload.get('UOM'))
            + ' inclusive of all applicable taxes';

        List<List<String>> lines = new List<List<String>>();
        lines.add(new List<String>{ listedLabel, fmtAmount(listed) });
        if (discount != 0) {
            Decimal pct = listedNet == 0 ? 0 : (discountNet.abs() * 100 / listedNet).setScale(2);
            lines.add(new List<String>{ 'Discount - ' + fmtPercent(pct) + '%', signedAmount(discount) });
        }
        if (hasLand) { lines.add(new List<String>{ 'JKP Land Value', signedAmount(land) }); }
        if (hasCost) { lines.add(new List<String>{ 'JKP Cost', signedAmount(jkpCost) }); }

        Decimal apartmentPrice = listed + discount + land + jkpCost;
        Integer boldRow = lines.size();   // the Apartment Purchase Price line
        lines.add(new List<String>{ 'Apartment Purchase Price', fmtAmount(apartmentPrice) });
        if (!extraParks.isEmpty()) {
            lines.add(new List<String>{ 'Additional Car Park x ' + extraParks.size(), fmtAmount(extraParking) });
        }

        String letters = 'ABCDEFGHIJ';
        List<Map<String, Object>> rows = new List<Map<String, Object>>();
        for (Integer i = 0; i < lines.size(); i++) {
            Boolean bold = (i == boldRow);
            String letter = letters.substring(i, i + 1);
            rows.add(new Map<String, Object>{
                'PriceNo'        => bold ? '' : letter,
                'PriceNoBold'    => bold ? letter : '',
                'PriceItem'      => bold ? '' : lines[i][0],
                'PriceItemBold'  => bold ? lines[i][0] : '',
                'PriceValue'     => bold ? '' : lines[i][1],
                'PriceValueBold' => bold ? lines[i][1] : ''
            });
        }

        Decimal finalPrice = apartmentPrice + extraParking;
        String currencyWords = currencyCode == 'LKR' ? 'Sri Lanka Rupees' : currencyCode == 'USD' ? 'US Dollars' : currencyCode;
        payload.put('TableB', rows);
        payload.put('FinalPurchasePrice', fmtAmount(finalPrice));
        payload.put('FinalPriceInWords', currencyWords + ' ' + amountToWords(finalPrice) + ' Only');
    }

    // Negative amounts print in brackets
    private static String signedAmount(Decimal d) {
        return d < 0 ? '(' + fmtAmount(d.abs()) + ')' : fmtAmount(d);
    }

    // CS-TZ-2026-00418: previews the next number. The project field is only updated on Send To Customer.
    private static String generateCostSheetRefNo(Id projectId) {
        if (projectId == null) { throw new DocGenException('No Project is linked to this Opportunity, so a cost sheet number cannot be generated.'); }
        List<Project__c> rows = [SELECT Id, Project_Codes__c, Cost_Sheet_Ref_No__c FROM Project__c WHERE Id = :projectId WITH SYSTEM_MODE LIMIT 1];
        if (rows.isEmpty()) { throw new DocGenException('Project was not found.'); }
        Project__c prj = rows[0];
        if (String.isBlank(prj.Project_Codes__c)) { throw new DocGenException('Project Code is missing on the Project.'); }

        String year = String.valueOf(Date.today().year());
        Integer seq = 1;                                   // null, or a previous year -> 1
        String last = prj.Cost_Sheet_Ref_No__c;            // e.g. 2026/000001
        if (String.isNotBlank(last) && last.contains('/')) {
            List<String> parts = last.split('/');
            if (parts.size() == 2 && parts[0].trim() == year && parts[1].trim().isNumeric()) {
                seq = Integer.valueOf(parts[1].trim()) + 1;
            }
        }
        return 'CS-' + prj.Project_Codes__c.trim() + '-' + year + '-' + String.valueOf(seq).leftPad(5, '0');
    }

    @AuraEnabled
    public static GenerateResult generateCostSheetLetter(Id recordId, Id costSheetId) {
        assertCanRead(recordId);
        Id oppId = resolveOpportunityId(recordId);
        List<Cost_Sheet__c> sheets = [SELECT Id, Name FROM Cost_Sheet__c WHERE Id = :costSheetId AND Opportunity__c = :oppId WITH SYSTEM_MODE LIMIT 1];
        if (sheets.isEmpty()) {
            GenerateResult missing = new GenerateResult();
            missing.isSuccess = false;
            missing.errorMessage = 'The cost sheet was not found on this booking.';
            return missing;
        }
        // SW 06 / SW 09: only an approved price goes to the customer - the same rule as the cost sheet picker
        for (OpportunityDepositStage.DraftChoice choice : OpportunityDepositStage.draftChoices(oppId)) {
            if (choice.costSheetId == sheets[0].Id && choice.unavailableReason != null) {
                GenerateResult notApproved = new GenerateResult();
                notApproved.isSuccess = false;
                notApproved.errorMessage = 'The cost sheet document can only be made for an approved cost sheet. '
                    + sheets[0].Name + ': ' + choice.unavailableReason;
                return notApproved;
            }
        }
        offerCostSheetId = sheets[0].Id;
        offerCostSheetName = sheets[0].Name;
        try {
            return generateDocument(oppId, 'Cost_Sheet_Letter', null, null);
        } finally {
            offerCostSheetId = null;
            offerCostSheetName = null;
        }
    }

     // @AuraEnabled
    // public static void sendToCustomer(Id recordId, String configKey, String dgpId) {
    //     if (configKey == 'Cost_Sheet_Letter') {
    //         saveCostSheetRefNo(recordId, dgpId);
    //         // TODO: add the customer delivery (email etc.) here
    //         return;
    //     }
    //     throw new AuraHandledException('It is not configured yet.');
    // }

    @AuraEnabled
    public static void sendToCustomer(Id recordId, String configKey, String dgpId, String interestSelectionJson) {
        assertCanRead(recordId);
        DocGenDelivery.sendToCustomer(recordId, configKey, dgpId, interestSelectionJson);
    }

    @AuraEnabled
    public static void uploadReferralAgreement(Id accountId, String dgpId, String configKey) {
        try {
            DocGenDelivery.uploadReferralAgreement(accountId, dgpId, configKey);
        } catch (Exception e) {
            throw referralError(e.getMessage());
        }
    }

    //  @AuraEnabled
    // public static void completeTask(Id caseId, Id taskId, String configKey) {
    //     assertCanRead(caseId);
    //     Task t;
    //     if (taskId != null) {
    //         t = [SELECT Id FROM Task WHERE Id = :taskId AND WhatId = :caseId WITH SYSTEM_MODE LIMIT 1];
    //     } else {
    //         // Map configKey to the task subject used by your stage process
    //         Map<String, String> subjectByKey = new Map<String, String>{
    //             'Deed_Of_Transfer' => 'Confirm/amend DOT',
    //             'Call_For_Offers' => 'Issue Offer Letter',
    //             'Sale_And_Purchase_Agreement' => 'Generate SPA + Escrow Document',
    //             'Vacant_Possession_Letter' => 'VPL & Ext QC'
    //         };
    //         String subj = subjectByKey.get(configKey);
    //         if (subj == null) {
    //             throw new AuraHandledException('No task mapping for ' + configKey);
    //         }
    //         List<Task> tasks = [
    //             SELECT Id FROM Task
    //             WHERE WhatId = :caseId AND IsClosed = false AND Subject = :subj
    //             WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 2
    //         ];
    //         if (tasks.size() != 1) {
    //             throw new AuraHandledException(
    //                 'Expected 1 open "' + subj + '" task, found ' + tasks.size() + '.');
    //         }
    //         t = tasks[0];
    //     }
    //     t.Status = 'Completed';
    //     update as system t;
    // }

    @AuraEnabled
    public static void completeTask(Id caseId, Id taskId, String configKey) {
        Id recordId = caseId;   // Case Id or QC Request Id
        if (recordId == null) {
            throw new AuraHandledException('Record Id is required.');
        }
        // String objectName = recordId.getSObjectType().getDescribe().getName();
        // if (objectName != 'Case' && objectName != 'QC_Request__c' && objectName != 'Case') {
        //     throw new AuraHandledException('Tasks can only be completed from a Case or a QC Request.');
        // }
        assertCanRead(recordId);

        List<Task> tasks;
        if (taskId != null) {
            tasks = [
                SELECT Id, Subject FROM Task
                WHERE Id = :taskId AND WhatId = :recordId
                WITH SYSTEM_MODE LIMIT 1
            ];
            if (tasks.isEmpty()) {
                throw new AuraHandledException('The task was not found on this record.');
            }
        } else {
            Map<String, String> subjectByKey = new Map<String, String>{
                'Deed_Of_Transfer'            => 'Confirm/amend DOT',
                'Call_For_Offers'             => 'Issue Offer Letter',
                'Sale_And_Purchase_Agreement' => 'Generate SPA Document',
                'Vacant_Possession_Letter'    => 'VPL & Ext QC'
            };
            String subj = subjectByKey.get(configKey);
            if (subj == null) {
                throw new AuraHandledException('No task mapping for ' + configKey);
            }
            tasks = [
                SELECT Id, Subject FROM Task
                WHERE WhatId = :recordId AND IsClosed = false AND Subject = :subj
                WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 2
            ];
            if (tasks.size() != 1) {
                throw new AuraHandledException(
                    'Expected 1 open "' + subj + '" task, found ' + tasks.size() + '.');
            }
        }
        tasks[0].Status = 'Completed';

        // Only the VPL letter may pass the manual-closure check, and only for its own task
        if (configKey == 'Vacant_Possession_Letter' && tasks[0].Subject == 'VPL & Ext QC') {
            QCRequestTriggerHandler.taskClosedByAutomation = true;
        }
        try {
            update as system tasks[0];
        } finally {
            QCRequestTriggerHandler.taskClosedByAutomation = false;
        }

        if (configKey == 'Vacant_Possession_Letter'
            && tasks[0].Subject == 'VPL & Ext QC') {
            VplLetterController.createExternalQCTaskAndSendEmail(recordId);
        }
    }

    

    // Removes the generated PDF and the payload file from Salesforce (called when the screen closes)
    @AuraEnabled
    public static void deleteGeneratedFiles(Id recordId, String dgpId) {
        if (recordId == null || String.isBlank(dgpId)) { return; }
        assertCanRead(recordId);
        List<DocumentGenerationProcess> dgps = [SELECT ResponseText, ReferenceObject, TokenDataContentDocumentId FROM DocumentGenerationProcess WHERE Id = :dgpId WITH SYSTEM_MODE LIMIT 1];
        if (dgps.isEmpty() || dgps[0].ReferenceObject != String.valueOf(recordId)) { return; }

        Set<Id> docIds = new Set<Id>();
        if (dgps[0].TokenDataContentDocumentId != null) { docIds.add(dgps[0].TokenDataContentDocumentId); }
        String v = dgps[0].ResponseText == null ? '' : dgps[0].ResponseText.trim();
        if (v.startsWith('068')) {
            Id versionId = (Id) v;
            for (ContentVersion cv : [SELECT ContentDocumentId FROM ContentVersion WHERE Id = :versionId WITH SYSTEM_MODE]) {
                docIds.add(cv.ContentDocumentId);
            }
        }
        if (!docIds.isEmpty()) {
            Database.delete([SELECT Id FROM ContentDocument WHERE Id IN :docIds WITH SYSTEM_MODE], false, AccessLevel.SYSTEM_MODE);
        }
    }
}