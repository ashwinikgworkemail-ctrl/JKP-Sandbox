/**
 * Next Action of Legal's "Confirm / amend DOA" task (BRD DOA 08 - DOA 09).
 *
 * Legal generates the Deed of Assignment from the team's CLM template (DOASpecimen), reads it, and
 * confirms. Confirming files that PDF in the ticket's Confirmed DOA folder and closes the task, and
 * Case_DeedOfAssignment emails the same PDF to the customer in the same transaction - so the version
 * Legal closes on is the version the customer receives. Amending is simply generating again before
 * confirming; every confirmed version stays in the folder.
 *
 * If the email is refused nothing is closed and nothing is filed, and Legal can try again (DOA 09.4).
 */
public with sharing class DoaConfirmDeedController {

    public class View {
        @AuraEnabled public Id caseId;
        @AuraEnabled public String caseNumber;
        @AuraEnabled public Boolean hasStep = false;
        @AuraEnabled public String message;
        @AuraEnabled public String assignor;
        @AuraEnabled public String assignee;
        @AuraEnabled public String unitName;
        @AuraEnabled public String projectName;
        @AuraEnabled public String settlement;
        @AuraEnabled public String sendTo;
        @AuraEnabled public Integer confirmedVersions = 0;
    }

    @AuraEnabled
    public static View load(String recordId) {
        try {
            Id caseId = resolveCaseId(recordId);
            Case ticket = ticket(caseId);
            View view = new View();
            view.caseId = caseId;
            view.caseNumber = ticket.CaseNumber;
            view.assignor = ticket.Opportunity__r?.Account?.Name;
            view.assignee = ticket.New_Buyer_Name__c;
            view.unitName = ticket.Opportunity__r?.Unit__r?.Unit_Name_Code__c;
            view.projectName = ticket.Opportunity__r?.Project__r?.Name;
            view.settlement = ticket.Amount_Settlement_Type__c;
            view.sendTo = String.isNotBlank(ticket.ContactEmail) ? ticket.ContactEmail : ticket.New_Buyer_Email__c;
            view.confirmedVersions = [
                SELECT COUNT() FROM Sub_Document__c
                WHERE Document__r.Case__c = :caseId AND Document__r.Name = :CaseClmDocuments.FOLDER_DOA
                WITH SYSTEM_MODE
            ];
            if (ticket.Type != 'Deed of Assignment') {
                view.message = 'This screen is for Deed of Assignment tickets.';
            } else if (openStep(caseId) == null) {
                view.message = 'There is no open "' + Case_DeedOfAssignment.TASK_LEGAL_AMEND + '" task on '
                    + 'this ticket. It may already have been confirmed - refresh the ticket to see where it has got to.';
            } else {
                view.hasStep = true;
            }
            return view;
        } catch (Exception e) {
            throw problem(plainly(e));
        }
    }

    /**
     * Files the generated deed, closes Legal's task and lets the lane email it. Callouts (the upload)
     * come first, before anything is written.
     */
    @AuraEnabled
    public static Id confirm(String recordId, String dgpId, String remarks) {
        Id caseId = resolveCaseId(recordId);
        Task step = openStep(caseId);
        if (step == null) {
            throw problem('There is no open "' + Case_DeedOfAssignment.TASK_LEGAL_AMEND + '" task on this '
                + 'ticket. It may already have been confirmed - refresh the ticket.');
        }
        Case ticket = ticket(caseId);
        if (String.isBlank(ticket.ContactEmail) && String.isBlank(ticket.New_Buyer_Email__c)) {
            throw problem('The ticket has no email address to send the deed to. Add the customer\'s email '
                + 'to the ticket first.');
        }
        CaseClmDocuments.Filing filing;
        try {
            filing = CaseClmDocuments.prepare(caseId, dgpId, CaseClmDocuments.FOLDER_DOA);
        } catch (Exception e) {
            throw problem(plainly(e));
        }

        Savepoint before = Database.setSavepoint();
        try {
            CaseClmDocuments.commitFiling(filing);
            step.Status = 'Completed';
            if (String.isNotBlank(remarks)) {
                step.Description = (String.isBlank(step.Description) ? '' : step.Description)
                    + '\n\n--- Confirmed ' + Date.today().format() + ' by ' + UserInfo.getName() + ' ---\n'
                    + remarks.trim();
            }
            Database.update(step, AccessLevel.SYSTEM_MODE);
            CaseClmDocuments.failIfRefused(caseId);
            CaseClmDocuments.discardGenerated(caseId, dgpId);
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    // ------------------------------------------------------------------------------------------
    private static Task openStep(Id caseId) {
        List<Task> open = [
            SELECT Id, Status, Description FROM Task
            WHERE WhatId = :caseId AND Subject = :Case_DeedOfAssignment.TASK_LEGAL_AMEND AND IsClosed = false
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 1
        ];
        return open.isEmpty() ? null : open[0];
    }

    private static Case ticket(Id caseId) {
        List<Case> found = [
            SELECT Id, CaseNumber, Type, ContactEmail, New_Buyer_Email__c, New_Buyer_Name__c,
                   Amount_Settlement_Type__c, Opportunity__r.Account.Name,
                   Opportunity__r.Unit__r.Unit_Name_Code__c, Opportunity__r.Project__r.Name
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        if (found.isEmpty()) {
            throw problem('That ticket could not be found.');
        }
        return found[0];
    }

    private static Id resolveCaseId(String recordId) {
        if (String.isBlank(recordId)) {
            throw problem('Open this from the ticket.');
        }
        Id given = Id.valueOf(recordId);
        if (given.getSObjectType() == Case.SObjectType) {
            return given;
        }
        if (given.getSObjectType() == Task.SObjectType) {
            List<Task> tasks = [SELECT WhatId FROM Task WHERE Id = :given WITH SYSTEM_MODE LIMIT 1];
            if (!tasks.isEmpty() && tasks[0].WhatId != null && tasks[0].WhatId.getSObjectType() == Case.SObjectType) {
                return tasks[0].WhatId;
            }
        }
        throw problem('Open this from the ticket.');
    }

    private static String plainly(Exception thrown) {
        String message = thrown.getMessage();
        if (String.isBlank(message)) {
            return 'That could not be done.';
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
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}