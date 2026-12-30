global class BatchForLeadSiteVisit implements Database.Batchable<SObject> {

    global Database.QueryLocator start(Database.BatchableContext bc) {

        Integer freezingDays = Integer.valueOf(Label.Freezing_Window);
        Datetime cutoffDate = System.now().addDays(-freezingDays);

        return Database.getQueryLocator([
            SELECT Id, OwnerId, Lead_Assigned_Date_Time__c
            FROM Lead
            WHERE Lead_Assigned_Date_Time__c <= :cutoffDate
            AND IsConverted = false
            AND LeadSource != 'Channel Partner'
        ]);
    }

    global void execute(Database.BatchableContext bc, List<Lead> scope) {
        Set<Id> leadIds = new Set<Id>();
        for (Lead l : scope) {
            leadIds.add(l.Id);
        }
        Set<Id> visitedLeadIds = new Set<Id>();
        for (Visit__c visit : [ SELECT Lead__c FROM Visit__c WHERE Lead__c IN :leadIds]) {
            visitedLeadIds.add(visit.Lead__c);
        }

        Group marketingQueue = [SELECT Id, Name FROM Group
                WHERE Type = 'Queue' AND Name = 'Re-Marketing Queue'
                AND Id IN (SELECT QueueId FROM QueueSobject WHERE SobjectType = 'Lead' ) LIMIT 1];

        List<Lead> leadsToUpdate = new List<Lead>();

        for (Lead l : scope) {
            if (!visitedLeadIds.contains(l.Id)) {
                l.OwnerId = marketingQueue.Id;
                leadsToUpdate.add(l);
            }
        }

        if (!leadsToUpdate.isEmpty()) {
            update leadsToUpdate;
        }
    }

    global void finish(Database.BatchableContext bc) {
        System.debug('Lead Site Visit Batch Completed');
    }
}