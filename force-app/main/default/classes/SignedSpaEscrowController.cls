/**
 * SPA Signing & Upload (SW 28): records the SPA Signed Date and completes the booking's open
 * "SPA Signing & Upload" task in the same save. Completing the task is what moves the booking to
 * Tranche Payment and ticks SPA Signed (OpportunitySalesFlow), so the screen never reports success
 * while the step stays open. The SPA is the only agreement signed: there is no separate escrow
 * document or date, with or without an escrow account. The task's gates (OpportunitySalesFlow.whatIsStillMissing) decide, and if they refuse,
 * nothing is saved.
 */
public with sharing class SignedSpaEscrowController {

    public class SigningContext {
        @AuraEnabled public Date spaSignedDate;
        @AuraEnabled public Boolean hasOpenTask;
        /** The booking's Property Documents, where the signed SPA is uploaded; blank until SharePoint has the folder. */
        @AuraEnabled public Id folderId;
        /** The name the file is given, and the signed SPA already there. */
        @AuraEnabled public String fileName;
        @AuraEnabled public String signedFile;
    }

    @AuraEnabled
    public static SigningContext getSigningContext(Id opportunityId) {
        if (opportunityId == null) {
            throw new AuraHandledException('Opportunity Id is required.');
        }
        Opportunity opp = [
            SELECT Id, SPA_Signed_Date__c FROM Opportunity WHERE Id = :opportunityId LIMIT 1
        ];
        SigningContext ctx = new SigningContext();
        ctx.spaSignedDate = opp.SPA_Signed_Date__c;
        ctx.hasOpenTask = !openSigningTasks(opportunityId).isEmpty();
        ctx.fileName = OpportunitySalesFlow.SIGNED_SPA_NAME;
        ctx.signedFile = OpportunitySalesFlow.signedSpaFiles(new Set<Id>{ opportunityId }).get(opportunityId);
        List<Document__c> folders = [
            SELECT Id FROM Document__c
            WHERE Opportunity__c = :opportunityId AND Name = :OpportunitySalesFlow.SIGNED_SPA_FOLDER AND Document_Id__c != null
            WITH SYSTEM_MODE ORDER BY CreatedDate LIMIT 1
        ];
        ctx.folderId = folders.isEmpty() ? null : folders[0].Id;
        return ctx;
    }

    @AuraEnabled
    public static void updateSignedDates(Id opportunityId, Date spaSignedDate) {
        if (opportunityId == null) {
            throw new AuraHandledException('Opportunity Id is required.');
        }
        if (spaSignedDate == null) {
            throw new AuraHandledException('SPA Signed Date is required.');
        }

        Savepoint beforeSave = Database.setSavepoint();
        try {
            Opportunity opp = [SELECT Id, SPA_Signed_Date__c FROM Opportunity WHERE Id = :opportunityId LIMIT 1];
            opp.SPA_Signed_Date__c = spaSignedDate;
            update opp;

            List<Task> tasks = openSigningTasks(opportunityId);
            for (Task t : tasks) {
                t.Status = 'Completed';
            }
            update tasks;
        } catch (DmlException e) {
            Database.rollback(beforeSave);
            throw new AuraHandledException(e.getDmlMessage(0));
        } catch (Exception e) {
            Database.rollback(beforeSave);
            throw new AuraHandledException(e.getMessage());
        }
    }

    private static List<Task> openSigningTasks(Id opportunityId) {
        return [
            SELECT Id, Status FROM Task
            WHERE WhatId = :opportunityId AND Subject = :OpportunitySalesFlow.TASK_SIGN_UPLOAD AND Status != 'Completed'
        ];
    }
}