/* Author      : Nazir_Patel
   Description : Handles cascading re-assignment from Opportunity to related Cases & Tasks.
                 When Opportunity.CS_Member__c is changed, updates:
                 1. All open Case.OwnerId to the new CS Member (clean DML without read-only fields).
                 2. All open Tasks on those Cases to the new CS Member.
*/
public without sharing class Opportunity_Handler {

    public static void handleAfterUpdate(List<Opportunity> newOpps, Map<Id, Opportunity> oldOppMap) {
        
        Map<Id, Id> oppToNewCsMemberMap = new Map<Id, Id>();

        for (Opportunity opp : newOpps) {
            Opportunity oldOpp = (oldOppMap != null) ? oldOppMap.get(opp.Id) : null;
            
            // Check if CS_Member__c was newly populated or changed
            Boolean isCsMemberChanged = (opp.CS_Member__c != null && 
                                        (oldOpp == null || opp.CS_Member__c != oldOpp.CS_Member__c));
            
            if (isCsMemberChanged) {
                oppToNewCsMemberMap.put(opp.Id, opp.CS_Member__c);
            }
        }

        if (oppToNewCsMemberMap.isEmpty()) {
            return;
        }

        System.debug(' Opportunity_Handler: Processing ' + oppToNewCsMemberMap.size() + ' Opportunity(s) with changed CS Member.');

        // --------------------------------------------------------------------
        // 1. QUERY OPEN CASES
        // --------------------------------------------------------------------
        List<Case> casesToUpdate = new List<Case>();
        Map<Id, Id> caseIdToNewOwnerMap = new Map<Id, Id>();

        for (Case c : [
            SELECT Id, OwnerId, Opportunity__c 
            FROM Case 
            WHERE Opportunity__c IN :oppToNewCsMemberMap.keySet() 
              AND Status != 'Closed'
        ]) {
            Id newOwnerId = oppToNewCsMemberMap.get(c.Opportunity__c);
            caseIdToNewOwnerMap.put(c.Id, newOwnerId);

            if (c.OwnerId != newOwnerId) {
                // IMPORTANT: Create clean record with ONLY Id and OwnerId
                // to prevent "fields being inaccessible: IsClosed" errors
                Case cleanCase = new Case(
                    Id      = c.Id,
                    OwnerId = newOwnerId
                );
                casesToUpdate.add(cleanCase);
            }
        }

        // --------------------------------------------------------------------
        // 2. UPDATE CASES (BYPASSING CASE ASSIGNMENT RULES)
        // --------------------------------------------------------------------
        if (!casesToUpdate.isEmpty()) {
            Database.DMLOptions dmo = new Database.DMLOptions();
            dmo.assignmentRuleHeader.useDefaultRule = false;

            for (Case c : casesToUpdate) {
                c.setOptions(dmo);
            }

            Database.SaveResult[] caseResults = Database.update(casesToUpdate, false);
            for (Integer i = 0; i < caseResults.size(); i++) {
                if (caseResults[i].isSuccess()) {
                    System.debug(' Case ' + casesToUpdate[i].Id + ' Owner successfully updated to: ' + casesToUpdate[i].OwnerId);
                } else {
                    for (Database.Error err : caseResults[i].getErrors()) {
                        System.debug(' Case ' + casesToUpdate[i].Id + ' FAILED: ' + err.getStatusCode() + ' - ' + err.getMessage());
                    }
                }
            }
        } else {
            System.debug('ℹ️ All open Cases already match the new CS Member.');
        }

        // --------------------------------------------------------------------
        // 3. REASSIGN OPEN TASKS ON THESE CASES
        // --------------------------------------------------------------------
        if (!caseIdToNewOwnerMap.isEmpty()) {
            List<Task> tasksToUpdate = new List<Task>();

            for (Task t : [
                SELECT Id, OwnerId, WhatId 
                FROM Task 
                WHERE WhatId IN :caseIdToNewOwnerMap.keySet() 
                  AND Status != 'Completed' 
                  AND Status != 'Closed'
            ]) {
                Id newOwnerId = caseIdToNewOwnerMap.get(t.WhatId);

                if (newOwnerId != null && t.OwnerId != newOwnerId) {
                    // Clean Task object with ONLY Id and OwnerId
                    Task cleanTask = new Task(
                        Id      = t.Id,
                        OwnerId = newOwnerId
                    );
                    tasksToUpdate.add(cleanTask);
                }
            }

            if (!tasksToUpdate.isEmpty()) {
                Database.SaveResult[] taskResults = Database.update(tasksToUpdate, false);
                for (Integer i = 0; i < taskResults.size(); i++) {
                    if (taskResults[i].isSuccess()) {
                        System.debug(' Task ' + tasksToUpdate[i].Id + ' Owner successfully updated to: ' + tasksToUpdate[i].OwnerId);
                    } else {
                        for (Database.Error err : taskResults[i].getErrors()) {
                            System.debug(' Task ' + tasksToUpdate[i].Id + ' FAILED: ' + err.getMessage());
                        }
                    }
                }
            }
        }
    }
}