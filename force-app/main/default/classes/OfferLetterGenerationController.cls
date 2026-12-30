public with sharing class OfferLetterGenerationController {

    public class GenerateResult {
        @AuraEnabled public Boolean isSuccess;
        @AuraEnabled public String dgpId;
        @AuraEnabled public String errorMessage;
    }
    private static String getCountryName(String isoCode) {
        if (String.isBlank(isoCode)) {
            return '';
        }
        for (Schema.PicklistEntry pe :
                Schema.Account.BillingCountryCode.getDescribe().getPicklistValues()) {
            if (pe.getValue() == isoCode) {
                return pe.getLabel();
            }
        }
        return isoCode; 
    }
    private static final String LOGO_TITLE_LIKE         = 'Tri zen%';
    private static final String COMPANY_LOGO_TITLE_LIKE = 'JKP Blue%';

    private static Id findLogoDocumentId(Id parentId, String titleLike) {
        if (parentId == null) {
            return null;
        }
        List<ContentDocumentLink> links = [
            SELECT ContentDocumentId
            FROM ContentDocumentLink
            WHERE LinkedEntityId = :parentId
            AND ContentDocument.Title LIKE :titleLike
            ORDER BY ContentDocument.CreatedDate DESC
            LIMIT 1
        ];
        return links.isEmpty() ? null : links[0].ContentDocumentId;
    }

    @AuraEnabled
    public static GenerateResult generateOfferLetter(Id opportunityId) {
        GenerateResult result = new GenerateResult();

        try {
            if (opportunityId == null) {
                throw new AuraHandledException('Opportunity ID is required.');
            }

            List<DocumentTemplate> templates = [
                SELECT Id, Name, Status
                FROM DocumentTemplate
                WHERE Name = 'OfferLetter_Generation'
                AND Status = 'Active'
                LIMIT 1
            ];

            if (templates.isEmpty()) {
                throw new AuraHandledException(
                    'Active Document Template OfferLetter_Generation was not found.'
                );
            }

            Opportunity opp = [
                SELECT Id, Name, AccountId, Account.Name,
                    Project__c, Project__r.Name,Project__r.Company__r.Address__Street__s, 
                    Project__r.Company__r.Address__City__s, 
                    Project__r.Company__r.Address__CountryCode__s, 
                    Unit__c, Unit__r.Unit_Name_Code__c,
                    Unit__r.Floor__r.Block__r.Name,
                    Unit__r.Floor__r.Floor_No__c
                FROM Opportunity
                WHERE Id = :opportunityId
                LIMIT 1
            ];
            

            Map<String, Object> payload = new Map<String, Object>();
            Id logoDocId        = findLogoDocumentId(opp.Project__c, LOGO_TITLE_LIKE);
            System.debug( 'LogoDocId' + logoDocId);
            Id companyLogoDocId = findLogoDocumentId(opp.Project__c, COMPANY_LOGO_TITLE_LIKE);
            System.debug('companyLogoDocId' +companyLogoDocId);

            Boolean hasCompany = opp.Project__r != null && opp.Project__r.Company__r != null;
            
            if (logoDocId != null) {
                Map<String, Object> logoMap = new Map<String, Object>();
                logoMap.put('src', String.valueOf(logoDocId));
                logoMap.put('width', 150);
                logoMap.put('height', 75);
                payload.put('IMG_LOGO', logoMap);
            } else {
                payload.put('IMG_LOGO', null);
            }

            if (companyLogoDocId != null) {
                Map<String, Object> companyLogoMap = new Map<String, Object>();
                companyLogoMap.put('src', String.valueOf(companyLogoDocId));
                companyLogoMap.put('width', 150);
                companyLogoMap.put('height', 75);
                payload.put('IMG_COMPANY_LOGO', companyLogoMap);
            } else {
                payload.put('IMG_COMPANY_LOGO', null);
            }

            payload.put('name',opp.Name);
            payload.put('todayDate', Date.today().format());
            payload.put('currentDate', Date.today().format());
            payload.put('cmpanyStreet',hasCompany && opp.Project__r.Company__r.Address__Street__s != null
                ? opp.Project__r.Company__r.Address__Street__s: '');
            payload.put('companyCity',hasCompany && opp.Project__r.Company__r.Address__City__s!= null
                ? opp.Project__r.Company__r.Address__City__s : '');
            // payload.put('comapnyCountry',hasCompany && opp.Project__r.Company__r.Address__CountryCode__s != null
            //     ? opp.Project__r.Company__r.Address__CountryCode__s : '');
            payload.put('comapnyCountry', hasCompany ? getCountryName(opp.Project__r.Company__r.Address__CountryCode__s) : '');
            payload.put('unitNo',opp.Unit__r != null && opp.Unit__r.Unit_Name_Code__c != null
                    ? opp.Unit__r.Unit_Name_Code__c
                    : ''
            );
            payload.put('towerNo',opp.Unit__r != null && opp.Unit__r.Floor__r != null
                && opp.Unit__r.Floor__r.Block__r != null
                    ? opp.Unit__r.Floor__r.Block__r.Name
                    : ''
            );
            payload.put('followUpDate', '');
            payload.put('futureDate', '');
            payload.put('followupDate', '');

            //{{#TableA}} ... {{/TableA}}
            List<Map<String, Object>> tableA = new List<Map<String, Object>>();

            List<Payment_Schedule__c> schedules = [SELECT Id, Name, Due_Date__c, Installment__c FROM Payment_Schedule__c WHERE Opportunity__c = :opportunityId ORDER BY CreatedDate ASC];
            for (Payment_Schedule__c installment : schedules) {
            Map<String, Object> row = new Map<String, Object>();
            row.put('PaymentScheduleName', installment.Name);
            row.put('InstallmentDate',installment.Due_Date__c != null? installment.Due_Date__c.format(): '');
            row.put('Percentage',installment.Installment__c != null? String.valueOf(installment.Installment__c) + '%': '');
            tableA.add(row);
            }
            payload.put('TableA', tableA);
            System.debug(LoggingLevel.ERROR,'Offer Letter tableA: ' + JSON.serialize(tableA));
            // Save token data as a Salesforce File
            ContentVersion tokenFile = new ContentVersion();
            tokenFile.Title = 'OfferLetter_Payload_' + DateTime.now().getTime();
            tokenFile.PathOnClient = 'OfferLetterPayload.json';
            tokenFile.VersionData = Blob.valueOf(JSON.serialize(payload));
            tokenFile.IsMajorVersion = true;
            insert tokenFile;

            ContentVersion savedFile = [
                SELECT Id, ContentDocumentId
                FROM ContentVersion
                WHERE Id = :tokenFile.Id
                LIMIT 1
            ];

            Map<String, Object> requestMap = new Map<String, Object>();
            requestMap.put('title', 'Offer Letter - ' + opp.Name);
            requestMap.put('keepIntermediate', false);
            requestMap.put('downloadFileFormat', 'pdf');

            DocumentGenerationProcess dgp = new DocumentGenerationProcess();
            dgp.Type = 'GenerateAndConvert';
            dgp.DocumentTemplateId = templates[0].Id;
            dgp.DocGenAdditionalInput = opportunityId;
            dgp.DocGenAdditionalInputType = 'ContextService';
            dgp.DocumentInputType = 'DocumentTemplate';
            dgp.ReferenceObject = opportunityId;
            dgp.DocGenApiVersionType = 'Advanced';
            dgp.Status = 'InProgress';
            dgp.RequestText = JSON.serialize(requestMap);
            dgp.TokenDataContentDocumentId = savedFile.ContentDocumentId;
            insert dgp;

            result.isSuccess = true;
            result.dgpId = dgp.Id;

        } catch (Exception e) {
            result.isSuccess = false;
            result.errorMessage =
                e.getMessage() + ' (Line: ' + e.getLineNumber() + ')';
        }

        return result;
    }

    @AuraEnabled
    public static String getDGPStatus(String dgpId) {
        if (String.isBlank(dgpId)) {
            throw new AuraHandledException('DGP ID is required.');
        }

        try {
            DocumentGenerationProcess dgp = [
                SELECT Id, Status, DocGenApiVersionType, ResponseText, CreatedDate
                FROM DocumentGenerationProcess
                WHERE Id = :dgpId
                LIMIT 1
            ];
             System.debug(dgp.Id + ' | ' + dgp.Status + ' | ' + dgp.DocGenApiVersionType + ' | ' + dgp.ResponseText);
            return dgp.Status;
        } catch (Exception e) {
            throw new AuraHandledException(
                'Unable to retrieve DGP status: ' + e.getMessage()
            );
        }
    }

    @AuraEnabled
    public static String getGeneratedPdfPreviewUrl( Id opportunityId,String dgpId) {
        if (opportunityId == null || String.isBlank(dgpId)) {
            throw new AuraHandledException(
                'Opportunity ID and DGP ID are required.'
            );
        }

        List<DocumentGenerationProcess> processes = [
            SELECT Id, Status, ResponseText, ReferenceObject
            FROM DocumentGenerationProcess
            WHERE Id = :dgpId
            LIMIT 1
        ];

        if (processes.isEmpty()) {
            throw new AuraHandledException(
                'Document Generation Process was not found.'
            );
        }

        DocumentGenerationProcess dgp = processes[0];

        if (dgp.ReferenceObject != opportunityId) {
            throw new AuraHandledException(
                'The DGP does not belong to this Opportunity.'
            );
        }

        if (dgp.Status != 'Success') {
            throw new AuraHandledException(
                'The offer letter has not finished generating successfully.'
            );
        }

        String responseValue = dgp.ResponseText == null
            ? null
            : dgp.ResponseText.trim();

        if (
            String.isBlank(responseValue) ||
            !responseValue.startsWith('068')
        ) {
            throw new AuraHandledException(
                'The DGP ResponseText does not contain a valid PDF ContentVersion ID.'
            );
        }

        Id versionId;

        try {
            versionId = (Id) responseValue;
        } catch (Exception e) {
            throw new AuraHandledException(
                'The generated PDF version ID is invalid.'
            );
        }

        List<ContentVersion> versions = [
            SELECT Id, ContentDocumentId, FileType
            FROM ContentVersion
            WHERE Id = :versionId
            LIMIT 1
        ];

        if (versions.isEmpty() || versions[0].FileType != 'PDF') {
            throw new AuraHandledException(
                'The generated PDF file could not be found.'
            );
        }

        List<ContentDocumentLink> fileLinks = [
            SELECT Id
            FROM ContentDocumentLink
            WHERE ContentDocumentId = :versions[0].ContentDocumentId
            AND LinkedEntityId = :opportunityId
            LIMIT 1
        ];

        if (fileLinks.isEmpty()) {
            throw new AuraHandledException(
                'The generated PDF is not linked to this Opportunity.'
            );
        }

        return '/sfc/servlet.shepherd/version/renditionDownload'
            + '?rendition=ORIGINAL_Pdf'
            + '&versionId=' + String.valueOf(versions[0].Id);
    }

    private static final String TERMINATION_TEMPLATE_NAME ='LetterOFTermination';

    @AuraEnabled
    public static GenerateResult generateTerminationLetter(Id opportunityId) {
        GenerateResult result = new GenerateResult();
        try {
            if (opportunityId == null) {
                throw new AuraHandledException( 'Opportunity ID is required.');
            }

            List<DocumentTemplate> templates = [SELECT Id, Name, Status FROM DocumentTemplate  WHERE Name = :TERMINATION_TEMPLATE_NAME  AND Status = 'Active'  LIMIT 1 ];
            if (templates.isEmpty()) {
                throw new AuraHandledException('Active Termination Letter Document Template was not found.');
            }

            Opportunity opp = [
                SELECT Id, Name, AccountId,Account.Name,Account.BillingStreet,Account.BillingCity,
                    Account.BillingCountryCode,Unit__r.Unit_Name_Code__c,CS_Member__r.Name,
                    CS_Member__r.Phone, CS_Member__r.MobilePhone,
                    Project__c, Project__r.Name,Project__r.Email__c, Project__r.Phone__c,
                    Project__r.Website__c, Project__r.Project_Location__Street__s,
                    Project__r.Project_Location__City__s,Project__r.Project_Location__StateCode__s,
                    Project__r.Project_Location__PostalCode__s, Project__r.Project_Location__CountryCode__s,
                    Project__r.Company__r.Name,Project__r.Company__r.Registration_Number__c
                FROM Opportunity WHERE Id = :opportunityId LIMIT 1 ];

         
            List<Payment_Schedule__c> schedules = [
                SELECT Id,  Name,  Termination_Letter_Sent_Date__c, Installment_Sequence__c,Total_Due_Amount__c FROM Payment_Schedule__c WHERE Opportunity__c = :opportunityId ORDER BY CreatedDate DESC
                LIMIT 1
            ];

            if (schedules.isEmpty()) {
                throw new AuraHandledException('No Payment Schedule found for this Opportunity.' );
            }

            Payment_Schedule__c payment = schedules[0];
            Map<String, Object> payload = new Map<String, Object>();
            Id logoDocId = findLogoDocumentId( opp.Project__c, LOGO_TITLE_LIKE );

            if (logoDocId != null) {
                Map<String, Object> logoMap = new Map<String, Object>();
                logoMap.put('src', String.valueOf(logoDocId));
                logoMap.put('width', 150);
                logoMap.put('height', 75);
                payload.put('PROJECT_LOGO', logoMap);
            } else {
                payload.put('PROJECT_LOGO', null);
            }
           Date todayDate = Date.today();

            String formattedDate = DateTime.newInstance(
                todayDate,
                Time.newInstance(0, 0, 0, 0)
            ).format('dd MMM yyyy');

            payload.put('date', formattedDate);

            // Customer details
            payload.put('customer_name', opp.Account != null ? nvl(opp.Account.Name) : '');
            String accountAddress = '';
            if (opp.Account != null) {
                List<String> addressParts = new List<String>();

                if (String.isNotBlank(opp.Account.BillingStreet)) {
                    addressParts.add(opp.Account.BillingStreet);
                }
                if (String.isNotBlank(opp.Account.BillingCity)) {
                    addressParts.add(opp.Account.BillingCity);
                }
                if (String.isNotBlank(opp.Account.BillingCountryCode)) {
                    addressParts.add( getCountryName(opp.Account.BillingCountryCode));
                }
                accountAddress = String.join(addressParts, ', ');
            }
            payload.put('address', accountAddress);
            payload.put('Project_Name',opp.Project__r != null ? nvl(opp.Project__r.Name) : '');
            payload.put('Unit_No', opp.Unit__r != null ? nvl(opp.Unit__r.Unit_Name_Code__c): '');
            payload.put('termination_sent',payment.Termination_Letter_Sent_Date__c != null ? payment.Termination_Letter_Sent_Date__c.format() : '' );
            payload.put('installment_seq', payment.Installment_Sequence__c != null ? String.valueOf(payment.Installment_Sequence__c) : '' );
            payload.put('due_amount', payment.Total_Due_Amount__c != null  ? String.valueOf(payment.Total_Due_Amount__c) : '');

            Map<String, Object> footerPayload = DocGenController.getFooterPayload(opp);
            payload.putAll(footerPayload);
            
        //    payload.put('Project_Address',String.join(projectAddressParts, ', ') );

            // Customer Relations Contact
            User cs = opp.CS_Member__r;
            payload.put( 'CRContactName', cs == null ? '' : nvl(cs.Name));
            payload.put( 'CRContactNumber', cs == null  ? '' : ( String.isNotBlank(cs.Phone)? cs.Phone: nvl(cs.MobilePhone)) );

            // Signature image - configure actual signature file here
            payload.put('IMG_SIGN', null);
            System.debug('Termination Letter Payload: ' + JSON.serialize(payload));

            // 5. Save token data as Salesforce File
            ContentVersion tokenFile = new ContentVersion();

            tokenFile.Title = 'TerminationLetter_Payload_' + DateTime.now().getTime();
            tokenFile.PathOnClient = 'TerminationLetterPayload.json';
            tokenFile.VersionData = Blob.valueOf(JSON.serialize(payload));
            tokenFile.IsMajorVersion = true;
            insert tokenFile;

            ContentVersion savedFile = [SELECT Id, ContentDocumentId FROM ContentVersion  WHERE Id = :tokenFile.Id   LIMIT 1];

            // 6. Create Document Generation Process
            Map<String, Object> requestMap = new Map<String, Object>();

            requestMap.put('title', 'Letter of Termination - ' + opp.Name );
            requestMap.put('keepIntermediate', false);
            requestMap.put('downloadFileFormat', 'pdf');

            DocumentGenerationProcess dgp =new DocumentGenerationProcess();
            dgp.Type = 'GenerateAndConvert';
            dgp.DocumentTemplateId = templates[0].Id;
            dgp.DocGenAdditionalInput = opportunityId;
            dgp.DocGenAdditionalInputType = 'ContextService';
            dgp.DocumentInputType = 'DocumentTemplate';
            dgp.ReferenceObject = opportunityId;
            dgp.DocGenApiVersionType = 'Advanced';
            dgp.Status = 'InProgress';
            dgp.RequestText = JSON.serialize(requestMap);

            dgp.TokenDataContentDocumentId =  savedFile.ContentDocumentId;
            insert dgp;
            result.isSuccess = true;
            result.dgpId = dgp.Id;

        } catch (Exception e) {
            result.isSuccess = false;
            result.errorMessage =  e.getMessage() +' (Line: ' + e.getLineNumber() + ')';
        }
        return result;
    }

    private static String nvl(String value) {
        return value == null ? '' : value;
    }
    
    private static final String TRANCHE_TEMPLATE_NAME =
        'TrancheCallingLetter';

    

    @AuraEnabled
    public static GenerateResult generateTrancheCallingLetter(Id opportunityId) {
        GenerateResult result = new GenerateResult();
        try {
            if (opportunityId == null) {
                throw new AuraHandledException('Opportunity ID is required.');
            }
            List<DocumentTemplate> templates = [
                SELECT Id, Name, Status
                FROM DocumentTemplate
                WHERE Name = :TRANCHE_TEMPLATE_NAME
                AND Status = 'Active'
                LIMIT 1];

            if (templates.isEmpty()) {
                throw new AuraHandledException(
                    'Active Tranche Payment Demand Letter template was not found.'
                );
            }

            // 2. Fetch Opportunity details
            Opportunity opp = [
                SELECT Id, Name,
                    AccountId,
                    Account.Name,
                    Account.BillingStreet,
                    Account.BillingCity,
                    Account.BillingCountryCode,

                    Bank_Detail__c,

                    Unit__c,
                    Unit__r.Unit_Name_Code__c,

                    Project__c,
                    Project__r.Name,
                    Project__r.Project_Location__Street__s,
                    Project__r.Project_Location__City__s,
                    Project__r.Project_Location__StateCode__s,
                    Project__r.Project_Location__PostalCode__s,
                    Project__r.Project_Location__CountryCode__s

                FROM Opportunity
                WHERE Id = :opportunityId
                LIMIT 1
            ];

            // 3. Demand Date = Today + 14 Days
            Date demandDate = Date.today().addDays(14);

            // 4. Fetch Payment Schedule
            List<Payment_Schedule__c> schedules = [
                SELECT Id,
                    Name,
                    Pay_Date__c,
                    Installment_Sequence__c,
                    Total_Due_Amount__c
                FROM Payment_Schedule__c
                WHERE Opportunity__c = :opportunityId
                AND Pay_Date__c = :demandDate
                ORDER BY CreatedDate DESC
                LIMIT 1
            ];

            if (schedules.isEmpty()) {
                throw new AuraHandledException(
                    'No Payment Schedule found for Demand Date: ' +
                    demandDate.format()
                );
            }

            Payment_Schedule__c payment = schedules[0];

            // 5. Prepare Payload
            Map<String, Object> payload =
                new Map<String, Object>();

            Date todayDate = Date.today();

            String formattedDate = DateTime.newInstance(
                todayDate,
                Time.newInstance(0, 0, 0, 0)
            ).format('dd MMM yyyy');

            // Letter Date
            payload.put('date', formattedDate);

            // Customer Name
            payload.put(
                'customer_name',
                opp.Account != null
                    ? nvl(opp.Account.Name)
                    : ''
            );

            // Customer Address
            List<String> addressParts = new List<String>();

            if (opp.Account != null) {

                if (String.isNotBlank(opp.Account.BillingStreet)) {
                    addressParts.add(opp.Account.BillingStreet);
                }

                if (String.isNotBlank(opp.Account.BillingCity)) {
                    addressParts.add(opp.Account.BillingCity);
                }

                if (String.isNotBlank(opp.Account.BillingCountryCode)) {
                    addressParts.add(
                        getCountryName(
                            opp.Account.BillingCountryCode
                        )
                    );
                }
            }

            payload.put(
                'address',
                String.join(addressParts, ', ')
            );

            // Tranche Name = Installment Sequence
            payload.put(
                'tranche_name',
                payment.Installment_Sequence__c != null
                    ? String.valueOf(payment.Installment_Sequence__c)
                    : ''
            );

            // Unit Number
            payload.put(
                'unitNo',
                opp.Unit__r != null
                    ? nvl(opp.Unit__r.Unit_Name_Code__c)
                    : ''
            );

            // Project Information
            List<String> projectInfo = new List<String>();

            if (opp.Project__r != null) {

                if (String.isNotBlank(opp.Project__r.Name)) {
                    projectInfo.add(opp.Project__r.Name);
                }

                if (String.isNotBlank(
                    opp.Project__r.Project_Location__Street__s
                )) {
                    projectInfo.add(
                        opp.Project__r.Project_Location__Street__s
                    );
                }

                if (String.isNotBlank(
                    opp.Project__r.Project_Location__City__s
                )) {
                    projectInfo.add(
                        opp.Project__r.Project_Location__City__s
                    );
                }

                if (String.isNotBlank(
                    opp.Project__r.Project_Location__StateCode__s
                )) {
                    projectInfo.add(
                        opp.Project__r.Project_Location__StateCode__s
                    );
                }

                if (String.isNotBlank(
                    opp.Project__r.Project_Location__PostalCode__s
                )) {
                    projectInfo.add(
                        opp.Project__r.Project_Location__PostalCode__s
                    );
                }

                if (String.isNotBlank(
                    opp.Project__r.Project_Location__CountryCode__s
                )) {
                    projectInfo.add(
                        getCountryName(
                            opp.Project__r.Project_Location__CountryCode__s
                        )
                    );
                }
            }

            payload.put(
                'Project_Info',
                String.join(projectInfo, ', ')
            );

            // Amount = Total Due Amount
            payload.put(
                'amount',
                payment.Total_Due_Amount__c != null
                    ? String.valueOf(payment.Total_Due_Amount__c)
                    : ''
            );

            // 6. Fetch Bank Details from DocGenController
            // One local reference avoids executing the bank query four times.
            DocGenController.BankInfo bankInfo =
                DocGenController.getBankInfo(opp);

            payload.put('account_name', bankInfo.accountName);
            payload.put('account_no', bankInfo.accountNumber);
            payload.put('bank_name', bankInfo.bankName);
            payload.put('swift_code', bankInfo.swiftCode);

            System.debug(
                LoggingLevel.ERROR,
                'Tranche Payment Demand Letter Payload: ' +
                JSON.serialize(payload)
            );

            // 7. Save Payload as Salesforce File
            ContentVersion tokenFile = new ContentVersion();

            tokenFile.Title =
                'TranchePaymentDemandLetter_' +
                DateTime.now().getTime();

            tokenFile.PathOnClient =
                'TranchePaymentDemandLetter.json';

            tokenFile.VersionData =
                Blob.valueOf(JSON.serialize(payload));

            tokenFile.IsMajorVersion = true;

            insert tokenFile;

            ContentVersion savedFile = [
                SELECT Id, ContentDocumentId
                FROM ContentVersion
                WHERE Id = :tokenFile.Id
                LIMIT 1
            ];

            // 8. Prepare DGP Request
            Map<String, Object> requestMap =
                new Map<String, Object>();

            requestMap.put(
                'title',
                'Tranche Payment Demand Letter - ' + opp.Name
            );

            requestMap.put('keepIntermediate', false);
            requestMap.put('downloadFileFormat', 'pdf');

            // 9. Create Document Generation Process
            DocumentGenerationProcess dgp =
                new DocumentGenerationProcess();

            dgp.Type = 'GenerateAndConvert';

            dgp.DocumentTemplateId = templates[0].Id;

            dgp.DocGenAdditionalInput = opportunityId;
            dgp.DocGenAdditionalInputType = 'ContextService';

            dgp.DocumentInputType = 'DocumentTemplate';

            dgp.ReferenceObject = opportunityId;

            dgp.DocGenApiVersionType = 'Advanced';

            dgp.Status = 'InProgress';

            dgp.RequestText = JSON.serialize(requestMap);

            dgp.TokenDataContentDocumentId =
                savedFile.ContentDocumentId;

            insert dgp;

            result.isSuccess = true;
            result.dgpId = dgp.Id;

        } catch (Exception e) {

            result.isSuccess = false;

            result.errorMessage =
                e.getMessage() +
                ' (Line: ' + e.getLineNumber() + ')';

            System.debug(
                LoggingLevel.ERROR,
                'Tranche Payment Demand Letter Error: ' +
                e.getMessage() +
                '\n' + e.getStackTraceString()
            );
        }

        return result;
    }



    @AuraEnabled
    public static void sendToCustomer(Id opportunityId) {
        // upload them to SharePoint
        throw new AuraHandledException('Customer delivery is not configured yet.');
    }
}