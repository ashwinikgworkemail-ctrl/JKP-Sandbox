/* Author          : Nazir_Patel
   Description     : Controller for New Buyer LWC. Saves buyer data and marks
                     the verification task as Completed. Next task is 
                     automatically handled by TaskTrigger!
*/
public with sharing class DOANewBuyerController {

    // New Buyer Address is a compound Address field. SOQL hands it back as a single object, which a text
    // input can only render as [object Object], and Salesforce refuses to write to it at all. So the screen
    // reads and writes its component fields instead: street, city, state code, postal code, country code.
    @AuraEnabled
    public static Case getCaseData(Id recordId) {
        Id targetCaseId = resolveCaseId(String.valueOf(recordId));

        return [
            SELECT Id, CaseNumber,
                   New_Buyer_Name__c, New_Buyer_Email__c, New_Buyer_Phone__c,
                   New_Buyer_Address__Street__s, New_Buyer_Address__City__s,
                   New_Buyer_Address__StateCode__s, New_Buyer_Address__PostalCode__s,
                   New_Buyer_Address__CountryCode__s,
                   National_Identity_Card__c, Is_Dual_Citizen__c, Has_Power_of_Attorney__c,
                   New_Buyer_Type__c, Passport_Expired__c, Shareholder_Over_10_Percent__c,
                   Newly_Incorporated__c, Form_13_20_40_Applicable__c,
                   Amount_Settlement_Type__c, Pending_Amount__c, Interest_Amount__c,
                   Opportunity__c, CurrencyIsoCode
            FROM Case
            WHERE Id = :targetCaseId
            LIMIT 1
        ];
    }

    /* ================= THE WIZARD =================
       BRD DOA 03/04: one screen now walks the Customer Service officer through the whole of the
       first task - the documents, then the new buyer, then, on a Before DOA case only, the receipt
       the money came in on. Each step is checked here as well as in the browser: a screen can be
       skipped, Apex cannot.
    */

    public class DocumentRow {
        @AuraEnabled public String name;
        @AuraEnabled public Boolean mandatory = false;
        @AuraEnabled public Boolean hasFile = false;
        // False for the moment between ticking a declaration and its folder being made.
        @AuraEnabled public Boolean folderReady = false;
    }

    public class WizardView {
        @AuraEnabled public Case record;
        @AuraEnabled public Boolean hasOpportunity = false;
        @AuraEnabled public String currencyCode;
        @AuraEnabled public List<DocumentRow> documents = new List<DocumentRow>();
        @AuraEnabled public List<String> missingDocuments = new List<String>();
        @AuraEnabled public Boolean documentsComplete = false;
        @AuraEnabled public Receipt_Log__c receipt;
        @AuraEnabled public List<Option> countries = new List<Option>();
        @AuraEnabled public List<Option> states = new List<Option>();
    }

    /** Everything the wizard needs to open, in one round trip. */
    @AuraEnabled
    public static WizardView getWizardData(String recordId) {
        WizardView view = new WizardView();
        Id caseId = resolveCaseId(recordId);
        if (caseId == null) {
            return view;
        }
        view.record        = getCaseData(caseId);
        view.hasOpportunity = view.record.Opportunity__c != null;
        view.currencyCode  = view.record.CurrencyIsoCode;
        view.countries     = getCountryOptions();
        if (String.isNotBlank(view.record.New_Buyer_Address__CountryCode__s)) {
            view.states = getStateOptions(view.record.New_Buyer_Address__CountryCode__s);
        }
        fillDocuments(view, caseId);
        view.receipt = existingReceipt(caseId);
        return view;
    }

    /** Re-read only the checklist, for after a file has been uploaded without leaving the wizard. */
    @AuraEnabled
    public static WizardView getDocumentStatus(String recordId) {
        WizardView view = new WizardView();
        Id caseId = resolveCaseId(recordId);
        if (caseId != null) {
            fillDocuments(view, caseId);
        }
        return view;
    }

    private static void fillDocuments(WizardView view, Id caseId) {
        Set<String> filled = foldersHoldingAFile(caseId);
        Set<String> folders = new Set<String>();
        for (Document__c folder : [SELECT Name FROM Document__c WHERE Case__c = :caseId WITH SYSTEM_MODE]) {
            folders.add(folder.Name);
        }
        for (Document_Category__c category : checklistFor(caseId)) {
            DocumentRow row = new DocumentRow();
            row.name      = category.Name;
            row.mandatory = category.Mandatory__c == true;
            row.hasFile   = filled.contains(category.Name);
            row.folderReady = folders.contains(category.Name);
            view.documents.add(row);
            if (row.mandatory && !row.hasFile) {
                view.missingDocuments.add(row.name);
            }
        }
        view.documentsComplete = view.missingDocuments.isEmpty();
    }

    private static Set<String> foldersHoldingAFile(Id caseId) {
        Set<String> filled = new Set<String>();
        for (Sub_Document__c file : [
            SELECT Document__r.Name FROM Sub_Document__c
            WHERE Document__r.Case__c = :caseId WITH SYSTEM_MODE
        ]) {
            filled.add(file.Document__r.Name);
        }
        return filled;
    }

    private static List<Document_Category__c> checklistFor(Id caseId) {
        List<Document_Category__c> rows =
            DocumentCreationHandler.checklistsFor(new List<SObject>{ new Case(Id = caseId) }).get(caseId);
        return rows == null ? new List<Document_Category__c>() : rows;
    }

    /** The receipt this case already recorded, so re-opening the wizard edits it rather than adding a second. */
    private static Receipt_Log__c existingReceipt(Id caseId) {
        List<Receipt_Log__c> found = [
            SELECT Id, Opportunity__c, Case__c, Amount__c, Type__c, Receipt_Date__c,
                   Mode_of_Payment__c, Reference_Number__c, Bank__c, Remarks__c
            FROM Receipt_Log__c WHERE Case__c = :caseId WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    @AuraEnabled
    public static String saveBuyerDetailsAndCloseTask(String recordId, Case caseData, Receipt_Log__c receiptData) {
        try {
            Id caseId = resolveCaseId(recordId);
            if (caseId == null) {
                throw problem('Unable to locate related Case record.');
            }

            //  MANDATORY VALIDATION: Amount Settlement Type must not be blank
            if (String.isBlank(caseData.Amount_Settlement_Type__c)) {
                throw problem('Amount Settlement Type is mandatory. Please select a value before submitting.');
            }

            Case onFile = getCaseData(caseId);

            // STEP 1 again, on the server. The browser disables Next until every required folder holds
            // a file; this is what stops the same save arriving without them.
            WizardView docs = new WizardView();
            fillDocuments(docs, caseId);
            if (!docs.documentsComplete) {
                throw problem('Upload every required document before saving. Still missing: '
                    + String.join(docs.missingDocuments, ', ') + '.');
            }

            // STEP 3, and only where the chart asks for it. On Date DOA settles after the deed, so
            // there is no receipt to record yet and the screen never shows the step.
            Boolean needsReceipt = !settlesOnTheDay(caseData.Amount_Settlement_Type__c);
            if (needsReceipt) {
                if (onFile.Opportunity__c == null) {
                    throw problem('This case is not linked to a booking, so the receipt has nothing to '
                        + 'be tagged against. Set the Opportunity on the case first.');
                }
                validateReceipt(receiptData);
            }

            // A state without its country is not a valid address to Salesforce, so it is dropped rather
            // than failing the whole save
            if (String.isBlank(caseData.New_Buyer_Address__CountryCode__s)) {
                caseData.New_Buyer_Address__StateCode__s = null;
            }

            // 1. Reset Approval Status if previously Rejected
            if (caseData.DOA_Approval_Status__c == 'Rejected') {
                caseData.DOA_Approval_Status__c = 'Draft';
            }

            // 2. Update Case with New Buyer Details
            caseData.Id = caseId;
            update caseData;

            // 3. The receipt, tagged to the booking this case is about. It is saved BEFORE the task
            //    closes, because closing the task is what raises Finance's Confirm Payment task and
            //    the rule in Case_DeedOfAssignment looks for the receipt as the task goes.
            if (needsReceipt) {
                saveReceipt(receiptData, caseId, onFile.Opportunity__c);
            }

            // 4. Mark the "Verify & Upload Documents" Task as Completed cleanly
            List<Task> openVerifyTasks = [
                SELECT Id, Status, WhatId 
                FROM Task 
                WHERE WhatId = :caseId 
                  AND Subject LIKE '%Verify & Upload Documents%' 
                  AND Status != 'Closed'
                  AND Status != 'Completed'
            ];

            for (Task t : openVerifyTasks) {
                t.Status = 'Completed';
                t.Description = 'Documents verified and submitted via Next Action.';
            }
            if (!openVerifyTasks.isEmpty()) {
                update openVerifyTasks;
            }

            // Return the caseId so LWC knows which Case record to refresh
            return String.valueOf(caseId);

        } catch (AuraHandledException ahe) {
            throw ahe;
        } catch (DmlException refused) {
            // The rule's own words, not "Update failed. First exception on row 0 with id ...".
            throw problem(refused.getDmlMessage(0));
        } catch (Exception e) {
            System.debug('Error in saveBuyerDetailsAndCloseTask: ' + e.getMessage());
            throw problem(e.getMessage());
        }
    }

    /**
     * The declarations that decide which documents step 1 asks for (the Condition Field of a Document
     * Category): the first three on an individual buyer's checklist, the last three on a company's.
     */
    private static final Set<String> DECLARATIONS = new Set<String>{
        'Is_Dual_Citizen__c', 'Has_Power_of_Attorney__c', 'Passport_Expired__c',
        'Newly_Incorporated__c', 'Shareholder_Over_10_Percent__c', 'Form_13_20_40_Applicable__c'
    };

    /**
     * Saves one declaration the moment it is ticked, and returns the checklist it leads to.
     *
     * Saving at once is what makes the extra folder appear (CaseBuyerDetails.resyncChecklists adds
     * it), so the document can be uploaded on the same step. These ticks used to wait for the final
     * save: the task trigger then demanded the new document, the save was refused, and the folder it
     * needed was never made - a dual citizen or a buyer acting through an attorney could not get past
     * the first task at all.
     */
    @AuraEnabled
    public static WizardView saveDeclaration(String recordId, String fieldName, Boolean value) {
        Id caseId = resolveCaseId(recordId);
        if (caseId == null) {
            throw problem('Unable to locate related Case record.');
        }
        if (!DECLARATIONS.contains(fieldName)) {
            throw problem('That is not one of the declarations on this screen.');
        }
        Case record = new Case(Id = caseId);
        record.put(fieldName, value == true);
        try {
            update record;
        } catch (DmlException refused) {
            throw problem(refused.getDmlMessage(0));
        }
        WizardView view = new WizardView();
        fillDocuments(view, caseId);
        return view;
    }

    /** "On Date DOA" settles on the day; anything else - Before DOA - settles first. */
    private static Boolean settlesOnTheDay(String settlement) {
        return settlement != null
            && (settlement.equalsIgnoreCase('On Date DOA')
                || settlement.equalsIgnoreCase('On the date of DOA'));
    }

    private static void validateReceipt(Receipt_Log__c receipt) {
        List<String> blanks = new List<String>();
        if (receipt == null) {
            blanks.add('every receipt field');
        } else {
            if (receipt.Receipt_Date__c == null)                      { blanks.add('Receipt Date'); }
            if (receipt.Amount__c == null || receipt.Amount__c <= 0)  { blanks.add('Amount'); }
            if (String.isBlank(receipt.Mode_of_Payment__c))           { blanks.add('Mode of Payment'); }
            if (String.isBlank(receipt.Reference_Number__c))          { blanks.add('Reference / Cheque Number'); }
            if (String.isBlank(receipt.Bank__c))                      { blanks.add('Bank'); }
            if (String.isBlank(receipt.Type__c))                      { blanks.add('Receipt Type'); }
        }
        if (!blanks.isEmpty()) {
            throw problem('The receipt is missing ' + String.join(blanks, ', ')
                + '. A Before DOA case settles before the deed, so the receipt is recorded here.');
        }
        if (receipt.Receipt_Date__c > Date.today()) {
            throw problem('The Receipt Date cannot be in the future.');
        }
    }

    /** One receipt per case: the wizard can be re-opened, and a second row would double the money. */
    private static void saveReceipt(Receipt_Log__c entered, Id caseId, Id opportunityId) {
        Receipt_Log__c existing = existingReceipt(caseId);
        Receipt_Log__c record = new Receipt_Log__c();
        if (existing != null) {
            record.Id = existing.Id;
        }
        record.Case__c             = caseId;
        record.Opportunity__c      = opportunityId;
        record.Receipt_Date__c     = entered.Receipt_Date__c;
        record.Amount__c           = entered.Amount__c;
        record.Type__c             = entered.Type__c;
        record.Mode_of_Payment__c  = entered.Mode_of_Payment__c;
        record.Reference_Number__c = entered.Reference_Number__c;
        record.Bank__c             = entered.Bank__c;
        record.Remarks__c          = entered.Remarks__c;
        Database.upsert(record, AccessLevel.SYSTEM_MODE);
    }

    private static AuraHandledException problem(String message) {
        AuraHandledException raised = new AuraHandledException(message);
        raised.setMessage(message);
        return raised;
    }

    public static Id resolveCaseId(String recordIdStr) {
        if (String.isBlank(recordIdStr)) return null;
        Id recId = (Id) recordIdStr;
        String sObjName = recId.getSObjectType().getDescribe().getName();
        if (sObjName == 'Task') {
            Task t = [SELECT WhatId FROM Task WHERE Id = :recId LIMIT 1];
            return t.WhatId;
        }
        return recId;
    }

    /* ================= ADDRESS PICKLISTS =================
       Country and state are the org's restricted country/state picklists, and state is dependent on
       country, so the screen may only offer the states Salesforce will actually accept for the country
       chosen. Apex describe does not expose that dependency, but serialising the picklist entries does:
       each entry carries a validFor bitmap whose bits line up with the positions of the country values.
    */

    private static final Map<String, Integer> HEX_DIGITS = new Map<String, Integer>{
        '0' => 0, '1' => 1, '2' => 2, '3' => 3, '4' => 4, '5' => 5, '6' => 6, '7' => 7,
        '8' => 8, '9' => 9, 'a' => 10, 'b' => 11, 'c' => 12, 'd' => 13, 'e' => 14, 'f' => 15
    };

    @AuraEnabled(cacheable=true)
    public static List<Option> getCountryOptions() {
        List<Option> options = new List<Option>();
        for (Schema.PicklistEntry entry : Case.New_Buyer_Address__CountryCode__s.getDescribe().getPicklistValues()) {
            options.add(new Option(entry.getLabel(), entry.getValue()));
        }
        return options;
    }

    @AuraEnabled(cacheable=true)
    public static List<Option> getStateOptions(String countryCode) {
        List<Option> options = new List<Option>();
        Integer position = countryPosition(countryCode);
        if (position < 0) {
            return options;
        }
        Integer byteIndex = position / 8;
        Integer bitMask = 128 >> Math.mod(position, 8);

        List<Object> entries = (List<Object>) JSON.deserializeUntyped(
            JSON.serialize(Case.New_Buyer_Address__StateCode__s.getDescribe().getPicklistValues())
        );
        for (Object raw : entries) {
            Map<String, Object> entry = (Map<String, Object>) raw;
            if (isValidFor(entry, byteIndex, bitMask)) {
                options.add(new Option((String) entry.get('label'), (String) entry.get('value')));
            }
        }
        return options;
    }

    // Where a country sits in its own picklist: that position is the bit to look for in validFor
    private static Integer countryPosition(String countryCode) {
        if (String.isBlank(countryCode)) {
            return -1;
        }
        Integer position = 0;
        for (Schema.PicklistEntry entry : Case.New_Buyer_Address__CountryCode__s.getDescribe().getPicklistValues()) {
            if (entry.getValue() == countryCode) {
                return position;
            }
            position++;
        }
        return -1;
    }

    private static Boolean isValidFor(Map<String, Object> entry, Integer byteIndex, Integer bitMask) {
        String encoded = (String) entry.get('validFor');
        if (String.isBlank(encoded)) {
            return false;
        }
        String bits = EncodingUtil.convertToHex(EncodingUtil.base64Decode(encoded)).toLowerCase();
        if (bits.length() < (byteIndex + 1) * 2) {
            return false;
        }
        Integer theByte = HEX_DIGITS.get(bits.substring(byteIndex * 2, byteIndex * 2 + 1)) * 16
                        + HEX_DIGITS.get(bits.substring(byteIndex * 2 + 1, byteIndex * 2 + 2));
        return (theByte & bitMask) != 0;
    }

    public class Option {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        public Option(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }
}