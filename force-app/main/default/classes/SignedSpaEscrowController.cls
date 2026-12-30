/**
 * SPA Signing & Upload (SW 28): records the signed dates and completes the booking's open
 * "SPA Signing & Upload" task in the same save. Completing the task is what moves the booking to
 * Tranche Payment and ticks SPA Signed (OpportunitySalesFlow), so the screen never reports success
 * while the step stays open. The Escrow Signed Date applies only to a booking with an active escrow
 * account; the task's gates (OpportunitySalesFlow.whatIsStillMissing) decide, and if they refuse,
 * nothing is saved.
 */
public with sharing class SignedSpaEscrowController {

    public class SigningContext {
        @AuraEnabled public Boolean withEscrow;
        @AuraEnabled public Date spaSignedDate;
        @AuraEnabled public Date escrowSignedDate;
        @AuraEnabled public Boolean hasOpenTask;
    }

    @AuraEnabled
    public static SigningContext getSigningContext(Id opportunityId) {
        if (opportunityId == null) {
            throw new AuraHandledException('Opportunity Id is required.');
        }
        Opportunity opp = [
            SELECT Id, SPA_Signed_Date__c, Escrow_Signed_Date__c FROM Opportunity WHERE Id = :opportunityId LIMIT 1
        ];
        SigningContext ctx = new SigningContext();
        ctx.withEscrow = OpportunitySalesFlow.oppsWithActiveEscrow(new Set<Id>{ opportunityId }).contains(opportunityId);
        ctx.spaSignedDate = opp.SPA_Signed_Date__c;
        ctx.escrowSignedDate = opp.Escrow_Signed_Date__c;
        ctx.hasOpenTask = !openSigningTasks(opportunityId).isEmpty();
        return ctx;
    }

    @AuraEnabled
    public static void updateSignedDates(Id opportunityId, Date spaSignedDate, Date escrowSignedDate) {
        if (opportunityId == null) {
            throw new AuraHandledException('Opportunity Id is required.');
        }
        if (spaSignedDate == null) {
            throw new AuraHandledException('SPA Signed Date is required.');
        }
        Boolean withEscrow = OpportunitySalesFlow.oppsWithActiveEscrow(new Set<Id>{ opportunityId }).contains(opportunityId);
        if (withEscrow && escrowSignedDate == null) {
            throw new AuraHandledException('Escrow Signed Date is required: this booking has an escrow account.');
        }

        Savepoint beforeSave = Database.setSavepoint();
        try {
            Opportunity opp = [SELECT Id, SPA_Signed_Date__c, Escrow_Signed_Date__c FROM Opportunity WHERE Id = :opportunityId LIMIT 1];
            opp.SPA_Signed_Date__c = spaSignedDate;
            opp.Escrow_Signed_Date__c = withEscrow ? escrowSignedDate : null;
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