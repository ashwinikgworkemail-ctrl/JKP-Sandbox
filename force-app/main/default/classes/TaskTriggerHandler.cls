public class TaskTriggerHandler {

    // The SPA Signing & Upload -> Tranche Payment move now lives in OpportunitySalesFlow, with
    // the rest of the Opportunity sales lane.

     public static void handleAfterUpdate( List<Task> newRecords,Map<Id, Task> oldMap ) {
        Set<Id> opportunityIds = new Set<Id>();
        for (Task t : newRecords) {
            Task oldTask = oldMap.get(t.Id);
            if ( t.Subject == 'Payment Clearance' &&  t.IsClosed && !oldTask.IsClosed &&  t.WhatId != null) {
                opportunityIds.add(t.WhatId);
            }
        }
        if (opportunityIds.isEmpty()) {
            return;
        }
        Map<Id, Opportunity> oppMap =
            new Map<Id, Opportunity>([
                SELECT Id, Name, CS_Member__c
                FROM Opportunity
                WHERE Id IN :opportunityIds
                AND CS_Member__c != null
            ]);

        if (oppMap.isEmpty()) {
            return;
        }

        Set<Id> existingOpportunityIds = new Set<Id>();
        for (Task existingTask : [
            SELECT Id, WhatId
            FROM Task
            WHERE Subject = 'Sales Deed & Registration'
            AND WhatId IN :oppMap.keySet()
        ]) {
            existingOpportunityIds.add(existingTask.WhatId);
        }

        List<Task> tasksToInsert = new List<Task>();
        for (Opportunity opp : oppMap.values()) {
            if (existingOpportunityIds.contains(opp.Id)) {
                continue;
            }

            Task newTask = new Task();

            newTask.OwnerId = opp.CS_Member__c;
            newTask.Subject = 'Sales Deed & Registration';
            newTask.WhatId = opp.Id;
            newTask.Status = 'Not Started';
            newTask.Priority = 'Normal';

            newTask.Description = 'Sales Deed & Registration activity is required ' +
                'for Opportunity: ' + opp.Name +
                '. This task was automatically created after ' +
                'Payment Clearance was completed.';

            newTask.ActivityDate = Date.today().addDays(2);
            tasksToInsert.add(newTask);
        }

        if (!tasksToInsert.isEmpty()) {
            insert tasksToInsert;
        }
    }
}