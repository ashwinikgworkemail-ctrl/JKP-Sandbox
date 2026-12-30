public with sharing class ScheduleVisitController {

    @AuraEnabled
    public static Id createVisit(Id leadId,Id opportunityId,Id projectId,String requirementType,Date visitDate,String visitTime,String remarks, Id parentVisitId) {
        if (projectId == null) {
            throw new AuraHandledException('Project is required.');
        }

        if (String.isBlank(requirementType)) {
            throw new AuraHandledException('Requirement Type is required.');
        }

        if (visitDate == null) {
            throw new AuraHandledException('Visit Date is required.');
        }

        if (String.isBlank(visitTime)) {
            throw new AuraHandledException('Visit Time is required.');
        }

        Time parsedVisitTime;
        try {
            String timeValue = visitTime.trim().toUpperCase();
            Integer hour;
            Integer minute;
            Integer second = 0;
                Boolean isPM = timeValue.endsWith('PM');
                timeValue = timeValue.replace('AM', '').replace('PM', '').trim();
                List<String> parts = timeValue.split(':');
                hour = Integer.valueOf(parts[0]);
                minute = Integer.valueOf(parts[1]);
                if (parts.size() > 2) {
                    second = Integer.valueOf(parts[2].split('\\.')[0]);
                }
                if (isPM && hour != 12) {
                    hour += 12;
                } else if (!isPM && hour == 12) {
                    hour = 0;
                }
            parsedVisitTime = Time.newInstance(hour, minute, second, 0);

        } catch (Exception e) {
            throw new AuraHandledException('Invalid Visit Time: ' + visitTime);
        }

        Visit__c visit = new Visit__c();

        visit.Lead__c = leadId;
        visit.Opportunity__c = opportunityId;
        visit.Project__c = projectId;
        visit.Requirement_Type__c = requirementType;
        visit.Visit_Date__c = visitDate;
        visit.Visit_Time__c = parsedVisitTime;
        visit.Remarks__c = remarks;
        if (parentVisitId != null) {
            visit.Visit__c = parentVisitId;
        }
        visit.Status__c = 'Upcoming';
        insert visit;
        if (parentVisitId != null) {
            Visit__c oldVisit = [SELECT Id, Status__c FROM Visit__c WHERE Id = :parentVisitId LIMIT 1];
            oldVisit.Status__c = 'Rescheduled';
            update oldVisit;
        }

        if (leadId != null) {
        Lead lead = [SELECT Id, Status FROM Lead WHERE Id = :leadId LIMIT 1 ];
        Integer visitCount = [SELECT COUNT()  FROM Visit__c WHERE Lead__c = :leadId ];

        if (visitCount == 1) {
            lead.Status = 'Site Visit Scheduled';
            update lead;
        }
    }
        SendVisitStatusEmail(visit.Id,parentVisitId != null ? 'Rescheduled' : 'Upcoming');
    return visit.Id;
    }
    @AuraEnabled(cacheable=true)
    public static Lead getLeadDetails(Id leadId) {
        if (leadId == null) {
            return null;
        }
        return [ SELECT Id,Unit_Type__c, Project__c FROM Lead WHERE Id = :leadId LIMIT 1];
    }
    @AuraEnabled(cacheable=true)
    public static Opportunity getOpportunityDetails(Id opportunityId) {

        if (opportunityId == null) {
            return null;
        }

        return [ SELECT Id,Project__c, Project__r.Name, Unit__c, Unit__r.Name,Unit__r.Unit_Type__c FROM Opportunity WHERE Id = :opportunityId LIMIT 1 ];
    }
    @AuraEnabled
    public static List<Visit__c> getVisits(Id recordId) {
        List<Visit__c> result = new List<Visit__c>();

        if (recordId == null) {
            return result;
        }
        String objectName = recordId.getSObjectType().getDescribe().getName();
        List<Visit__c> visitRecords;
        if (objectName == 'Lead') {
            visitRecords = [SELECT Id,Name,Visit_Date__c, Visit_Time__c, Remarks__c,Requirement_Type__c,  Status__c,Project__c,Project__r.Name
                FROM Visit__c
                WHERE Lead__c = :recordId
                ORDER BY createdDate DESC
            ];
        } else if (objectName == 'Opportunity') {
            visitRecords = [
                SELECT Id,Name, Visit_Date__c, Visit_Time__c,Remarks__c, Requirement_Type__c, Status__c, Project__c, Project__r.Name
                FROM Visit__c
                WHERE Opportunity__c = :recordId
                ORDER BY createdDate DESC
            ];
        }
        for (Visit__c visit : visitRecords) {
            result.add(visit);
        }
        return result;
    }
    @AuraEnabled
    public static void updateVisitStatus(Id visitId, String status, String remarks) {
        if (visitId == null) {
            throw new AuraHandledException('Visit Id is required.');
        }
        if (status != 'Completed' && status != 'Cancelled') {
            throw new AuraHandledException('Invalid Visit Status.');
        }
        if (status == 'Cancelled' && String.isBlank(remarks)) {
            throw new AuraHandledException('A cancellation reason is required.');
        }
        Visit__c visit = [ SELECT Id,Status__c,Lead__c FROM Visit__c WHERE Id = :visitId  LIMIT 1  ];
        visit.Status__c = status;
        if (status == 'Cancelled') {
            visit.Remarks__c = remarks.trim();
        }
        update visit;
        if (status == 'Completed' && visit.Lead__c != null) {
            Lead lead = [SELECT Id, Status FROM Lead WHERE Id = :visit.Lead__c LIMIT 1];
            if (lead.Status == 'Site Visit Scheduled') {
                lead.Status = 'Visited';
                update lead;
            }
        }
        sendVisitStatusEmail(visit.Id, status);
    }
    
    private static void sendVisitStatusEmail(Id visitId, String emailStatus) {
        try {
            Visit__c visit = [SELECT Id, Name, Status__c, Visit_Date__c, Visit_Time__c,
                    Requirement_Type__c, Remarks__c,
                    Project__r.Name,
                    Lead__r.Name, Lead__r.Email
                FROM Visit__c
                WHERE Id = :visitId
                LIMIT 1
            ];

            if (visit.Lead__r == null ||
                String.isBlank(visit.Lead__r.Email)) {
                System.debug('Visit email skipped: Lead email is blank.');
                return;
            }

            String statusMessage;
            String statusColor;

            switch on emailStatus {
                when 'Upcoming' {
                    statusMessage ='Your site visit has been scheduled. Please review the details below.';
                    statusColor = '#237644';
                }
                when 'Rescheduled' {
                    statusMessage ='Your site visit has been rescheduled. Please review your updated visit details below.';
                    statusColor = '#9b6b16';
                }
                when 'Completed' {
                    statusMessage ='Your site visit has been marked as completed. Thank you for visiting us.';
                    statusColor = '#237644';
                }
                when 'Cancelled' {
                    statusMessage ='Your site visit has been cancelled. Please review the details below.';
                    statusColor = '#b42332';
                }
                when else {
                    return;
                }
            }

            String subject ='John Keells Properties | Site Visit ' + emailStatus;
            Map<String, String> logoUrls = new Map<String, String>();
            for (ContentAsset asset : [ SELECT DeveloperName FROM ContentAsset WHERE DeveloperName IN ('Logo_White', 'Logo_Blue') WITH SYSTEM_MODE ]) {
                logoUrls.put(asset.DeveloperName,
                    URL.getOrgDomainUrl().toExternalForm()
                        + '/file-asset-public/'
                        + asset.DeveloperName
                        + '?oid=' + UserInfo.getOrganizationId()
                );
            }

            List<EmailTemplate> templates = [
                SELECT Id, DeveloperName, HtmlValue, Subject
                FROM EmailTemplate
                WHERE DeveloperName = 'Visit_Status_Notification'
                LIMIT 1
            ];

            if (templates.isEmpty() ||
                String.isBlank(templates[0].HtmlValue)) {
                System.debug( LoggingLevel.ERROR,'Visit_Status_Notification template was not found or has no HTML.' );
                return;
            }

            EmailTemplate template = templates[0];
            String emailBody = template.HtmlValue;
            String leadName = escapeHtml(visit.Lead__r.Name == null? 'Customer': visit.Lead__r.Name );
            String projectName = escapeHtml( visit.Project__r == null || String.isBlank(visit.Project__r.Name)  ? 'Not specified' : visit.Project__r.Name );
            String requirementType = escapeHtml( String.isBlank(visit.Requirement_Type__c) ? 'Not specified' : visit.Requirement_Type__c  );
            String visitReference = escapeHtml(visit.Name == null ? '' : visit.Name );
            String visitDate = visit.Visit_Date__c == null ? 'Not specified' : visit.Visit_Date__c.format();
            String visitTime = visit.Visit_Time__c == null ? 'Not specified': String.valueOf(visit.Visit_Time__c);
            String cancellationRow = '';

            if (emailStatus == 'Cancelled' &&
                String.isNotBlank(visit.Remarks__c)) {
                cancellationRow =
                    '<tr>' +
                        '<td width="38%" style="padding:13px 12px;' +
                        'border-bottom:1px solid #e5e9ee;' +
                        'font-size:12px;color:#52606d;">' +
                        'Cancellation Reason</td>' +
                        '<td style="padding:13px 12px;' +
                        'border-bottom:1px solid #e5e9ee;' +
                        'font-size:12px;color:#17233f;">' +
                        escapeHtml(visit.Remarks__c) +
                        '</td>' +
                    '</tr>';
            }
            emailBody = emailBody.replace('{{JKP_LOGO_WHITE}}',logoUrls.containsKey('Logo_White')? logoUrls.get('Logo_White') : '' );
            emailBody = emailBody.replace('{{JKP_LOGO_BLUE}}', logoUrls.containsKey('Logo_Blue') ? logoUrls.get('Logo_Blue') : '');
            emailBody = emailBody.replace('{{LEAD_NAME}}', leadName);
            emailBody = emailBody.replace('{{VISIT_REFERENCE}}', visitReference);
            emailBody = emailBody.replace('{{PROJECT_NAME}}', projectName );
            emailBody = emailBody.replace('{{REQUIREMENT_TYPE}}', requirementType);
            emailBody = emailBody.replace('{{VISIT_DATE}}', visitDate);
            emailBody = emailBody.replace('{{VISIT_TIME}}',escapeHtml(visitTime));
            emailBody = emailBody.replace('{{VISIT_STATUS}}',escapeHtml(emailStatus));
            emailBody = emailBody.replace('{{STATUS_MESSAGE}}',escapeHtml(statusMessage));
            emailBody = emailBody.replace('{{STATUS_COLOR}}', statusColor);
            emailBody = emailBody.replace('{{CANCELLATION_REASON_ROW}}', cancellationRow);
            String finalSubject = String.isBlank(template.Subject) ? subject: template.Subject.replace('{{VISIT_STATUS}}', emailStatus);

            Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();

            email.setToAddresses(new String[] { visit.Lead__r.Email });
            email.setSubject(finalSubject);
            email.setHtmlBody(emailBody);
            email.setSaveAsActivity(false);

            Messaging.SendEmailResult[] results = Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ email },false );

            if (!results.isEmpty() && !results[0].isSuccess()) {
                for (Messaging.SendEmailError sendError :
                    results[0].getErrors()) {
                    System.debug(LoggingLevel.ERROR,'Visit email failed: ' + sendError.getMessage());
                }
            }
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR,'Visit email error: ' + e.getMessage());
        }
    }
    private static String escapeHtml(String value) {
        if (value == null) {
            return '';
        }
        return value
            .replace('&', '&amp;')
            .replace('<', '&lt;')
            .replace('>', '&gt;')
            .replace('"', '&quot;')
            .replace('\'', '&#39;');
    }

}