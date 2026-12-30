public with sharing class BookingFormController {

    static final String OPP_APPLICATION_DATE = 'Application_Date__c';

    static final Pattern EMAIL_PATTERN = Pattern.compile('^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$');
    static final Pattern PHONE_PATTERN = Pattern.compile('^[0-9+()\\-.\\s]{5,25}$');

    // SW 19: checklist files are images or PDFs (the SharePoint uploader also takes MP4, which KYC documents are not)
    static final Set<String> DOCUMENT_EXTENSIONS = new Set<String>{ 'pdf', 'jpg', 'jpeg', 'png' };

    public class ApplicantDto {
        @AuraEnabled public String clientKey;
        @AuraEnabled public Id applicantId;
        @AuraEnabled public Id accountId;
        @AuraEnabled public Id contactId;
        @AuraEnabled public Boolean isPrimary;
        @AuraEnabled public String accountName;
        @AuraEnabled public String salutation;
        @AuraEnabled public String firstName;
        @AuraEnabled public String lastName;
        @AuraEnabled public String gender;
        @AuraEnabled public Date dateOfBirth;
        @AuraEnabled public String accountPhone;
        @AuraEnabled public String contactPhone;
        @AuraEnabled public String accountEmail;
        @AuraEnabled public String contactEmail;
        @AuraEnabled public String tin;
        @AuraEnabled public String passport;
        @AuraEnabled public String nationality;
        @AuraEnabled public Boolean sameAsPermanent;
        @AuraEnabled public String street;
        @AuraEnabled public String city;
        @AuraEnabled public String country;
        @AuraEnabled public String stateProvince;
        @AuraEnabled public String postalCode;
        @AuraEnabled public String cStreet;
        @AuraEnabled public String cCity;
        @AuraEnabled public String cCountry;
        @AuraEnabled public String cState;
        @AuraEnabled public String cPostalCode;
        @AuraEnabled public String photoFileName;
        @AuraEnabled public String photoContentType;
        @AuraEnabled public String photoBase64;
        @AuraEnabled public String warning;
        /** SPA documents (SW 18/19): this applicant's checklist for their Customer Type, with what is uploaded. */
        @AuraEnabled public List<SpaDocumentChecklist.Item> documents;
        /** No SPA document list for the account's Customer Type. */
        @AuraEnabled public String documentsProblem;
    }

    public class BookingFormData {
        @AuraEnabled public Id opportunityId;
        @AuraEnabled public String stageName;
        @AuraEnabled public String applicationDate;
        @AuraEnabled public String projectName;
        @AuraEnabled public String unitNumber;
        @AuraEnabled public String unitType;
        @AuraEnabled public Decimal superBuiltUpArea;
        @AuraEnabled public Boolean accountEmailEnabled;
        @AuraEnabled public Boolean usesAddressCodes;
        @AuraEnabled public List<ApplicantDto> applicants = new List<ApplicantDto>();
        /** SPA documents are collected now: Collect Documents for SPA is open, or the booking is at SPA Creation. */
        @AuraEnabled public Boolean documentsOpen;
    }

    public class FieldError {
        @AuraEnabled public String clientKey;
        @AuraEnabled public String field;
        @AuraEnabled public String message;
        public FieldError(String clientKeyValue, String fieldName, String messageText) {
            clientKey = clientKeyValue;
            field = fieldName;
            message = messageText;
        }
    }

    public class SaveResult {
        @AuraEnabled public Boolean success = false;
        @AuraEnabled public String message;
        @AuraEnabled public List<FieldError> errors = new List<FieldError>();
        @AuraEnabled public BookingFormData data;
    }

    public class DeleteResult {
        @AuraEnabled public Boolean success = false;
        @AuraEnabled public String message;
    }

    public class DocumentResult {
        @AuraEnabled public Boolean success = false;
        @AuraEnabled public String message;
        // the applicant's SPA checklist after the upload, so the screen shows what is still to come
        @AuraEnabled public List<SpaDocumentChecklist.Item> documents;
        // prepareApplicantDocument: the My Documents folder (Document__c) the browser uploads the file into
        @AuraEnabled public Id folderId;
    }

    @AuraEnabled
    public static BookingFormData getBookingFormData(Id opportunityId) {
        try {
            if (opportunityId == null) {
                throw new IllegalArgumentException('Opportunity Id is required.');
            }
            List<SObject> opportunities = Database.queryWithBinds('SELECT Id, StageName, ' + OPP_APPLICATION_DATE + ', Project__r.Name, Unit__r.Unit_Name_Code__c, Unit__r.Unit_Type__c, Unit__r.Super_Built_Up_Area_sq_ft__c FROM Opportunity WHERE Id = :opportunityId LIMIT 1',new Map<String, Object>{ 'opportunityId' => opportunityId }, AccessLevel.USER_MODE);
            if (opportunities.isEmpty()) {
                throw new IllegalArgumentException('Opportunity not found or you do not have access to it.');
            }
            SObject opportunityRecord = opportunities[0];
            SObject projectRecord = opportunityRecord.getSObject('Project__r');
            SObject unitRecord = opportunityRecord.getSObject('Unit__r');

            BookingFormData formData = new BookingFormData();
            formData.opportunityId = opportunityId;
            formData.stageName = (String) opportunityRecord.get('StageName');
            Date savedApplicationDate = (Date) opportunityRecord.get(OPP_APPLICATION_DATE);
            formData.applicationDate = String.valueOf(savedApplicationDate != null ? savedApplicationDate : Date.today());
            formData.projectName = projectRecord == null ? null : (String) projectRecord.get('Name');
            formData.unitNumber = unitRecord == null ? null : (String) unitRecord.get('Unit_Name_Code__c');
            formData.unitType = unitRecord == null ? null : String.valueOf(unitRecord.get('Unit_Type__c'));
            formData.superBuiltUpArea = unitRecord == null ? null : (Decimal) unitRecord.get('Super_Built_Up_Area_sq_ft__c');
            formData.accountEmailEnabled = accountEmailEnabled();
            formData.usesAddressCodes = usesCodes();
            formData.applicants = buildApplicants(loadOpportunityApplicants(opportunityId).values());
            addSpaDocuments(formData);
            return formData;
        } catch (Exception caughtException) {
            throw toAuraException('Unable to load the booking form.', caughtException);
        }
    }

    @AuraEnabled
    public static ApplicantDto getPartyDetails(Id opportunityId, Id accountId, Id contactId) {
        try {
            if (accountId == null) { throw new IllegalArgumentException('Account is required.'); }
            List<SObject> accounts = queryAccounts(new Set<Id>{ accountId });
            if (accounts.isEmpty()) { throw new IllegalArgumentException('Account not found or not accessible.'); }
            List<Contact> accountContacts = [SELECT Id, AccountId, Salutation, FirstName, LastName, Phone, Email FROM Contact WHERE AccountId = :accountId WITH USER_MODE ORDER BY CreatedDate ASC LIMIT 200];
            Contact chosenContact;
            for (Contact contactRecord : accountContacts) {
                if (contactId != null && contactRecord.Id == contactId) { chosenContact = contactRecord; break; }
                if (chosenContact == null) { chosenContact = contactRecord; }
            }
            if (contactId != null && chosenContact != null && chosenContact.Id != contactId) {
                chosenContact = accountContacts[0];
            }
            return buildDto(accounts[0], chosenContact, null);
        } catch (Exception caughtException) {
            throw toAuraException('Unable to load the selected applicant.', caughtException);
        }
    }

    @AuraEnabled
    public static SaveResult saveBookingForm(Id opportunityId, String applicationDate, String applicantsJson) {
        SaveResult saveResult = new SaveResult();
        Savepoint databaseSavepoint;
        try {
            List<ApplicantDto> applicantDtos = (List<ApplicantDto>) JSON.deserialize(applicantsJson, List<ApplicantDto>.class);
            if (applicantDtos == null || applicantDtos.isEmpty()) {
                saveResult.message = 'There is nothing to save.';
                return saveResult;
            }

            List<Opportunity> opportunities = [SELECT Id FROM Opportunity WHERE Id = :opportunityId WITH USER_MODE LIMIT 1];
            if (opportunities.isEmpty()) {
                saveResult.message = 'Opportunity not found or not accessible.';
                return saveResult;
            }
            Date parsedApplicationDate = parseDate(applicationDate);
            if (parsedApplicationDate == null) {
                saveResult.errors.add(new FieldError('form', 'applicationDate', 'Enter a valid application date.'));
                saveResult.message = 'Please correct the highlighted fields.';
                return saveResult;
            }

            Map<Id, SObject> existingApplicantsById = loadOpportunityApplicants(opportunityId);
            Set<Id> accountIdsAlreadyOnOpportunity = new Set<Id>();
            Boolean opportunityHasPrimary = false;
            for (SObject existingApplicant : existingApplicantsById.values()) {
                accountIdsAlreadyOnOpportunity.add((Id) existingApplicant.get('Account__c'));
                if ((Boolean) existingApplicant.get('isPrimary__c') == true) { opportunityHasPrimary = true; }
            }

            Set<Id> accountIdsSeenInRequest = new Set<Id>();
            Set<Id> accountIdsToCheck = new Set<Id>();
            Set<Id> contactIdsToCheck = new Set<Id>();
            List<ApplicantDto> applicantsToCreate = new List<ApplicantDto>();
            for (ApplicantDto applicantDto : applicantDtos) {
                validate(applicantDto, existingApplicantsById, accountIdsAlreadyOnOpportunity,accountIdsSeenInRequest, saveResult.errors);
                if (isCreate(applicantDto)) { applicantsToCreate.add(applicantDto); }
                if (applicantDto.accountId != null) { accountIdsToCheck.add(applicantDto.accountId); }
                if (applicantDto.contactId != null) { contactIdsToCheck.add(applicantDto.contactId); }
            }
            if (!saveResult.errors.isEmpty()) {
                saveResult.message = 'Please correct the highlighted fields.';
                return saveResult;
            }

            Map<Id, SObject> accountsById = new Map<Id, SObject>(queryAccounts(accountIdsToCheck));
            Map<Id, Contact> contactsById = new Map<Id, Contact>([SELECT Id, AccountId FROM Contact WHERE Id IN :contactIdsToCheck WITH USER_MODE]);
            for (ApplicantDto applicantDto : applicantDtos) {
                if (isCreate(applicantDto)) { continue; }
                if (!accountsById.containsKey(applicantDto.accountId)) {
                    saveResult.errors.add(new FieldError(applicantDto.clientKey, 'accountId','Account not found or not accessible.'));
                }
                Contact linkedContact = contactsById.get(applicantDto.contactId);
                if (linkedContact == null || linkedContact.AccountId != applicantDto.accountId) {
                    saveResult.errors.add(new FieldError(applicantDto.clientKey, 'general','The Contact does not belong to the selected Account.'));
                }
            }

            Map<String, Account> matchingAccountsByKey = findMatchingAccounts(applicantsToCreate);
            validateNewApplicantMatches(applicantsToCreate, matchingAccountsByKey, accountIdsAlreadyOnOpportunity,accountIdsSeenInRequest, saveResult.errors);
            if (!saveResult.errors.isEmpty()) {
                saveResult.message = 'Please correct the highlighted fields.';
                return saveResult;
            }

            Boolean usesCountryStateCodes = usesCodes();
            Boolean hasAccountEmailField = accountEmailEnabled();
            List<Account> accountsToUpdate = new List<Account>();
            List<Contact> contactsToUpdate = new List<Contact>();
            List<SObject> applicantsToInsert = new List<SObject>();
            List<SObject> applicantsToUpdate = new List<SObject>();
            Boolean primaryAlreadyAssigned = opportunityHasPrimary;
            List<Boolean> primaryFlagsForNewApplicants = new List<Boolean>();

            for (ApplicantDto applicantDto : applicantDtos) {
                if (isCreate(applicantDto)) {
                    primaryFlagsForNewApplicants.add(!primaryAlreadyAssigned);
                    primaryAlreadyAssigned = true;
                    continue;
                }
                Account accountToUpdate = new Account(Id = applicantDto.accountId);
                applyAccountFields(accountToUpdate, applicantDto, usesCountryStateCodes, hasAccountEmailField,applicantDto.accountPhone, applicantDto.accountEmail);
                accountsToUpdate.add(accountToUpdate);

                contactsToUpdate.add(new Contact(
                    Id = applicantDto.contactId, Salutation = nz(applicantDto.salutation),
                    FirstName = nz(applicantDto.firstName), LastName = nz(applicantDto.lastName),
                    Phone = nz(applicantDto.contactPhone), Email = nz(applicantDto.contactEmail)));

                if (applicantDto.applicantId == null) {
                    SObject newApplicantRecord = Schema.getGlobalDescribe().get('Applicant__c').newSObject();
                    newApplicantRecord.put('Opportunity__c', opportunityId);
                    newApplicantRecord.put('Account__c', applicantDto.accountId);
                    newApplicantRecord.put('Contact__c', applicantDto.contactId);
                    newApplicantRecord.put('isPrimary__c', !primaryAlreadyAssigned);
                    primaryAlreadyAssigned = true;
                    applicantsToInsert.add(newApplicantRecord);
                } else if (existingApplicantsById.get(applicantDto.applicantId).get('Contact__c') == null) {
                    SObject applicantUpdate = Schema.getGlobalDescribe().get('Applicant__c').newSObject(applicantDto.applicantId);
                    applicantUpdate.put('Contact__c', applicantDto.contactId);
                    applicantsToUpdate.add(applicantUpdate);
                }
            }

            databaseSavepoint = Database.setSavepoint();
            Opportunity opportunityToUpdate = new Opportunity(Id = opportunityId);
            opportunityToUpdate.put(OPP_APPLICATION_DATE, parsedApplicationDate);
            update as user opportunityToUpdate;
            update as user accountsToUpdate;
            update as user contactsToUpdate;
            if (!applicantsToInsert.isEmpty()) { insert as user applicantsToInsert; }
            if (!applicantsToUpdate.isEmpty()) { update as user applicantsToUpdate; }
            if (!applicantsToCreate.isEmpty()) {
                createNewApplicants(opportunityId, applicantsToCreate, primaryFlagsForNewApplicants,matchingAccountsByKey, usesCountryStateCodes, hasAccountEmailField);
            }

            saveResult.success = true;
            saveResult.message = 'Booking form saved.';
            saveResult.data = getBookingFormData(opportunityId);
            return saveResult;
        } catch (DmlException caughtDmlException) {
            if (databaseSavepoint != null) { Database.rollback(databaseSavepoint); }
            saveResult.success = false;
            saveResult.message = caughtDmlException.getDmlMessage(0);
            return saveResult;
        } catch (Exception caughtException) {
            if (databaseSavepoint != null) { Database.rollback(databaseSavepoint); }
            saveResult.success = false;
            saveResult.message = 'Unable to save the booking form. ' + caughtException.getMessage();
            return saveResult;
        }
    }

    @AuraEnabled
    public static DeleteResult deleteApplicant(Id applicantId, Id opportunityId) {
        DeleteResult deleteResult = new DeleteResult();
        try {
            Map<Id, SObject> existingApplicantsById = loadOpportunityApplicants(opportunityId);
            SObject applicantRecord = existingApplicantsById.get(applicantId);
            if (applicantRecord == null) {
                deleteResult.message = 'This applicant does not belong to the current Opportunity.';
                return deleteResult;
            }
            if ((Boolean) applicantRecord.get('isPrimary__c') == true) {
                deleteResult.message = 'The primary applicant cannot be deleted.';
                return deleteResult;
            }
            delete as user applicantRecord;
            deleteResult.success = true;
            deleteResult.message = 'Applicant deleted.';
        } catch (Exception caughtException) {
            deleteResult.message = caughtException instanceof DmlException? ((DmlException) caughtException).getDmlMessage(0): 'Unable to delete the applicant. ' + caughtException.getMessage();
        }
        return deleteResult;
    }

    /**
     * SW 19, step 1 of an upload: checks the file may go on this applicant's SPA list and returns the folder it goes
     * into. The browser then sends it to SharePoint in pieces (c/sharePointUploader, as the Opportunity's Document
     * List does), so files are limited only by the SharePoint setting's Max Upload MB, not by one Apex request.
     */
    @AuraEnabled
    public static DocumentResult prepareApplicantDocument(Id opportunityId, Id applicantId, Id accountId,
            String documentType, String fileName, Long fileSize) {
        DocumentResult documentResult = new DocumentResult();
        try {
            String extension = String.isBlank(fileName) ? '' : fileName.substringAfterLast('.').toLowerCase();
            if (!DOCUMENT_EXTENSIONS.contains(extension)) {
                documentResult.message = 'Only PDF, JPG, JPEG or PNG files are allowed.';
                return documentResult;
            }
            Long maxBytes = SharePointService.maxUploadBytes();
            if (fileSize == null || fileSize <= 0) {
                documentResult.message = 'The file is empty.';
                return documentResult;
            }
            if (fileSize > maxBytes) {
                documentResult.message = 'The file is larger than the ' + (maxBytes / (1024 * 1024)) + ' MB limit.';
                return documentResult;
            }
            Id applicantAccountId = applicantAccount(opportunityId, applicantId, accountId, documentType, documentResult);
            if (applicantAccountId == null) {
                return documentResult;
            }
            documentResult.folderId = SpaDocumentChecklist.myDocumentsFolder(applicantAccountId);
            documentResult.success = true;
        } catch (Exception caughtException) {
            documentResult.message = 'Unable to upload the document. ' + caughtException.getMessage();
        }
        return documentResult;
    }

    /**
     * SW 19, step 2: the file is in SharePoint and has its Sub Document (saveSubDocument); this records it against its
     * checklist item and returns the applicant's refreshed list.
     */
    @AuraEnabled
    public static DocumentResult recordApplicantDocument(Id opportunityId, Id applicantId, Id accountId,
            String documentType, Id subDocumentId) {
        DocumentResult documentResult = new DocumentResult();
        try {
            Id applicantAccountId = applicantAccount(opportunityId, applicantId, accountId, documentType, documentResult);
            if (applicantAccountId == null) {
                return documentResult;
            }
            SpaDocumentChecklist.tag(subDocumentId, applicantAccountId, documentType);
            documentResult.success = true;
            documentResult.message = 'Document uploaded to the customer\'s My Documents.';
            SpaDocumentChecklist.ApplicantList checklist = SpaDocumentChecklist.forAccounts(new Set<Id>{ applicantAccountId }).get(applicantAccountId);
            documentResult.documents = checklist == null ? new List<SpaDocumentChecklist.Item>() : checklist.items;
        } catch (Exception caughtException) {
            documentResult.message = 'Unable to record the document. ' + caughtException.getMessage();
        }
        return documentResult;
    }

    /** The applicant's account, when the applicant is on this booking and the document is on their list; else null with the reason. */
    static Id applicantAccount(Id opportunityId, Id applicantId, Id accountId, String documentType, DocumentResult documentResult) {
        SObject applicantRecord = loadOpportunityApplicants(opportunityId).get(applicantId);
        if (applicantRecord == null) {
            documentResult.message = 'This applicant does not belong to the current Opportunity.';
            return null;
        }
        Id applicantAccountId = (Id) applicantRecord.get('Account__c');
        if (applicantAccountId == null || (accountId != null && accountId != applicantAccountId)) {
            documentResult.message = 'Save the applicant\'s account before uploading documents.';
            return null;
        }
        if (!SpaDocumentChecklist.isItemFor(applicantAccountId, documentType)) {
            documentResult.message = '"' + documentType + '" is not on this applicant\'s SPA document list.';
            return null;
        }
        return applicantAccountId;
    }

    /** SW 18/19: each applicant's SPA document checklist, and whether documents are being collected now. */
    static void addSpaDocuments(BookingFormData formData) {
        Set<Id> accountIds = new Set<Id>();
        for (ApplicantDto applicantDto : formData.applicants) {
            if (applicantDto.accountId != null) {
                accountIds.add(applicantDto.accountId);
            }
        }
        Map<Id, SpaDocumentChecklist.ApplicantList> lists = SpaDocumentChecklist.forAccounts(accountIds);
        for (ApplicantDto applicantDto : formData.applicants) {
            SpaDocumentChecklist.ApplicantList checklist = applicantDto.accountId == null ? null : lists.get(applicantDto.accountId);
            applicantDto.documents = checklist == null ? new List<SpaDocumentChecklist.Item>() : checklist.items;
            if (checklist != null && checklist.noList) {
                applicantDto.documentsProblem = 'No SPA document list for Customer Type "'
                    + (String.isBlank(checklist.customerType) ? 'blank' : checklist.customerType)
                    + '". Set the Customer Type (Individual or Company) on the account.';
            }
        }
        Id opportunityId = formData.opportunityId;
        Boolean collecting = ![
            SELECT Id FROM Task WHERE WhatId = :opportunityId AND Subject = :OpportunitySalesFlow.TASK_COLLECT_DOCS
              AND IsClosed = false LIMIT 1
        ].isEmpty();
        formData.documentsOpen = collecting || formData.stageName == OpportunitySalesFlow.STAGE_SPA_CREATION;
    }

    static Map<String, Account> findMatchingAccounts(List<ApplicantDto> applicantsToCreate) {
        Map<String, Account> matchingAccountsByKey = new Map<String, Account>();
        if (applicantsToCreate.isEmpty()) { return matchingAccountsByKey; }
        Set<String> accountNames = new Set<String>();
        for (ApplicantDto applicantDto : applicantsToCreate) {
            accountNames.add(fullName(applicantDto));
        }
        List<Account> candidateAccounts = [SELECT Id, Name, Phone FROM Account WHERE Name IN :accountNames WITH USER_MODE ORDER BY CreatedDate ASC];
        for (Account candidateAccount : candidateAccounts) {
            String accountKey = buildAccountKey(candidateAccount.Name, candidateAccount.Phone);
            if (!matchingAccountsByKey.containsKey(accountKey)) {
                matchingAccountsByKey.put(accountKey, candidateAccount);
            }
        }
        return matchingAccountsByKey;
    }

    static String buildAccountKey(String accountName, String phone) {
        return (accountName == null ? '' : accountName.trim().toLowerCase()) + '|' + normalizePhone(phone);
    }

    static String normalizePhone(String phone) {
        return phone == null ? '' : phone.replaceAll('[^0-9]', '');
    }

    static void validateNewApplicantMatches(List<ApplicantDto> applicantsToCreate,Map<String, Account> matchingAccountsByKey, Set<Id> accountIdsAlreadyOnOpportunity,Set<Id> accountIdsSeenInRequest, List<FieldError> fieldErrors) {
        Set<String> accountKeysSeenInRequest = new Set<String>();
        for (ApplicantDto applicantDto : applicantsToCreate) {
            String accountKey = buildAccountKey(fullName(applicantDto), applicantDto.contactPhone);
            if (!accountKeysSeenInRequest.add(accountKey)) {
                fieldErrors.add(new FieldError(applicantDto.clientKey, 'general','The same applicant (name and phone) is entered more than once.'));
                continue;
            }
            Account matchingAccount = matchingAccountsByKey.get(accountKey);
            if (matchingAccount != null && (accountIdsAlreadyOnOpportunity.contains(matchingAccount.Id) || !accountIdsSeenInRequest.add(matchingAccount.Id))) {
                fieldErrors.add(new FieldError(applicantDto.clientKey, 'general','This person (same name and phone) is already an applicant on this Opportunity.'));
            }
        }
    }

    static void createNewApplicants(Id opportunityId, List<ApplicantDto> applicantsToCreate,List<Boolean> primaryFlags, Map<String, Account> matchingAccountsByKey,Boolean usesCountryStateCodes, Boolean hasAccountEmailField) {

        List<Id> accountIdsByPosition = new List<Id>();
        List<Account> accountsToInsert = new List<Account>();
        List<Integer> positionsOfInsertedAccounts = new List<Integer>();
        Set<Id> reusedAccountIds = new Set<Id>();
        for (Integer position = 0; position < applicantsToCreate.size(); position++) {
            ApplicantDto applicantDto = applicantsToCreate[position];
            Account matchingAccount = matchingAccountsByKey.get(buildAccountKey(fullName(applicantDto), applicantDto.contactPhone));
            if (matchingAccount != null) {
                accountIdsByPosition.add(matchingAccount.Id);
                reusedAccountIds.add(matchingAccount.Id);
            } else {
                Account newAccount = new Account(Name = fullName(applicantDto));
                applyAccountFields(newAccount, applicantDto, usesCountryStateCodes, hasAccountEmailField,applicantDto.contactPhone, applicantDto.contactEmail);
                accountIdsByPosition.add(null);
                accountsToInsert.add(newAccount);
                positionsOfInsertedAccounts.add(position);
            }
        }
        if (!accountsToInsert.isEmpty()) {
            insert as user accountsToInsert;
            for (Integer insertIndex = 0; insertIndex < accountsToInsert.size(); insertIndex++) {
                accountIdsByPosition[positionsOfInsertedAccounts[insertIndex]] = accountsToInsert[insertIndex].Id;
            }
        }

        Map<Id, List<Contact>> contactsByAccountId = new Map<Id, List<Contact>>();
        if (!reusedAccountIds.isEmpty()) {
            for (Contact existingContact : [SELECT Id, AccountId, FirstName, LastName, Phone FROM Contact WHERE AccountId IN :reusedAccountIds WITH USER_MODE ORDER BY CreatedDate ASC]) {
                if (!contactsByAccountId.containsKey(existingContact.AccountId)) {
                    contactsByAccountId.put(existingContact.AccountId, new List<Contact>());
                }
                contactsByAccountId.get(existingContact.AccountId).add(existingContact);
            }
        }
        List<Id> contactIdsByPosition = new List<Id>();
        List<Contact> contactsToInsert = new List<Contact>();
        List<Integer> positionsOfInsertedContacts = new List<Integer>();
        for (Integer position = 0; position < applicantsToCreate.size(); position++) {
            ApplicantDto applicantDto = applicantsToCreate[position];
            Contact matchingContact = findMatchingContact(contactsByAccountId.get(accountIdsByPosition[position]), applicantDto);
            if (matchingContact != null) {
                contactIdsByPosition.add(matchingContact.Id);
            } else {
                contactIdsByPosition.add(null);
                contactsToInsert.add(new Contact(
                    AccountId = accountIdsByPosition[position], Salutation = nz(applicantDto.salutation),
                    FirstName = nz(applicantDto.firstName), LastName = nz(applicantDto.lastName),
                    Phone = nz(applicantDto.contactPhone), Email = nz(applicantDto.contactEmail)));
                positionsOfInsertedContacts.add(position);
            }
        }
        if (!contactsToInsert.isEmpty()) {
            insert as user contactsToInsert;
            for (Integer insertIndex = 0; insertIndex < contactsToInsert.size(); insertIndex++) {
                contactIdsByPosition[positionsOfInsertedContacts[insertIndex]] = contactsToInsert[insertIndex].Id;
            }
        }

        Schema.SObjectType applicantType = Schema.getGlobalDescribe().get('Applicant__c');
        List<SObject> applicantsToInsert = new List<SObject>();
        for (Integer position = 0; position < applicantsToCreate.size(); position++) {
            SObject newApplicantRecord = applicantType.newSObject();
            newApplicantRecord.put('Opportunity__c', opportunityId);
            newApplicantRecord.put('Account__c', accountIdsByPosition[position]);
            newApplicantRecord.put('Contact__c', contactIdsByPosition[position]);
            newApplicantRecord.put('isPrimary__c', primaryFlags[position]);
            applicantsToInsert.add(newApplicantRecord);
        }
        insert as user applicantsToInsert;
    }

    static Contact findMatchingContact(List<Contact> accountContacts, ApplicantDto applicantDto) {
        if (accountContacts == null) { return null; }
        String enteredPhone = normalizePhone(applicantDto.contactPhone);
        for (Contact accountContact : accountContacts) {
            if (enteredPhone != '') {
                if (normalizePhone(accountContact.Phone) == enteredPhone) { return accountContact; }
            } else if (isSameText(accountContact.FirstName, applicantDto.firstName) && isSameText(accountContact.LastName, applicantDto.lastName)) {
                return accountContact;
            }
        }
        return null;
    }

    static Boolean isSameText(String firstText, String secondText) {
        return (nz(firstText) == null ? '' : nz(firstText).toLowerCase()) == (nz(secondText) == null ? '' : nz(secondText).toLowerCase());
    }

    static void applyAccountFields(Account accountRecord, ApplicantDto applicantDto, Boolean usesCountryStateCodes,Boolean hasAccountEmailField, String phoneValue, String emailValue) {
        accountRecord.Phone = nz(phoneValue);
        accountRecord.put('Gender__c', nz(applicantDto.gender));
        accountRecord.put('Date_Of_Birth__c', applicantDto.dateOfBirth);
        accountRecord.put('TIN_Tax_Identification_Number__c', nz(applicantDto.tin));
        accountRecord.put('Passport__c', nz(applicantDto.passport));
        accountRecord.put('Nationality__c', nz(applicantDto.nationality));
        accountRecord.put('Same_As_Permanent_Address__c', applicantDto.sameAsPermanent == true);
        accountRecord.put('BillingStreet', nz(applicantDto.street));
        accountRecord.put('BillingCity', nz(applicantDto.city));
        accountRecord.put('BillingPostalCode', nz(applicantDto.postalCode));
        accountRecord.put(usesCountryStateCodes ? 'BillingCountryCode' : 'BillingCountry', nz(applicantDto.country));
        accountRecord.put(usesCountryStateCodes ? 'BillingStateCode' : 'BillingState', nz(applicantDto.stateProvince));
        accountRecord.put('ShippingStreet', nz(applicantDto.cStreet));
        accountRecord.put('ShippingCity', nz(applicantDto.cCity));
        accountRecord.put('ShippingPostalCode', nz(applicantDto.cPostalCode));
        accountRecord.put(usesCountryStateCodes ? 'ShippingCountryCode' : 'ShippingCountry', nz(applicantDto.cCountry));
        accountRecord.put(usesCountryStateCodes ? 'ShippingStateCode' : 'ShippingState', nz(applicantDto.cState));
        if (hasAccountEmailField) { accountRecord.put('Email__c', nz(emailValue)); }
    }

    static Map<Id, SObject> loadOpportunityApplicants(Id opportunityId) {
        String queryText = 'SELECT Id, Account__c, Contact__c, isPrimary__c FROM Applicant__c WHERE Opportunity__c = :opportunityId ORDER BY isPrimary__c DESC, CreatedDate ASC';
        return new Map<Id, SObject>(Database.queryWithBinds(queryText,new Map<String, Object>{ 'opportunityId' => opportunityId }, AccessLevel.USER_MODE));
    }

    static void validate(ApplicantDto applicantDto, Map<Id, SObject> existingApplicantsById,Set<Id> accountIdsAlreadyOnOpportunity, Set<Id> accountIdsSeenInRequest,List<FieldError> fieldErrors) {
        String clientKey = applicantDto.clientKey;
        if (applicantDto.applicantId != null && !existingApplicantsById.containsKey(applicantDto.applicantId)) {
            fieldErrors.add(new FieldError(clientKey, 'general','This applicant does not belong to the current Opportunity.'));
            return;
        }
        if (!isCreate(applicantDto)) {
            if (applicantDto.accountId == null) {
                fieldErrors.add(new FieldError(clientKey, 'accountId', 'Select an Account for this applicant.'));
                return;
            }
            if (!accountIdsSeenInRequest.add(applicantDto.accountId)) {
                fieldErrors.add(new FieldError(clientKey, 'accountId','The same Account is used for more than one applicant.'));
            }
            if (applicantDto.applicantId == null && accountIdsAlreadyOnOpportunity.contains(applicantDto.accountId)) {
                fieldErrors.add(new FieldError(clientKey, 'accountId','This Account is already an applicant on the Opportunity.'));
            }
            if (applicantDto.contactId == null) {
                fieldErrors.add(new FieldError(clientKey, 'general','The selected Account has no Contact. Add a Contact to the Account first.'));
            }
        }
        if (String.isBlank(applicantDto.lastName)) {
            fieldErrors.add(new FieldError(clientKey, 'lastName', 'Last name is required.'));
        }
        if (String.isBlank(applicantDto.firstName)) {
            fieldErrors.add(new FieldError(clientKey, 'firstName', 'First name is required.'));
        }
        if (!String.isBlank(applicantDto.contactEmail)&& !EMAIL_PATTERN.matcher(applicantDto.contactEmail.trim()).matches()) {
            fieldErrors.add(new FieldError(clientKey, 'contactEmail', 'Enter a valid email address.'));
        }
        if (!String.isBlank(applicantDto.accountEmail)&& !EMAIL_PATTERN.matcher(applicantDto.accountEmail.trim()).matches()) {
            fieldErrors.add(new FieldError(clientKey, 'accountEmail', 'Enter a valid email address.'));
        }
        if (!String.isBlank(applicantDto.accountPhone)&& !PHONE_PATTERN.matcher(applicantDto.accountPhone.trim()).matches()) {
            fieldErrors.add(new FieldError(clientKey, 'accountPhone', 'Enter a valid phone number.'));
        }
        if (!String.isBlank(applicantDto.contactPhone)&& !PHONE_PATTERN.matcher(applicantDto.contactPhone.trim()).matches()) {
            fieldErrors.add(new FieldError(clientKey, 'contactPhone', 'Enter a valid phone number.'));
        }
        if (applicantDto.dateOfBirth != null && applicantDto.dateOfBirth > Date.today()) {
            fieldErrors.add(new FieldError(clientKey, 'dateOfBirth', 'Date of birth cannot be in the future.'));
        }
        validatePhoto(applicantDto, fieldErrors);
    }

    static void validatePhoto(ApplicantDto applicantDto, List<FieldError> fieldErrors) {
        if (String.isBlank(applicantDto.photoBase64)) { return; }
        if (String.isBlank(applicantDto.photoContentType) || !applicantDto.photoContentType.startsWith('image/')) {
            fieldErrors.add(new FieldError(applicantDto.clientKey, 'photo', 'The photo must be an image file.'));
            return;
        }
        try {
            Integer photoSizeInBytes = EncodingUtil.base64Decode(applicantDto.photoBase64).size();
            if (photoSizeInBytes < 20480 || photoSizeInBytes > 204800) {
                fieldErrors.add(new FieldError(applicantDto.clientKey, 'photo','The photo must be between 20 KB and 200 KB.'));
            }
        } catch (Exception caughtException) {
            fieldErrors.add(new FieldError(applicantDto.clientKey, 'photo', 'The photo could not be read.'));
        }
    }

    static Boolean isCreate(ApplicantDto applicantDto) {
        return applicantDto.applicantId == null && applicantDto.accountId == null;
    }

    static String fullName(ApplicantDto applicantDto) {
        String firstName = nz(applicantDto.firstName);
        String lastName = nz(applicantDto.lastName);
        String combinedName = (firstName == null ? '' : firstName + ' ') + (lastName == null ? '' : lastName);
        return combinedName.abbreviate(255);
    }

    static List<ApplicantDto> buildApplicants(List<SObject> applicantRecords) {
        List<ApplicantDto> applicantDtos = new List<ApplicantDto>();
        if (applicantRecords.isEmpty()) { return applicantDtos; }
        Set<Id> accountIds = new Set<Id>();
        Set<Id> contactIds = new Set<Id>();
        for (SObject applicantRecord : applicantRecords) {
            if (applicantRecord.get('Account__c') != null) { accountIds.add((Id) applicantRecord.get('Account__c')); }
            if (applicantRecord.get('Contact__c') != null) { contactIds.add((Id) applicantRecord.get('Contact__c')); }
        }
        Map<Id, SObject> accountsById = new Map<Id, SObject>(queryAccounts(accountIds));
        Map<Id, Contact> contactsById = new Map<Id, Contact>();
        Map<Id, Contact> firstContactByAccountId = new Map<Id, Contact>();
        for (Contact contactRecord : [SELECT Id, AccountId, Salutation, FirstName, LastName, Phone, Email FROM Contact WHERE Id IN :contactIds OR AccountId IN :accountIds WITH USER_MODE ORDER BY CreatedDate ASC]) {
            contactsById.put(contactRecord.Id, contactRecord);
            if (contactRecord.AccountId != null && !firstContactByAccountId.containsKey(contactRecord.AccountId)) {
                firstContactByAccountId.put(contactRecord.AccountId, contactRecord);
            }
        }
        for (SObject applicantRecord : applicantRecords) {
            Id accountId = (Id) applicantRecord.get('Account__c');
            Id contactId = (Id) applicantRecord.get('Contact__c');
            Contact contactRecord = contactsById.containsKey(contactId) ? contactsById.get(contactId) : firstContactByAccountId.get(accountId);
            SObject accountRecord = accountsById.get(accountId);
            if (accountRecord == null) { continue; } 
            applicantDtos.add(buildDto(accountRecord, contactRecord, applicantRecord));
        }
        return applicantDtos;
    }

    static ApplicantDto buildDto(SObject accountRecord, Contact contactRecord, SObject applicantRecord) {
        Boolean usesCountryStateCodes = usesCodes();
        ApplicantDto applicantDto = new ApplicantDto();
        if (applicantRecord != null) {
            applicantDto.applicantId = applicantRecord.Id;
            applicantDto.isPrimary = (Boolean) applicantRecord.get('isPrimary__c');
            applicantDto.clientKey = applicantRecord.Id;
        } else {
            applicantDto.isPrimary = false;
        }
        applicantDto.accountId = accountRecord.Id;
        applicantDto.accountName = (String) accountRecord.get('Name');
        applicantDto.accountPhone = (String) accountRecord.get('Phone');
        applicantDto.gender = (String) accountRecord.get('Gender__c');
        applicantDto.dateOfBirth = (Date) accountRecord.get('Date_Of_Birth__c');
        applicantDto.tin = (String) accountRecord.get('TIN_Tax_Identification_Number__c');
        applicantDto.passport = (String) accountRecord.get('Passport__c');
        applicantDto.nationality = (String) accountRecord.get('Nationality__c');
        applicantDto.sameAsPermanent = (Boolean) accountRecord.get('Same_As_Permanent_Address__c');
        applicantDto.street = (String) accountRecord.get('BillingStreet');
        applicantDto.city = (String) accountRecord.get('BillingCity');
        applicantDto.postalCode = (String) accountRecord.get('BillingPostalCode');
        applicantDto.country = (String) accountRecord.get(usesCountryStateCodes ? 'BillingCountryCode' : 'BillingCountry');
        applicantDto.stateProvince = (String) accountRecord.get(usesCountryStateCodes ? 'BillingStateCode' : 'BillingState');
        applicantDto.cStreet = (String) accountRecord.get('ShippingStreet');
        applicantDto.cCity = (String) accountRecord.get('ShippingCity');
        applicantDto.cPostalCode = (String) accountRecord.get('ShippingPostalCode');
        applicantDto.cCountry = (String) accountRecord.get(usesCountryStateCodes ? 'ShippingCountryCode' : 'ShippingCountry');
        applicantDto.cState = (String) accountRecord.get(usesCountryStateCodes ? 'ShippingStateCode' : 'ShippingState');
        if (accountEmailEnabled()) { applicantDto.accountEmail = (String) accountRecord.get('Email__c'); }
        if (contactRecord != null) {
            applicantDto.contactId = contactRecord.Id;
            applicantDto.salutation = contactRecord.Salutation;
            applicantDto.firstName = contactRecord.FirstName;
            applicantDto.lastName = contactRecord.LastName;
            applicantDto.contactPhone = contactRecord.Phone;
            applicantDto.contactEmail = contactRecord.Email;
        } else {
            applicantDto.warning = 'This Account has no Contact. Add a Contact to the Account to edit name and contact details.';
        }
        return applicantDto;
    }

    static List<SObject> queryAccounts(Set<Id> accountIds) {
        List<String> fieldNames = new List<String>{ 'Id', 'Name', 'Phone', 'Gender__c', 'Date_Of_Birth__c', 'TIN_Tax_Identification_Number__c', 'Passport__c','Nationality__c', 'Same_As_Permanent_Address__c','BillingStreet', 'BillingCity', 'BillingPostalCode','ShippingStreet', 'ShippingCity', 'ShippingPostalCode' };
        if (usesCodes()) {
            fieldNames.addAll(new List<String>{'BillingCountryCode', 'BillingStateCode', 'ShippingCountryCode', 'ShippingStateCode' });
        } else {
            fieldNames.addAll(new List<String>{'BillingCountry', 'BillingState', 'ShippingCountry', 'ShippingState' });
        }
        if (accountEmailEnabled()) { fieldNames.add('Email__c'); }
        Set<String> lowerCaseNamesSeen = new Set<String>();
        List<String> uniqueFieldNames = new List<String>();
        for (String fieldName : fieldNames) {
            if (lowerCaseNamesSeen.add(fieldName.toLowerCase())) { uniqueFieldNames.add(fieldName); }
        }
        return Database.queryWithBinds('SELECT ' + String.join(uniqueFieldNames, ',') + ' FROM Account WHERE Id IN :accountIds',new Map<String, Object>{ 'accountIds' => accountIds }, AccessLevel.USER_MODE);
    }

    static Date parseDate(String dateText) {
        if (String.isBlank(dateText)) { return null; }
        try { return Date.valueOf(dateText.trim()); } catch (Exception caughtException) { return null; }
    }

    static Map<String, Schema.SObjectField> accountFieldMap() {
        return Schema.SObjectType.Account.fields.getMap();
    }
    static Boolean usesCodes() { return accountFieldMap().containsKey('billingcountrycode'); }
    static Boolean accountEmailEnabled() { return accountFieldMap().containsKey('email__c'); }

    static String nz(String text) { return String.isBlank(text) ? null : text.trim(); }

    static AuraHandledException toAuraException(String messagePrefix, Exception sourceException) {
        AuraHandledException auraException = new AuraHandledException(messagePrefix + ' ' + sourceException.getMessage());
        auraException.setMessage(messagePrefix + ' ' + sourceException.getMessage());
        return auraException;
    }
}