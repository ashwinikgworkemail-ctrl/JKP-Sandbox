/**
 * @description The daily deposit check (BRD SW 12.4, SW 13). Bookings at 'Offer Letter and Deposit
 *              Collection' whose Deposit Due Date has passed without the deposit paid in full get a
 *              'Deposit Amount Overdue' task for the Sales Advisor, who is notified.
 *
 *              The due date is stamped on the booking when the offer letter issues (issue date plus
 *              the project window) and moves 7 days with each approved extension, so the overdue
 *              task re-arms on the new date. Whether a task is due, and the task itself, are decided
 *              by OpportunityDepositStage.raiseOverdue and OpportunitySalesFlow.raise: no duplicate
 *              while one is open, none while an extension is being decided.
 *
 *              Schedule it once a day, for example:
 *              System.schedule('Deposit overdue check', '0 0 6 * * ?', new BatchForDepositCollectionReminder());
 */
global with sharing class BatchForDepositCollectionReminder implements Database.Batchable<sObject>, Schedulable {
    private String query;

    global BatchForDepositCollectionReminder() {
    }

    global BatchForDepositCollectionReminder(String customQuery) {
        this.query = customQuery;
    }

    global Database.QueryLocator start(Database.BatchableContext BC) {
        if (String.isNotBlank(this.query)) {
            return Database.getQueryLocator(this.query);
        }
        return Database.getQueryLocator([
            SELECT Id
            FROM Opportunity
            WHERE StageName = 'Offer Letter and Deposit Collection'
            AND Deposit_Due_Date__c < TODAY
        ]);
    }

    global void execute(Database.BatchableContext BC, List<Opportunity> scope) {
        if (scope == null || scope.isEmpty()) {
            return;
        }
        OpportunityDepositStage.raiseOverdue(new Map<Id, Opportunity>(scope).keySet());
    }

    global void finish(Database.BatchableContext BC) {
    }

    global void execute(SchedulableContext SC) {
        Database.executeBatch(new BatchForDepositCollectionReminder(), 200);
    }
}