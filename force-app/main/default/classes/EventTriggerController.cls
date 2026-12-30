public class EventTriggerController {

    public static void handleDuplicateEvents( List<Lead_Duplicate_Event__e> events ) {
        Set<Id> existingLeadIds = new Set<Id>();

        for (Lead_Duplicate_Event__e e : events) {
            if (String.isNotBlank(e.Existing_Lead_Id__c)) {
                existingLeadIds.add((Id)e.Existing_Lead_Id__c);
            }
        }

        if (existingLeadIds.isEmpty()) {
            return;
        }

        Map<Id, Lead> existingLeads = new Map<Id, Lead>([
            SELECT Id, Name, OwnerId, Owner.Name,LeadSource, Lead_Sub_Source__c,
                   IsConverted, ConvertedOpportunityId, ConvertedOpportunity.OwnerId, ConvertedContactId,
                   Multi_Channel_Engaged__c
            FROM Lead WHERE Id IN :existingLeadIds
            WITH SYSTEM_MODE
        ]);

        List<Re_Enquiry__c> reEnquiries = new List<Re_Enquiry__c>();
        List<Lead_Duplicate_Event__e> validEvents =new List<Lead_Duplicate_Event__e>();
        List<Lead> relatedLeads = new List<Lead>();

        Map<Id, Lead> leadsToUpdate = new Map<Id, Lead>();

        for (Lead_Duplicate_Event__e e : events) {

            if (String.isBlank(e.Existing_Lead_Id__c)) {
                continue;
            }
            Lead existingLead = existingLeads.get((Id)e.Existing_Lead_Id__c);

            if (existingLead == null) {
                continue;
            }

            // Recorded under the lead; a converted lead's re-enquiry is tagged to its opportunity too, and belongs
            // to the opportunity's owner
            Re_Enquiry__c enquiry = new Re_Enquiry__c();
            enquiry.Lead__c = existingLead.Id;
            if (existingLead.IsConverted && existingLead.ConvertedOpportunityId != null) {
                enquiry.Opportunity__c = existingLead.ConvertedOpportunityId;
            }
            enquiry.OwnerId = ownerOf(existingLead);

            enquiry.Re_Enquiry_Source__c = e.New_Lead_Source__c;
            enquiry.Re_Enquiry_Sub_Source__c = e.New_Lead_Sub_Source__c;
            enquiry.Enquiry_DateTime__c = System.now();
            enquiry.Source_Match__c =existingLead.LeadSource == e.New_Lead_Source__c ? 'Same Source': 'New Source';

            enquiry.Sub_Source_Match__c =existingLead.Lead_Sub_Source__c == e.New_Lead_Sub_Source__c ? 'Same Sub Source': 'New Sub Source';

            reEnquiries.add(enquiry);
            validEvents.add(e);
            relatedLeads.add(existingLead);

            // a converted lead cannot be edited
            if (existingLead.LeadSource != e.New_Lead_Source__c && !existingLead.IsConverted) {
                leadsToUpdate.put(
                    existingLead.Id,
                    new Lead(
                        Id = existingLead.Id,
                        Multi_Channel_Engaged__c = true
                    )
                );
            }
        }
        if (reEnquiries.isEmpty()) {
            return;
        }
        insert reEnquiries;

        List<Task> reEnquiryTasks = new List<Task>();

        for (Integer i = 0; i < reEnquiries.size(); i++) {
            Lead existingLead = relatedLeads[i];
            Re_Enquiry__c enquiry = reEnquiries[i];

            Task t = new Task();
            t.Subject = 'Re-Enquiry Lead is created';
            t.Status = 'Not Started';
            t.Priority = 'Normal';
            t.ActivityDate = Date.today();
            t.Description = 'Follow up on the new enquiry.';

            // a task cannot name a converted lead: it goes on the opportunity, with the contact the lead became
            if (existingLead.IsConverted && existingLead.ConvertedOpportunityId != null) {
                t.WhatId = existingLead.ConvertedOpportunityId;
                t.WhoId = existingLead.ConvertedContactId;
            } else {
                t.WhoId = existingLead.Id;
            }
            t.OwnerId = ownerOf(existingLead);

            reEnquiryTasks.add(t);
        }

        if (!reEnquiryTasks.isEmpty()) {
            insert reEnquiryTasks;
        }
        Set<Id> ownerIds = new Set<Id>();

        for (Lead l : relatedLeads) {
            Id ownerId = ownerOf(l);
            if (ownerId != null &&
                String.valueOf(ownerId).startsWith('005')) {
                ownerIds.add(ownerId);
            }
        }

        Map<Id, User> ownerUsers = new Map<Id, User>();

        if (!ownerIds.isEmpty()) {
            ownerUsers = new Map<Id, User>([
                SELECT Id, Name, Email FROM User
                WHERE Id IN :ownerIds
            ]);
        }

        List<EmailTemplate> templates = [
            SELECT Id, DeveloperName, HtmlValue, Subject
            FROM EmailTemplate
            WHERE DeveloperName = 'Re_Enquiry_Email'
            LIMIT 1
        ];

        String templateHtml;
        String emailSubject = 'New Re-Enquiry Created';

        if (!templates.isEmpty()) {
            templateHtml = templates[0].HtmlValue;
            if (String.isNotBlank(templates[0].Subject)) {
                emailSubject = templates[0].Subject;
            }
        } else {
            System.debug( 'Re-Enquiry email template was not found.' );
        }

        // Load JKP logos
        Map<String, ContentAsset> logoAssetsMap =new Map<String, ContentAsset>();
        for (ContentAsset asset : [SELECT Id, DeveloperName FROM ContentAsset WHERE DeveloperName IN ('Logo_White', 'Logo_Blue')]) {
            logoAssetsMap.put(asset.DeveloperName, asset);
        }

        String orgId = UserInfo.getOrganizationId();
        String orgDomainUrl =URL.getOrgDomainUrl().toExternalForm();

        String jkpWhiteLogoUrl = '';
        String jkpBlueLogoUrl = '';
        if (logoAssetsMap.containsKey('Logo_White')) {
            jkpWhiteLogoUrl = orgDomainUrl + '/file-asset-public/Logo_White' + '?oid=' + orgId;
        }

        if (logoAssetsMap.containsKey('Logo_Blue')) {
            jkpBlueLogoUrl =orgDomainUrl + '/file-asset-public/Logo_Blue' + '?oid=' + orgId;
        }
        String companyName = [ SELECT Name FROM Organization LIMIT 1].Name;
        Id notificationTypeId;

        List<CustomNotificationType> notificationTypes = [
            SELECT Id
            FROM CustomNotificationType
            WHERE DeveloperName = 'Re_Enquiry_Notification'
            LIMIT 1
        ];

        if (!notificationTypes.isEmpty()) {
            notificationTypeId = notificationTypes[0].Id;
        }
        List<Messaging.SingleEmailMessage> emails =new List<Messaging.SingleEmailMessage>();

        // Process each Re-Enquiry
        for (Integer i = 0; i < reEnquiries.size(); i++) {
            Re_Enquiry__c enquiry = reEnquiries[i];
            Lead existingLead = relatedLeads[i];
            Lead_Duplicate_Event__e e = validEvents[i];
            User ownerUser = ownerUsers.get(ownerOf(existingLead));

            String ownerName = existingLead.Name;
            String ownerEmail;

            if (ownerUser != null) {
                ownerName = ownerUser.Name;
                ownerEmail = ownerUser.Email;
            }

            String reEnquiryUrl = orgDomainUrl + '/' + enquiry.Id;

            if (templateHtml != null && ownerUser != null &&String.isNotBlank(ownerEmail)) {
                String emailBody = templateHtml;
                emailBody = emailBody.replace('{{JKP_LOGO_WHITE}}', jkpWhiteLogoUrl );
                emailBody = emailBody.replace( '{{JKP_LOGO_BLUE}}', jkpBlueLogoUrl);
                emailBody = emailBody.replace( '{{OWNER_NAME}}', safeHtml(ownerName));
                emailBody = emailBody.replace('{{LEAD_NAME}}', safeHtml(existingLead.Name));
                emailBody = emailBody.replace('{{ORIGINAL_SOURCE}}', safeHtml(existingLead.LeadSource));
                emailBody = emailBody.replace('{{ORIGINAL_SUB_SOURCE}}',safeHtml(existingLead.Lead_Sub_Source__c));
                emailBody = emailBody.replace('{{NEW_SOURCE}}',safeHtml(e.New_Lead_Source__c));
                emailBody = emailBody.replace('{{NEW_SUB_SOURCE}}', safeHtml(e.New_Lead_Sub_Source__c));
                emailBody = emailBody.replace('{{SOURCE_MATCH}}', safeHtml(enquiry.Source_Match__c));
                emailBody = emailBody.replace('{{SUB_SOURCE_MATCH}}', safeHtml(enquiry.Sub_Source_Match__c));
                emailBody = emailBody.replace('{{ENQUIRY_DATETIME}}', safeHtml(String.valueOf( enquiry.Enquiry_DateTime__c)));
                emailBody = emailBody.replace('{{REENQUIRY_URL}}', reEnquiryUrl );
                emailBody = emailBody.replace('{{COMPANY_NAME}}', safeHtml(companyName) );

                Messaging.SingleEmailMessage email =new Messaging.SingleEmailMessage();
                email.setToAddresses( new List<String>{ ownerEmail } );
                email.setSubject(emailSubject);
                email.setHtmlBody(emailBody);
                email.setSaveAsActivity(false);
                emails.add(email);
            }
            if (notificationTypeId != null &&
                ownerUser != null) {
                try {
                    Messaging.CustomNotification notification = new Messaging.CustomNotification();
                    notification.setNotificationTypeId(notificationTypeId);
                    notification.setTitle( 'New Re-Enquiry Created');
                    notification.setBody('A new Re-Enquiry has been created for Lead: ' + existingLead.Name );
                    notification.setTargetId(enquiry.Id);
                    notification.send(new Set<String>{String.valueOf(ownerUser.Id)});

                } catch (Exception ex) {
                    System.debug('Notification error: ' + ex.getMessage());
                }
            }
        }
        if (!emails.isEmpty()) {
            try {
                Messaging.SendEmailResult[] results = Messaging.sendEmail(emails, false);
                for (Integer i = 0; i < results.size(); i++) {
                    if (!results[i].isSuccess()) {
                        System.debug( 'Email send error: '+ results[i].getErrors()[0].getMessage());
                    }
                }
            } catch (Exception ex) {
                System.debug('Email sending error: ' + ex.getMessage());
            }
        }
        if (!leadsToUpdate.isEmpty()) {
            update leadsToUpdate.values();
        }
    }
    // Who follows a re-enquiry up: the opportunity's owner once the lead is converted, else the lead's owner
    private static Id ownerOf(Lead existingLead) {
        if (existingLead.IsConverted && existingLead.ConvertedOpportunityId != null
                && existingLead.ConvertedOpportunity.OwnerId != null) {
            return existingLead.ConvertedOpportunity.OwnerId;
        }
        return existingLead.OwnerId;
    }

    private static String safeHtml(String value) {
        return value == null ? '' : value.escapeHtml4();
    }
}