public without sharing class BatchForQCTaskEscalation implements Database.Batchable<sObject>, Schedulable {

    public Database.QueryLocator start(Database.BatchableContext bc) {
        Datetime cutoffTime = System.now().addHours(-48);
        return Database.getQueryLocator([
            SELECT Id, Subject, WhatId, CreatedDate, IsClosed, QC_Manager_Escalation_Sent__c
            FROM Task
            WHERE Subject = 'Internal QC Inspection'
            AND IsClosed = false
            AND WhatId != null
            AND CreatedDate <= :cutoffTime
            AND QC_Manager_Escalation_Sent__c = false
        ]);
    }

    public void execute(Database.BatchableContext bc, List<sObject> scope) {
        List<Task> taskScope = (List<Task>) scope;
        // Get QC Request IDs
        Set<Id> qcRequestIds = new Set<Id>();
        for (Task t : taskScope) {             
            qcRequestIds.add(t.WhatId);
        }

        Map<Id, QC_Request__c> qcRequestMap = new Map<Id, QC_Request__c>([
            SELECT Id, Name, OwnerId, Inspection_Engineer__c, Inspection_Engineer__r.Name
            FROM QC_Request__c
            WHERE Id IN :qcRequestIds
        ]);

        Set<Id> managerIds = new Set<Id>();
        for (QC_Request__c qc : qcRequestMap.values()) {
            if (qc.OwnerId != null) {
                managerIds.add(qc.OwnerId);
            }
        }

        Map<Id, User> managerMap = new Map<Id, User>([
            SELECT Id, Name, Email
            FROM User
            WHERE Id IN :managerIds
        ]);

        List<EmailTemplate> templates = [
            SELECT Id, DeveloperName, HtmlValue, Subject
            FROM EmailTemplate
            WHERE DeveloperName = 'QC_Task_Escalation_Email'
            LIMIT 1
        ];

        if (templates.isEmpty() || String.isBlank(templates[0].HtmlValue)) {
            System.debug('QC Task Escalation email template not found.');
            return;
        }

        EmailTemplate template = templates[0];

        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
        List<Task> tasksToUpdate = new List<Task>();

        String baseUrl = URL.getOrgDomainUrl().toExternalForm();

        for (Task t : taskScope) {              

            QC_Request__c qc = qcRequestMap.get(t.WhatId);
            if (qc == null || !managerMap.containsKey(qc.OwnerId)) {
                continue;
            }

            User qcManager = managerMap.get(qc.OwnerId);
            if (String.isBlank(qcManager.Email)) {
                continue;
            }

            String engineerName = '';
            if (qc.Inspection_Engineer__r != null) {
                engineerName = qc.Inspection_Engineer__r.Name;
            }

            Long pendingHours =
                (System.now().getTime() - t.CreatedDate.getTime()) / (60L * 60L * 1000L);

            String qcRequestUrl = baseUrl + '/lightning/r/QC_Request__c/' + qc.Id + '/view';

            String emailBody = template.HtmlValue;
            emailBody = emailBody.replace('{{QC_MANAGER_NAME}}',
                qcManager.Name == null ? '' : qcManager.Name.escapeHtml4());
            emailBody = emailBody.replace('{{INSPECTION_ENGINEER_NAME}}',
                engineerName == null ? '' : engineerName.escapeHtml4());
            emailBody = emailBody.replace('{{QC_REQUEST_NAME}}',
                qc.Name == null ? '' : qc.Name.escapeHtml4());
            emailBody = emailBody.replace('{{TASK_SUBJECT}}',
                t.Subject == null ? '' : t.Subject.escapeHtml4());
            emailBody = emailBody.replace('{{TASK_CREATED_DATE}}', t.CreatedDate.format());
            emailBody = emailBody.replace('{{PENDING_DURATION}}', String.valueOf(pendingHours) + ' hours');
            emailBody = emailBody.replace('{{QC_REQUEST_URL}}', qcRequestUrl.escapeHtml4());

            String emailSubject = template.Subject != null
                ? template.Subject
                : 'QC Inspection Task Escalation';
            emailSubject = emailSubject.replace('{{QC_REQUEST_NAME}}',
                qc.Name == null ? '' : qc.Name);

            Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
            email.setToAddresses(new List<String>{ qcManager.Email });
            email.setSubject(emailSubject);
            email.setHtmlBody(emailBody);
            email.setSaveAsActivity(false);

            emails.add(email);
            tasksToUpdate.add(t);
        }

        if (!emails.isEmpty()) {
            // From the verified Organization-Wide Email Address, so receiving servers accept it.
            List<Messaging.SendEmailResult> results = PartnerEmailSender.send(emails);
            List<Task> successfullyEscalated = new List<Task>();

            for (Integer i = 0; i < results.size(); i++) {
                if (results[i].isSuccess()) {
                    // Only the mark: IsClosed and CreatedDate, read above, cannot be saved
                    successfullyEscalated.add(new Task(
                        Id = tasksToUpdate[i].Id,
                        QC_Manager_Escalation_Sent__c = true
                    ));
                } else {
                    for (Messaging.SendEmailError err : results[i].getErrors()) {
                        System.debug('QC Escalation Email Failed: ' + err.getMessage());
                    }
                }
            }

            if (!successfullyEscalated.isEmpty()) {
                Database.update(successfullyEscalated, false);
            }
        }
    }

    public void finish(Database.BatchableContext bc) {
        System.debug('QC Task Escalation Batch Completed.');
    }

    public void execute(SchedulableContext sc) {
        Database.executeBatch(new BatchForQCTaskEscalation(), 10);
    }
}