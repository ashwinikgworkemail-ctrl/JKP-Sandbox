public class TaskTriggerHandler {

    // The SPA Signing & Upload -> Tranche Payment move now lives in OpportunitySalesFlow, with
    // the rest of the Opportunity sales lane.

    /**
     * QC 12: once Finance completes Payment Clearance, a "Sales Deed & Registration" task reminds Customer
     * Service. Nothing is generated or signed in Salesforce: CS does the work outside and completes the task by
     * hand, which moves the booking on to DLP-Active (Case_DlpIssue). It goes to the booking's CS member, or to
     * a Customer Service user where the booking has none.
     */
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
                SELECT Id, Name, OwnerId, CS_Member__c, CS_Member__r.IsActive
                FROM Opportunity
                WHERE Id IN :opportunityIds
                WITH SYSTEM_MODE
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
        Id anyCsUser;
        for (Opportunity opp : oppMap.values()) {
            if (existingOpportunityIds.contains(opp.Id)) {
                continue;
            }

            Id owner = opp.CS_Member__r?.IsActive == true ? opp.CS_Member__c : null;
            if (owner == null) {
                if (anyCsUser == null) {
                    anyCsUser = OpportunitySalesFlow.userForRoles(OpportunitySalesFlow.ROLE_CS);
                }
                owner = anyCsUser != null ? anyCsUser : opp.OwnerId;
            }

            Task newTask = new Task();

            newTask.OwnerId = owner;
            newTask.Subject = 'Sales Deed & Registration';
            newTask.WhatId = opp.Id;
            newTask.Status = 'Not Started';
            newTask.Priority = 'Normal';

            newTask.Description = 'Payment Clearance is completed for ' + opp.Name + '. Please:\n' +
                '1. Verify the draft Sale Deed with the customer\n' +
                '2. Complete the government registration\n' +
                '3. Hand over the keys, manual and legal documents\n' +
                'This is done outside Salesforce. Mark this task Completed when all three are done.';

            newTask.ActivityDate = Date.today().addDays(2);
            tasksToInsert.add(newTask);
        }

        if (!tasksToInsert.isEmpty()) {
            insert tasksToInsert;
        }
    }
}