global class QCRectificationReminderBatch implements Database.Batchable<sObject>, Schedulable {

    private static final String TEMPLATE_NAME = 'Escalation_Email_For_QC_Rectification';

    /** How long a request may sit in rectification before the contractor is chased.
     *  Lowered from 5 to 1 for testing (2026-11-19); the business figure is 5 days. */
    private static final Integer REMINDER_AFTER_DAYS = 1;

    /**
     * The project whose contractors are chased: the booking's, or the unit's when the request has
     * no booking. Internal QC runs on unsold units too, and those used to be skipped here, so
     * their rectification was never chased at all.
     */
    private static Id projectOf(QC_Request__c qc) {
        if (qc.Opportunity__r != null && qc.Opportunity__r.Project__c != null) {
            return qc.Opportunity__r.Project__c;
        }
        return qc.Unit__r?.Floor__r?.Block__r?.Project__c;
    }

    global void execute(SchedulableContext sc) {
        Database.executeBatch(new QCRectificationReminderBatch(), 200);
    }

    global Database.QueryLocator start(Database.BatchableContext bc) {
        Datetime cutoffDate = System.now().addDays(-REMINDER_AFTER_DAYS);
        return Database.getQueryLocator([
            SELECT Id,Name,OwnerId,
                   Opportunity__c,Opportunity__r.Project__c,
                   Opportunity__r.Project__r.Name,
                   Unit__c,Unit__r.Name,
                   Unit__r.Floor__r.Block__r.Project__c,
                   Unit__r.Floor__r.Block__r.Project__r.Name,
                   Rectification_Started_At__c, Rectification_Reminder_Sent__c
            FROM QC_Request__c
            WHERE QC_Request_Status__c = 'Internal QC Rectification In-Progress'
            AND Rectification_Started_At__c < :cutoffDate
            AND Rectification_Reminder_Sent__c = false
        ]);
    }
    global void execute(Database.BatchableContext bc, List<sObject> scope) {
        List<QC_Request__c> records = (List<QC_Request__c>) scope;
        if (records.isEmpty()) {
            return;
        }
        List<EmailTemplate> templates = [ SELECT Id, DeveloperName, HtmlValue, Subject
            FROM EmailTemplate WHERE DeveloperName = :TEMPLATE_NAME LIMIT 1 ];

        if (templates.isEmpty()) {
            System.debug('QC Rectification Reminder template not found.');
            return;
        }
        EmailTemplate template = templates[0];
        if (String.isBlank(template.HtmlValue)) {
            System.debug('Email template HTML body is empty.');
            return;
        }
        Set<Id> projectIds = new Set<Id>();
        Set<Id> ownerIds = new Set<Id>();
        for (QC_Request__c qc : records) {
            if (projectOf(qc) != null) {
                projectIds.add(projectOf(qc));
                ownerIds.add(qc.OwnerId);
            }
        }

        if (projectIds.isEmpty()) {
            return;
        }
        Map<Id, User> qcManagersById = new Map<Id, User>([SELECT Id, Name, Email FROM User WHERE Id IN :ownerIds]);

        Map<Id, List<Contractor_Detail__c>> contractorsByProject = new Map<Id, List<Contractor_Detail__c>>();
        for (Contractor_Detail__c contractor : [
            SELECT Id, Name, Email__c, Project__c
            FROM Contractor_Detail__c
            WHERE Project__c IN :projectIds
            AND Email__c != null
        ]) {
            if (!contractorsByProject.containsKey(contractor.Project__c)) {
                contractorsByProject.put(contractor.Project__c, new List<Contractor_Detail__c>());
            }
            contractorsByProject.get(contractor.Project__c).add(contractor);
        }

        Map<String, ContentAsset> logoAssetsMap = new Map<String, ContentAsset>();
        for (ContentAsset asset : [
            SELECT Id, DeveloperName
            FROM ContentAsset
            WHERE DeveloperName IN ('Logo_White', 'Logo_Blue')
            WITH SYSTEM_MODE
        ]) {
            logoAssetsMap.put(asset.DeveloperName, asset);
        }

        String orgId = UserInfo.getOrganizationId();
        String orgDomainUrl = URL.getOrgDomainUrl().toExternalForm();
        String jkpWhiteLogoUrl = '';
        String jkpBlueLogoUrl = '';

        if (logoAssetsMap.containsKey('Logo_White')) {
            jkpWhiteLogoUrl = orgDomainUrl + '/file-asset-public/Logo_White?oid=' + orgId;
        }
        if (logoAssetsMap.containsKey('Logo_Blue')) {
            jkpBlueLogoUrl = orgDomainUrl + '/file-asset-public/Logo_Blue?oid=' + orgId;
        }
        String baseUrl = orgDomainUrl;

        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
        List<Id> emailToQcMap = new List<Id>();                // index matches emails list
        Map<Id, Integer> expectedEmailCount = new Map<Id, Integer>();

        for (QC_Request__c qc : records) {

            if (projectOf(qc) == null) {
                System.debug('Project not found for QC Request: ' + qc.Name);
                continue;
            }
            User qcManager = qcManagersById.get(qc.OwnerId);
            if (qcManager == null || String.isBlank(qcManager.Email)) {
                System.debug('QC Manager email not found for QC Request: ' + qc.Name);
                continue;
            }
            Id projectId = projectOf(qc);
            List<Contractor_Detail__c> contractors = contractorsByProject.get(projectId);

            if (contractors == null || contractors.isEmpty()) {
                System.debug('No contractors found for Project: ' + projectId);
                continue;
            }
            String qcRequestUrl = baseUrl + '/lightning/r/QC_Request__c/' + qc.Id + '/view';
            String projectName = qc.Opportunity__r?.Project__r != null
                ? qc.Opportunity__r.Project__r.Name
                : qc.Unit__r?.Floor__r?.Block__r?.Project__r?.Name;
            String unitName = qc.Unit__r != null ? qc.Unit__r.Name : '';

            // One email per request, addressed to every contractor of the project together -
            // not a separate copy per contractor.
            List<String> contractorAddresses = new List<String>();
            List<String> contractorNames = new List<String>();
            for (Contractor_Detail__c contractor : contractors) {
                if (String.isBlank(contractor.Email__c)) {
                    continue;
                }
                String address = contractor.Email__c.trim();
                if (!contractorAddresses.contains(address)) {
                    contractorAddresses.add(address);
                }
                if (String.isNotBlank(contractor.Name) && !contractorNames.contains(contractor.Name)) {
                    contractorNames.add(contractor.Name);
                }
            }
            if (contractorAddresses.isEmpty()) {
                continue;
            }

            String emailBody = template.HtmlValue;
            emailBody = emailBody.replace('{{CONTRACTOR_NAME}}', ChecklistFormController.greetingFor(contractorNames));
            emailBody = emailBody.replace('{{QC_REQUEST_NAME}}', qc.Name);
            emailBody = emailBody.replace('{{PROJECT_NAME}}', projectName == null ? '' : projectName);
            emailBody = emailBody.replace('{{UNIT_NAME}}', unitName);
            emailBody = emailBody.replace('{{QC_MANAGER_NAME}}', qcManager.Name);
            emailBody = emailBody.replace('{{QC_REQUEST_URL}}', qcRequestUrl);
            emailBody = emailBody.replace('{{JKP_LOGO_WHITE}}', jkpWhiteLogoUrl);
            emailBody = emailBody.replace('{{JKP_LOGO_BLUE}}', jkpBlueLogoUrl);

            String emailSubject = template.Subject != null ? template.Subject : 'Rectification Pending for More Than ' + REMINDER_AFTER_DAYS + ' Day(s)';
            emailSubject = emailSubject.replace('{{QC_REQUEST_NAME}}', qc.Name);

            Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
            email.setToAddresses(contractorAddresses);
            if (!contractorAddresses.contains(qcManager.Email)) {
                email.setCcAddresses(new List<String>{ qcManager.Email });
            }
            email.setSubject(emailSubject);
            email.setHtmlBody(emailBody);
            email.setSaveAsActivity(false);

            emails.add(email);
            emailToQcMap.add(qc.Id);
            expectedEmailCount.put(qc.Id, 1);

            System.debug('Contractor Emails: ' + String.join(contractorAddresses, ', '));
            System.debug('QC Manager CC: ' + qcManager.Email);
        }
        if (emails.isEmpty()) {
            return;
        }
        // From the verified Organization-Wide Email Address, so receiving servers accept it.
        List<Messaging.SendEmailResult> results = PartnerEmailSender.send(emails);
        Map<Id, Integer> successfulEmailCount = new Map<Id, Integer>();

        for (Integer k = 0; k < results.size(); k++) {
            Id qcId = emailToQcMap[k];

            if (results[k].isSuccess()) {
                Integer current = successfulEmailCount.containsKey(qcId)
                    ? successfulEmailCount.get(qcId) : 0;
                successfulEmailCount.put(qcId, current + 1);
                System.debug('Rectification email sent successfully for QC Request: ' + qcId);
            } else {
                for (Messaging.SendEmailError err : results[k].getErrors()) {
                    System.debug('Email failed for QC Request: ' + qcId +
                                 ' | Error: ' + err.getMessage());
                }
            }
        }
        List<QC_Request__c> recordsToUpdate = new List<QC_Request__c>();

        for (Id qcId : expectedEmailCount.keySet()) {
            Integer successCount = successfulEmailCount.containsKey(qcId) ? successfulEmailCount.get(qcId) : 0;
            if (successCount == expectedEmailCount.get(qcId)) {
                recordsToUpdate.add(new QC_Request__c(
                    Id = qcId,
                    Rectification_Reminder_Sent__c = true
                ));
            }
        }
        if (!recordsToUpdate.isEmpty()) {
            Database.update(recordsToUpdate, false);
        }
    }
    global void finish(Database.BatchableContext bc) {
        System.debug('QC Rectification Reminder Batch Completed.');
    }
}