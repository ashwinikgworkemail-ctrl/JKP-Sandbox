public without sharing class BatchToAutoCheckOutUsers implements Database.Batchable<SObject> {
    public BatchToAutoCheckOutUsers() {}

    public Database.QueryLocator start(Database.BatchableContext bc) {
        String query = 'SELECT Id, Checkin_Datetime__c, Checkout_Datetime__c,Member__c FROM User_Tracking__c ' +
                       'WHERE Checkin_Datetime__c != NULL AND Checkout_Datetime__c = NULL ' +
                       'AND CreatedDate = TODAY';
        return Database.getQueryLocator(query);
    }

    public void execute(Database.BatchableContext bc, List<User_Tracking__c> scope) {
        List<User_Tracking__c> userTrackingToUpdate = new List<User_Tracking__c>();
        List<Assignment_Group_Member__c> assignmentGroupMembersToUpdate = new List<Assignment_Group_Member__c>();
        set<Id> allUserIds = new set<Id>();
        
        
        for(User_Tracking__c record : scope){
            allUserIds.add(record.Member__c);
        }
        
        List<Assignment_Group_Member__c> allAssignmentGroupMembers = [select id,Group_Member__c from Assignment_Group_Member__c where Group_Member__c In:allUserIds];

        for (User_Tracking__c record : scope) {
            for(Assignment_Group_Member__c agm : allAssignmentGroupMembers){
                if(record.Member__c  == agm.Group_Member__c ){
                    
                    agm.Out_Of_Office__c = true;
                    agm.BreakTime_Started__c = false;
                    assignmentGroupMembersToUpdate.add(agm);
                }
            }
            record.Checkout_Datetime__c = System.now();
            userTrackingToUpdate.add(record);
        }

        if (!userTrackingToUpdate.isEmpty()) {
            update userTrackingToUpdate;
        }
        if (!assignmentGroupMembersToUpdate.isEmpty()) {
             Database.update(assignmentGroupMembersToUpdate, AccessLevel.SYSTEM_MODE );
        }
    }

    public void finish(Database.BatchableContext bc) {
        System.debug('Auto Check-Out Batch completed.');
    }
}