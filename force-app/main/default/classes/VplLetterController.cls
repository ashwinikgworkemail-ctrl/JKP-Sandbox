public with sharing class VplLetterController {
    @AuraEnabled
    public static void createExternalQCTaskAndSendEmail(Id qcRequestId) {
        if (qcRequestId == null) {
            throw new AuraHandledException('QC Request ID is required.');
        }
        List<QC_Request__c> qcRecords = [
            SELECT Id, Name,  Unit__c,  Unit__r.Name,  Inspection_Engineer__c,
                   Inspection_Engineer__r.Name,
                   Inspection_Engineer__r.Email,
                   Opportunity__c,
                   Opportunity__r.Project__r.Name,
                   CS_Member__c,
                   CS_Member__r.Name,
                   CS_Member__r.Email,
                   Opportunity__r.CS_Member__c,
                   Opportunity__r.CS_Member__r.Name,
                   Opportunity__r.CS_Member__r.Email,
                   Opportunity__r.Account.Name,
                   Opportunity__r.Account.Email__c  FROM QC_Request__c WHERE Id = :qcRequestId  LIMIT 1 ];

        if (qcRecords.isEmpty()) {
            throw new AuraHandledException('QC Request not found.');
        }

        QC_Request__c qc = qcRecords[0];
        if (qc.Inspection_Engineer__c == null) {
            throw new AuraHandledException(
                'Inspection Engineer is not assigned to this QC Request.'
            );
        }
        List<EmailTemplate> templates = [
            SELECT Id, Name, DeveloperName, HtmlValue, Subject
            FROM EmailTemplate  WHERE DeveloperName = 'QC_Site_Visit_Notification_Reminder' LIMIT 1 ];

        if (templates.isEmpty()) {
            throw new AuraHandledException('QC-Site-Visit Notification & Reminder email template was not found.' );
        }

        EmailTemplate template = templates[0];
        if (String.isBlank(template.HtmlValue)) {
            throw new AuraHandledException('The QC Site Visit email template does not contain HTML content.' );
        }

        Map<String, String> recipientMap = new Map<String, String>();
        // The CS member can sit on the request or on the booking; the request wins when both are set.
        User csMember = qc.CS_Member__r != null ? qc.CS_Member__r
            : (qc.Opportunity__r != null ? qc.Opportunity__r.CS_Member__r : null);
        if (csMember != null && String.isNotBlank(csMember.Email)) {
            recipientMap.put(csMember.Email, csMember.Name);
        }

        if (qc.Inspection_Engineer__r != null && String.isNotBlank(qc.Inspection_Engineer__r.Email)) {
            recipientMap.put(qc.Inspection_Engineer__r.Email, qc.Inspection_Engineer__r.Name);
        }

        if (qc.Opportunity__r != null && qc.Opportunity__r.Account != null && String.isNotBlank(qc.Opportunity__r.Account.Email__c)) {
            recipientMap.put(qc.Opportunity__r.Account.Email__c, qc.Opportunity__r.Account.Name);
        }

        if (recipientMap.isEmpty()) {
            throw new AuraHandledException('No email addresses found for CS Member, Inspection Engineer, or Customer.');
        }
		List<Task> vplTasks = [
			SELECT Id, Subject, Status
			FROM Task
			WHERE WhatId = :qc.Id
			AND Subject = 'VPL & Ext QC'
			AND IsClosed = false
		];

		for (Task vplTask : vplTasks) {
			vplTask.Status = 'Completed';
		}

		if (!vplTasks.isEmpty()) {
			// This IS the Next Action route, so the guard that refuses a hand close stands aside.
			QCRequestTriggerHandler.taskClosedByAutomation = true;
			try {
				update vplTasks;
			} finally {
				QCRequestTriggerHandler.taskClosedByAutomation = false;
			}
		}
        Task externalTask = new Task();
        // The CS member owns the External QC step. The engineer must NEVER own it: the task-owner
        // rule lets an owner edit their own task, so an engineer who owned this one could edit and
        // close the external inspection - which is exactly what QA reported. With no CS member the
        // task goes to the QC manager by role, and only then to the request's own owner.
        Id csMemberId = qc.CS_Member__c != null ? qc.CS_Member__c
            : (qc.Opportunity__r != null ? qc.Opportunity__r.CS_Member__c : null);
        externalTask.OwnerId = csMemberId != null ? csMemberId : qcManagerOrOwner(qc.Id);
        externalTask.Subject = 'External QC Inspection';
        externalTask.WhatId = qc.Id;
        externalTask.Status = 'Not Started';
        externalTask.Priority = 'Normal';

        insert externalTask;

        // BRD: the request is only "External QC Ready for Inspection" once the VPL step is done and
        // the external inspection exists. Nothing moved the status here before, so every request
        // sat on "Internal QC Completed" for ever.
        QCRequestTriggerHandler.statusSetByAutomation = true;
        try {
            update new QC_Request__c(
                Id = qc.Id,
                QC_Request_Status__c = 'External QC Ready for Inspection'
            );
        } finally {
            QCRequestTriggerHandler.statusSetByAutomation = false;
        }

        Map<String, ContentAsset> logoAssetsMap = new Map<String, ContentAsset>();
        for (ContentAsset asset : [
            SELECT Id, DeveloperName
            FROM ContentAsset
            WHERE DeveloperName IN ('Logo_White', 'Logo_Blue')
            WITH SYSTEM_MODE ]) {  logoAssetsMap.put(asset.DeveloperName, asset); }

        String orgId = UserInfo.getOrganizationId();
        String orgDomainUrl = URL.getOrgDomainUrl().toExternalForm();
        String jkpWhiteLogoUrl = '';
        String jkpBlueLogoUrl = '';

        if (logoAssetsMap.containsKey('Logo_White')) {
            jkpWhiteLogoUrl = orgDomainUrl + '/file-asset-public/Logo_White?oid=' + orgId;
        }

        if (logoAssetsMap.containsKey('Logo_Blue')) {
            jkpBlueLogoUrl =  orgDomainUrl + '/file-asset-public/Logo_Blue?oid=' + orgId;
        }

        String baseUrl = URL.getOrgDomainUrl().toExternalForm();

        String projectName = '';
        String unitName = '';
        String customerName = '';
        String csMemberName = '';
        String engineerName = '';

        if (qc.Opportunity__r != null) {
            if (qc.Opportunity__r.Project__r != null) {
                projectName = qc.Opportunity__r.Project__r.Name;
            }

            if (qc.Opportunity__r.Account != null) {
                customerName = qc.Opportunity__r.Account.Name;
            }

            if (csMember != null) {
                csMemberName = csMember.Name;
            }
        }

        if (qc.Unit__r != null) {
            unitName = qc.Unit__r.Name;
        }

        if (qc.Inspection_Engineer__r != null) {
            engineerName = qc.Inspection_Engineer__r.Name;
        }

        String qcRequestUrl = baseUrl + '/lightning/r/QC_Request__c/' + qc.Id + '/view';

        List<Messaging.SingleEmailMessage> emails =  new List<Messaging.SingleEmailMessage>();
        for (String recipientEmail : recipientMap.keySet()) {
            String recipientName = recipientMap.get(recipientEmail);
            String emailBody = template.HtmlValue;

            // Replace template placeholders.
            emailBody = emailBody.replace('{{RECIPIENT_NAME}}',escapeHtml(recipientName));
            emailBody = emailBody.replace('{{QC_REQUEST_NAME}}', escapeHtml(qc.Name) );
            emailBody = emailBody.replace('{{PROJECT_NAME}}', escapeHtml(projectName) );
            emailBody = emailBody.replace('{{UNIT_NAME}}',escapeHtml(unitName));
            emailBody = emailBody.replace('{{CUSTOMER_NAME}}', escapeHtml(customerName));
            emailBody = emailBody.replace('{{CS_MEMBER_NAME}}',escapeHtml(csMemberName));
            emailBody = emailBody.replace('{{INSPECTION_ENGINEER_NAME}}',escapeHtml(engineerName));
            emailBody = emailBody.replace('{{QC_REQUEST_URL}}',qcRequestUrl );
            emailBody = emailBody.replace('{{JKP_LOGO_WHITE}}', jkpWhiteLogoUrl);

            emailBody = emailBody.replace( '{{JKP_LOGO_BLUE}}',jkpBlueLogoUrl);
            String emailSubject = template.Subject;
            if (String.isBlank(emailSubject)) {
                emailSubject ='QC Site Visit Notification & Reminder'; }

            emailSubject = emailSubject.replace('{{QC_REQUEST_NAME}}',qc.Name);

            Messaging.SingleEmailMessage email =new Messaging.SingleEmailMessage();

            email.setToAddresses(new List<String>{ recipientEmail } );

            email.setSubject(emailSubject);
            email.setHtmlBody(emailBody);
            email.setSaveAsActivity(false);

            emails.add(email);
        }

        // Send emails.
        // From the verified Organization-Wide Email Address, so receiving servers accept it.
        List<Messaging.SendEmailResult> results = PartnerEmailSender.send(emails);
        for (Integer i = 0; i < results.size(); i++) {
            if (!results[i].isSuccess()) {
                String errorMessage =  'Unable to send QC Site Visit notification.';
                if (results[i].getErrors() != null && !results[i].getErrors().isEmpty()) {
                    errorMessage += ' ' +  results[i].getErrors()[0].getMessage();
                }
                throw new AuraHandledException(errorMessage);
            }
        }

        sendQcSiteVisitNotification(qc);
    }

    private static void sendQcSiteVisitNotification(QC_Request__c qc) {
        Set<String> recipientIds = new Set<String>();

        Id csMemberId = qc.CS_Member__c != null
            ? qc.CS_Member__c
            : (qc.Opportunity__r != null ? qc.Opportunity__r.CS_Member__c : null);

        if (csMemberId != null) {
            recipientIds.add(String.valueOf(csMemberId));
        }
        if (qc.Inspection_Engineer__c != null) {
            recipientIds.add(String.valueOf(qc.Inspection_Engineer__c));
        }

        if (recipientIds.isEmpty()) {
            return;
        }

        List<CustomNotificationType> notificationTypes = [
            SELECT Id
            FROM CustomNotificationType
            WHERE DeveloperName = 'QC_Site_Visit_Notification_Reminder'
            WITH SYSTEM_MODE
            LIMIT 1
        ];

        if (notificationTypes.isEmpty()) {
            System.debug(LoggingLevel.ERROR,
                'QC_Site_Visit_Notification_Reminder custom notification type was not found.');
            return;
        }

        Messaging.CustomNotification notification =
            new Messaging.CustomNotification();
        notification.setNotificationTypeId(notificationTypes[0].Id);
        notification.setTargetId(qc.Id);
        notification.setTitle('QC Site Visit Notification & Reminder');
        notification.setBody(
            'External QC Site Visit has been initiated for Project '
            + projectName(qc)
            + ', Unit '
            + unitName(qc)
            + '. Please coordinate with the concerned team and ensure the site is ready for inspection.'
        );
        notification.send(recipientIds);
    }

    private static String projectName(QC_Request__c qc) {
        return qc.Opportunity__r != null &&
            qc.Opportunity__r.Project__r != null
            ? qc.Opportunity__r.Project__r.Name
            : '';
    }

    private static String unitName(QC_Request__c qc) {
        return qc.Unit__r != null ? qc.Unit__r.Name : '';
    }

    private static String escapeHtml(String value) {
        return String.isBlank(value)  ? '' : value.escapeHtml4();
    }

    /**
     * Who owns the External QC step when the booking names no CS member.
     *
     * Never the inspection engineer. The QC manager role first; if nobody holds it, the owner of
     * the QC Request itself, which is at worst a person who can reassign it.
     */
    private static Id qcManagerOrOwner(Id qcRequestId) {
        List<User> managers = [
            SELECT Id FROM User
            WHERE UserRole.Name = 'Senior Manager QA' AND IsActive = true
            WITH SYSTEM_MODE ORDER BY CreatedDate ASC LIMIT 1
        ];
        if (!managers.isEmpty()) {
            return managers[0].Id;
        }
        List<QC_Request__c> owners = [
            SELECT OwnerId FROM QC_Request__c WHERE Id = :qcRequestId WITH SYSTEM_MODE LIMIT 1
        ];
        return owners.isEmpty() ? null : owners[0].OwnerId;
    }
}