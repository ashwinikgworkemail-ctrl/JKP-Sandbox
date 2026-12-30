/**
 * The three Next Action screens of the Addendum lane that adds a co-purchaser (BRD ACP 02, 04, 06).
 *
 * One class, because it is one flow: the screens differ only in which step of it they finish, and
 * splitting them would mean three copies of the same case lookup, the same folder lookup and the
 * same task closure.
 *
 * What each screen closes is left to the task trigger to check. Case_AddingCoPurchaser enforces
 * every BRD rule on the save itself, so a closure from here and a closure typed straight into the
 * Status picklist are held to exactly the same standard - and what comes back is turned into
 * something a person can act on rather than a raw DML message.
 */
public without sharing class AddendumCoPurchaserController {

    // ====================================================================================
    // WHAT THE SCREENS SHOW
    // ====================================================================================
    public class Folder {
        @AuraEnabled public Id documentId;
        @AuraEnabled public String name;
        @AuraEnabled public Boolean mandatory = false;
        @AuraEnabled public Integer fileCount = 0;
        @AuraEnabled public Boolean hasFile { get { return fileCount > 0; } }
    }

    public class CoPurchaserView {
        @AuraEnabled public Id caseId;
        // Which of the three steps this ticket is actually waiting on. The screen is one screen and
        // shows the panel for that step: the Next Action wrapper hands it the CASE, not the task,
        // so there is nothing else to tell CS, Legal and CS apart by.
        @AuraEnabled public String openStep;
        @AuraEnabled public String openTaskOwner;
        @AuraEnabled public Boolean isCoPurchaserLane = false;
        @AuraEnabled public String caseNumber;
        @AuraEnabled public String subType;
        @AuraEnabled public String bookingName;
        @AuraEnabled public String unitName;
        @AuraEnabled public String projectName;
        @AuraEnabled public String existingPurchaser;
        @AuraEnabled public String existingPurchaserEmail;
        @AuraEnabled public Boolean hasBooking = false;

        @AuraEnabled public String salutation;
        @AuraEnabled public String firstName;
        @AuraEnabled public String lastName;
        @AuraEnabled public String phone;
        @AuraEnabled public String email;
        @AuraEnabled public String nic;
        @AuraEnabled public Boolean passportExpired = false;
        @AuraEnabled public Boolean dualCitizen = false;
        @AuraEnabled public Boolean powerOfAttorney = false;

        @AuraEnabled public String street;
        @AuraEnabled public String city;
        @AuraEnabled public String stateCode;
        @AuraEnabled public String postalCode;
        @AuraEnabled public String countryCode;
        @AuraEnabled public Boolean sameAddress = true;
        @AuraEnabled public String cStreet;
        @AuraEnabled public String cCity;
        @AuraEnabled public String cStateCode;
        @AuraEnabled public String cPostalCode;
        @AuraEnabled public String cCountryCode;

        @AuraEnabled public Date signingDate;
        @AuraEnabled public Date uploadDate;
        @AuraEnabled public String complianceOutcome;
        @AuraEnabled public List<Folder> folders = new List<Folder>();
        @AuraEnabled public List<Option> salutationOptions = new List<Option>();
    }

    public class Option {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
        public Option(String label, String value) {
            this.label = label;
            this.value = value;
        }
    }

    // ====================================================================================
    // LOADING
    // ====================================================================================
    @AuraEnabled
    public static CoPurchaserView load(String recordId) {
        Id caseId = resolveCaseId(recordId);
        if (caseId == null) {
            throw problem('This screen could not work out which case it belongs to.');
        }
        List<Case> cases = [
            SELECT Id, CaseNumber, Type, Sub_Type__c, Opportunity__c, Opportunity__r.Name,
                   Unit__r.Unit_Name_Code__c, Project__r.Name, Name__c, Email__c, ContactEmail,
                   Account.Name, Compliance_Outcome__c, Signing_Date__c, Upload_Date__c,
                   Co_Purchaser_Salutation__c, Co_Purchaser_First_Name__c, Co_Purchaser_Last_Name__c,
                   Co_Purchaser_Phone__c, Co_Purchaser_Email__c, Co_Purchaser_NIC__c,
                   Co_Purchaser_Same_Address__c,
                   Passport_Expired__c, Is_Dual_Citizen__c, Has_Power_of_Attorney__c,
                   Co_Purchaser_Permanent_Address__Street__s, Co_Purchaser_Permanent_Address__City__s,
                   Co_Purchaser_Permanent_Address__StateCode__s,
                   Co_Purchaser_Permanent_Address__PostalCode__s,
                   Co_Purchaser_Permanent_Address__CountryCode__s,
                   Co_Purchaser_Communication_Address__Street__s,
                   Co_Purchaser_Communication_Address__City__s,
                   Co_Purchaser_Communication_Address__StateCode__s,
                   Co_Purchaser_Communication_Address__PostalCode__s,
                   Co_Purchaser_Communication_Address__CountryCode__s
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        if (cases.isEmpty()) {
            throw problem('That case could not be read.');
        }
        Case record = cases[0];

        CoPurchaserView view = new CoPurchaserView();
        view.caseId        = record.Id;
        view.caseNumber    = record.CaseNumber;
        view.subType       = record.Sub_Type__c;
        view.hasBooking    = record.Opportunity__c != null;
        view.bookingName   = record.Opportunity__r == null ? null : record.Opportunity__r.Name;
        view.unitName      = record.Unit__r == null ? null : record.Unit__r.Unit_Name_Code__c;
        view.projectName   = record.Project__r == null ? null : record.Project__r.Name;
        view.existingPurchaser = String.isNotBlank(record.Name__c)
            ? record.Name__c
            : (record.Account == null ? null : record.Account.Name);
        view.existingPurchaserEmail = String.isNotBlank(record.Email__c)
            ? record.Email__c : record.ContactEmail;

        view.salutation      = record.Co_Purchaser_Salutation__c;
        view.firstName       = record.Co_Purchaser_First_Name__c;
        view.lastName        = record.Co_Purchaser_Last_Name__c;
        view.phone           = record.Co_Purchaser_Phone__c;
        view.email           = record.Co_Purchaser_Email__c;
        view.nic             = record.Co_Purchaser_NIC__c;
        view.passportExpired = record.Passport_Expired__c == true;
        view.dualCitizen     = record.Is_Dual_Citizen__c == true;
        view.powerOfAttorney = record.Has_Power_of_Attorney__c == true;

        view.street      = record.Co_Purchaser_Permanent_Address__Street__s;
        view.city        = record.Co_Purchaser_Permanent_Address__City__s;
        view.stateCode   = record.Co_Purchaser_Permanent_Address__StateCode__s;
        view.postalCode  = record.Co_Purchaser_Permanent_Address__PostalCode__s;
        view.countryCode = record.Co_Purchaser_Permanent_Address__CountryCode__s;
        view.sameAddress = record.Co_Purchaser_Same_Address__c != false;
        view.cStreet      = record.Co_Purchaser_Communication_Address__Street__s;
        view.cCity        = record.Co_Purchaser_Communication_Address__City__s;
        view.cStateCode   = record.Co_Purchaser_Communication_Address__StateCode__s;
        view.cPostalCode  = record.Co_Purchaser_Communication_Address__PostalCode__s;
        view.cCountryCode = record.Co_Purchaser_Communication_Address__CountryCode__s;

        view.signingDate       = record.Signing_Date__c;
        view.uploadDate        = record.Upload_Date__c;
        view.complianceOutcome = record.Compliance_Outcome__c;

        for (Schema.PicklistEntry entry : Case.Co_Purchaser_Salutation__c.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                view.salutationOptions.add(new Option(entry.getLabel(), entry.getValue()));
            }
        }
        view.folders = foldersOf(record);
        // Only this lane fills the step. "Confirm Addendum" is also the Legal task of every OTHER
        // addendum - a car park, a price change - and those are a different flow with a different
        // checklist, so the screen says so rather than quietly acting on one of them.
        view.isCoPurchaserLane = Case_AddingCoPurchaser.isCoPurchaserAddendum(record);
        if (view.isCoPurchaserLane) {
            fillOpenStep(view, record.Id);
        }
        return view;
    }

    // The steps in the order they run, so the earliest open one wins if a ticket somehow has two.
    private static final List<String> SEQUENCE = new List<String>{
        Case_AddingCoPurchaser.TASK_VERIFY_DOCS,
        Case_AddingCoPurchaser.TASK_CONFIRM_ADDENDUM,
        Case_AddingCoPurchaser.TASK_SIGNING
    };

    private static void fillOpenStep(CoPurchaserView view, Id caseId) {
        Map<String, Task> openBySubject = new Map<String, Task>();
        for (Task open : [
            SELECT Id, Subject, Owner.Name FROM Task
            WHERE WhatId = :caseId AND Subject IN :SEQUENCE
              AND Status != 'Closed' AND Status != 'Completed'
            WITH SYSTEM_MODE ORDER BY CreatedDate
        ]) {
            if (!openBySubject.containsKey(open.Subject)) {
                openBySubject.put(open.Subject, open);
            }
        }
        for (String step : SEQUENCE) {
            Task open = openBySubject.get(step);
            if (open != null) {
                view.openStep = step;
                view.openTaskOwner = open.Owner == null ? null : open.Owner.Name;
                return;
            }
        }
    }

    /** The folder list on its own, for refreshing the screen after a file goes up. */
    @AuraEnabled
    public static List<Folder> refreshFolders(String recordId) {
        Id caseId = resolveCaseId(recordId);
        List<Case> cases = [
            SELECT Id, Type, Sub_Type__c, New_Buyer_Type__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        return cases.isEmpty() ? new List<Folder>() : foldersOf(cases[0]);
    }

    /**
     * The case's document folders, each marked with whether the checklist makes it mandatory and
     * whether anything has been put in it yet.
     *
     * Both halves are read from the records themselves - the folders from Document__c and the
     * obligation from the Document Master - so this screen can never demand something different
     * from what the task trigger will demand a moment later.
     */
    private static List<Folder> foldersOf(Case record) {
        Map<String, Boolean> mandatoryByName = new Map<String, Boolean>();
        Map<Id, List<Document_Category__c>> checklists =
            DocumentCreationHandler.checklistsFor(new List<SObject>{ record });
        for (Document_Category__c category : checklists.get(record.Id)) {
            mandatoryByName.put(category.Name, category.Mandatory__c == true);
        }

        List<Folder> folders = new List<Folder>();
        Map<Id, Folder> byId = new Map<Id, Folder>();
        for (Document__c doc : [
            SELECT Id, Name FROM Document__c
            WHERE Case__c = :record.Id WITH SYSTEM_MODE ORDER BY CreatedDate, Name
        ]) {
            Folder folder = new Folder();
            folder.documentId = doc.Id;
            folder.name = doc.Name;
            folder.mandatory = mandatoryByName.get(doc.Name) == true;
            folders.add(folder);
            byId.put(doc.Id, folder);
        }
        if (byId.isEmpty()) {
            return folders;
        }
        for (AggregateResult row : [
            SELECT Document__c held, COUNT(Id) howMany FROM Sub_Document__c
            WHERE Document__c IN :byId.keySet() WITH SYSTEM_MODE GROUP BY Document__c
        ]) {
            byId.get((Id) row.get('held')).fileCount = (Integer) row.get('howMany');
        }
        return folders;
    }

    // ====================================================================================
    // STEP 1 - VERIFY & UPLOAD CO-PURCHASER DOCUMENTS (ACP 02)
    // ====================================================================================
    /** Saves what has been typed so far without finishing the step. */
    @AuraEnabled
    public static Id saveDetails(String recordId, Map<String, Object> details) {
        Id caseId = resolveCaseId(recordId);
        Database.update(caseFrom(caseId, details), AccessLevel.SYSTEM_MODE);
        return caseId;
    }

    @AuraEnabled
    public static Id saveAndCloseVerifyTask(String recordId, Map<String, Object> details) {
        Id caseId = resolveCaseId(recordId);
        Savepoint before = Database.setSavepoint();
        try {
            Database.update(caseFrom(caseId, details), AccessLevel.SYSTEM_MODE);
            closeOpenTask(caseId, Case_AddingCoPurchaser.TASK_VERIFY_DOCS);
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    /**
     * Builds the case from what the screen sent. Only the fields this step owns are touched - a key
     * the screen did not send leaves the field alone rather than blanking it.
     */
    private static Case caseFrom(Id caseId, Map<String, Object> details) {
        Case record = new Case(Id = caseId);
        Map<String, String> plain = new Map<String, String>{
            'salutation'  => 'Co_Purchaser_Salutation__c',
            'firstName'   => 'Co_Purchaser_First_Name__c',
            'lastName'    => 'Co_Purchaser_Last_Name__c',
            'phone'       => 'Co_Purchaser_Phone__c',
            'email'       => 'Co_Purchaser_Email__c',
            'nic'         => 'Co_Purchaser_NIC__c',
            'street'      => 'Co_Purchaser_Permanent_Address__Street__s',
            'city'        => 'Co_Purchaser_Permanent_Address__City__s',
            'stateCode'   => 'Co_Purchaser_Permanent_Address__StateCode__s',
            'postalCode'  => 'Co_Purchaser_Permanent_Address__PostalCode__s',
            'countryCode' => 'Co_Purchaser_Permanent_Address__CountryCode__s',
            'cStreet'      => 'Co_Purchaser_Communication_Address__Street__s',
            'cCity'        => 'Co_Purchaser_Communication_Address__City__s',
            'cStateCode'   => 'Co_Purchaser_Communication_Address__StateCode__s',
            'cPostalCode'  => 'Co_Purchaser_Communication_Address__PostalCode__s',
            'cCountryCode' => 'Co_Purchaser_Communication_Address__CountryCode__s'
        };
        for (String key : plain.keySet()) {
            if (details.containsKey(key)) {
                Object given = details.get(key);
                record.put(plain.get(key), given == null ? null : String.valueOf(given));
            }
        }
        Map<String, String> ticks = new Map<String, String>{
            'sameAddress'     => 'Co_Purchaser_Same_Address__c',
            'passportExpired' => 'Passport_Expired__c',
            'dualCitizen'     => 'Is_Dual_Citizen__c',
            'powerOfAttorney' => 'Has_Power_of_Attorney__c'
        };
        for (String key : ticks.keySet()) {
            if (details.containsKey(key)) {
                record.put(ticks.get(key), details.get(key) == true);
            }
        }
        // A state without its country is not an address Salesforce will accept, so it goes with it
        // rather than failing the whole save.
        if (String.isBlank(record.Co_Purchaser_Permanent_Address__CountryCode__s)) {
            record.Co_Purchaser_Permanent_Address__StateCode__s = null;
        }
        if (String.isBlank(record.Co_Purchaser_Communication_Address__CountryCode__s)) {
            record.Co_Purchaser_Communication_Address__StateCode__s = null;
        }
        return record;
    }

    // ====================================================================================
    // STEP 2 - CONFIRM ADDENDUM (ACP 04)
    // ====================================================================================
    @AuraEnabled
    public static Id confirmAddendum(String recordId, String remarks, String dgpId) {
        Id caseId = resolveCaseId(recordId);
        // ACP 04 with the team's CLM addendum: the generated PDF is filed in Confirmed Addendum first -
        // callouts before anything is written - and the lane emails that same PDF as the task closes.
        CaseClmDocuments.Filing filing;
        if (String.isNotBlank(dgpId)) {
            try {
                filing = CaseClmDocuments.prepare(caseId, dgpId, CaseClmDocuments.FOLDER_ADDENDUM);
            } catch (Exception e) {
                throw problem(plainly(e));
            }
        }
        Savepoint before = Database.setSavepoint();
        try {
            if (filing != null) {
                CaseClmDocuments.commitFiling(filing);
            }
            // Legal's note belongs on Legal's own task, where it sits next to what they were asked
            // to do. Compliance Comments is Compliance's field and saying so here would put one
            // team's words under another team's name.
            closeOpenTask(caseId, Case_AddingCoPurchaser.TASK_CONFIRM_ADDENDUM, remarks);
            if (filing != null) {
                CaseClmDocuments.failIfRefused(caseId);
                CaseClmDocuments.discardGenerated(caseId, dgpId);
            }
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    // ====================================================================================
    // STEP 3 - SIGNING (ACP 06)
    // ====================================================================================
    @AuraEnabled
    public static Id recordSigning(String recordId, String signingDate, String uploadDate) {
        Id caseId = resolveCaseId(recordId);
        Savepoint before = Database.setSavepoint();
        try {
            Database.update(new Case(
                Id = caseId,
                Signing_Date__c = asDate(signingDate),
                Upload_Date__c  = asDate(uploadDate)
            ), AccessLevel.SYSTEM_MODE);
            closeOpenTask(caseId, Case_AddingCoPurchaser.TASK_SIGNING);
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    // ====================================================================================
    // SHARED
    // ====================================================================================
    /**
     * Closes the one open task of that step. Updating it rather than inserting a closed one is what
     * makes the task trigger run its rules and the next step appear.
     */
    private static void closeOpenTask(Id caseId, String subject) {
        closeOpenTask(caseId, subject, null);
    }

    private static void closeOpenTask(Id caseId, String subject, String remarks) {
        List<Task> open = [
            SELECT Id, Status, Description FROM Task
            WHERE WhatId = :caseId AND Subject = :subject
              AND Status != 'Closed' AND Status != 'Completed'
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC
        ];
        if (open.isEmpty()) {
            throw problem('There is no open "' + subject + '" task on this case. It may already '
                + 'have been closed by somebody else - refresh the case to see where it has got to.');
        }
        String note = String.isBlank(remarks) ? null
            : '\n\n--- Closed ' + Date.today().format() + ' by ' + UserInfo.getName() + ' ---\n'
              + remarks.trim();
        for (Task t : open) {
            t.Status = 'Completed';
            if (note != null) {
                t.Description = (String.isBlank(t.Description) ? '' : t.Description) + note;
            }
        }
        Database.update(open, AccessLevel.SYSTEM_MODE);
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

    /**
     * The message a validation put on the task, without the machinery around it. A refused closure
     * arrives as "FIELD_CUSTOM_VALIDATION_EXCEPTION, Before closing this task, ...: []" and the
     * part worth showing anybody is the sentence in the middle.
     */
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

    // ====================================================================================
    // ADDRESS PICKLISTS
    // ====================================================================================
    /*
     * Country and state are the org's restricted country/state picklists and state depends on
     * country, so the screen may only offer the states Salesforce will accept for the country
     * chosen. Apex describe does not expose that dependency; serialising the entries does - each
     * carries a validFor bitmap whose bits line up with the positions of the country values.
     */
    private static final Map<String, Integer> HEX_DIGITS = new Map<String, Integer>{
        '0' => 0, '1' => 1, '2' => 2, '3' => 3, '4' => 4, '5' => 5, '6' => 6, '7' => 7,
        '8' => 8, '9' => 9, 'a' => 10, 'b' => 11, 'c' => 12, 'd' => 13, 'e' => 14, 'f' => 15
    };

    @AuraEnabled(cacheable=true)
    public static List<Option> getCountryOptions() {
        List<Option> options = new List<Option>();
        for (Schema.PicklistEntry entry :
                Case.Co_Purchaser_Permanent_Address__CountryCode__s.getDescribe().getPicklistValues()) {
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

        List<Object> entries = (List<Object>) JSON.deserializeUntyped(JSON.serialize(
            Case.Co_Purchaser_Permanent_Address__StateCode__s.getDescribe().getPicklistValues()));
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
        for (Schema.PicklistEntry entry :
                Case.Co_Purchaser_Permanent_Address__CountryCode__s.getDescribe().getPicklistValues()) {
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
}