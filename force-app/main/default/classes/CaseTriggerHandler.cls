public with sharing class CaseTriggerHandler {
    public static void handleAfterInsert(List<Case> newCases) {
        try {
            List<Id> folderCaseIds = new List<Id>();
            for (Case c : newCases) {
                if (c.Opportunity__c != null) { folderCaseIds.add(c.Id); }
            }
            if (!folderCaseIds.isEmpty() && !System.isQueueable()) {
                System.enqueueJob(new CreateSharePointFoldersQueueable(folderCaseIds));
            }
        } catch (Exception e) {
            System.debug('Error in Case afterInsert: ' + e.getMessage() + ' at line: ' + e.getLineNumber());
        }
    }
}