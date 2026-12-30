public with sharing class LeadTriggerHandler {
    private static final String REMARKETING_QUEUE_NAME = 'Re-Marketing Queue';
    private static final String SSM_ROLE_NAME          = 'Senior Manager Sales';

    public static void beforeInsertUpdate(List<Lead> newLeads, Map<Id, Lead> oldMap,Boolean isInsert, Boolean isUpdate) {
		if(newLeads.isEmpty()) {
			System.debug('Lead List is Empty!');
			return;
		}
        LeadLogicController.calculateBudgetAlignment(newLeads, isInsert);
        // Website, Facebook and LinkedIn leads (and leads ticked Assign via Queue) wait in the Lead Assignment Queue
        LeadLogicController.routeToAssignmentQueue(newLeads, oldMap, isInsert);
		List<Lead> leadsToScore = new List<Lead>();
        List<Lead> phoneLeads = new List<Lead>();
		for(Lead ld : newLeads) {
        if (isInsert) {
            leadsToScore.add(ld);
            phoneLeads.add(ld);
            // A channel partner's lead belongs to the CP, not to a pre-sales member: it only moves to Assigned
            // (LeadLogicController.prepareChannelPartnerLeads)
            if(ld.OwnerId != null && String.valueOf(ld.OwnerId).startsWith('005') && !LeadLogicController.isChannelPartnerLead(ld)){
                ld.Is_User_Assigned__c = true;
                ld.Pre_Sales_Team_Member__c = ld.OwnerId;
                ld.Lead_Assigned_Date_Time__c = Datetime.now();
                if(ld.Status == 'New'){
                    ld.Status = 'Assigned';
                }

            }
            continue;
        }
        Lead oldLead = oldMap.get(ld.Id);
			// if(
			// 	(ld.Lead_Sub_Source__c == 'Website Forms') && 
			// 	(ld.LeadSource != 'Digital') && 
			// 	(
			// 		!oldMap.containsKey(ld.Id) || 
			// 		(
			// 			ld.Designation__c != oldLead.Designation__c || 
			// 			ld.Purchase_Type__c != oldLead.Purchase_Type__c || 
			// 			ld.Time_to_Purchase__c != oldLead.Time_to_Purchase__c || 
			// 			ld.Budget_Aligned__c != oldLead.Budget_Aligned__c
			// 		)
			// 	)
			// ) {
			// 	leadsToScore.add(ld);
			// }
            if (ld.Phone != oldLead.Phone||  ld.CountryCode != oldLead.CountryCode) {
                phoneLeads.add(ld);
            }
            if(ld.OwnerId != null && String.valueOf(ld.OwnerId).startsWith('005') && (ld.OwnerId != oldLead.OwnerId) && (oldLead.Status == 'New')){
                ld.Is_User_Assigned__c = true;
                ld.Pre_Sales_Team_Member__c = ld.OwnerId;
                ld.Lead_Assigned_Date_Time__c = Datetime.now();
                if(ld.Status == 'New'){
                    ld.Status = 'Assigned';
                }
            }
        }

        if (!leadsToScore.isEmpty()) {
            LeadLogicController.calculateLeadScore(leadsToScore);
        }
        if (!phoneLeads.isEmpty()) {
            // A Mobile Number that is not a phone number is refused, not cut down to its digits
            phoneLeads = LeadLogicController.refuseInvalidPhones(phoneLeads);
            LeadLogicController.normalizePhone(phoneLeads);
            LeadLogicController.updatePhoneWithDialCode(phoneLeads,isUpdate ? oldMap : null);
        }
        if (isInsert) {
            // Channel partner leads follow their own rules (LeadLogicController, CHANNEL PARTNER LEADS); the
            // duplicate check below is for the other leads
            LeadLogicController.prepareChannelPartnerLeads(newLeads);
            // A lead saved for a channel partner starts its Lead Freezing Window
            PartnerLeadFreeze.beforeInsert(newLeads);
            List<Lead> otherLeads = new List<Lead>();
            for (Lead ld : newLeads) {
                if (!LeadLogicController.isChannelPartnerLead(ld)) {
                    otherLeads.add(ld);
                }
            }
            LeadLogicController.checkDuplicateLead(otherLeads);
        }
        if (isUpdate) {
            // A CP lead approved after another CP won its customer is lost, not Assigned; a lost lead stays closed
            LeadLogicController.settleApprovedChannelPartnerLeads(newLeads, oldMap);
            LeadLogicController.keepLostLeadsClosed(newLeads, oldMap);
            // A channel partner lead that reached the hand-over stage (Visited) goes to the JKP CP team
            PartnerLeadHandover.beforeUpdate(newLeads, oldMap);
            // A lost lead's owner is frozen; a lead approved for, or given to, a channel partner starts its freezing window
            PartnerLeadFreeze.beforeUpdate(newLeads, oldMap);
        }
    }
    public static void afterInsertUpdate(List<Lead> newLeads, Map<Id, Lead> oldMap,Boolean isInsert, Boolean isUpdate) {
        if(newLeads.isEmpty()) {
            System.debug('Lead List is Empty!');
            return;
        }
        // Channel partner leads held for approval are submitted; a lead that cannot be submitted is not saved
        if (isInsert) {
            LeadLogicController.submitChannelPartnerApprovals(newLeads);
        }
        List<Lead> savedLeads = new List<Lead>();
        for (Lead lead : newLeads) {
            if (!lead.hasErrors()) {
                savedLeads.add(lead);
            }
        }
        // A converted lead settles its customer for the channel partners; a CP lead approved as lost is closed
        if (isUpdate) {
            // The opportunity gets the lead's email and phone, the account its email; the custom fields (project,
            // lead type, customer type, referred by) come from the standard lead field mapping
            LeadLogicController.copyLeadFieldsToOpportunity(savedLeads, oldMap);
            LeadLogicController.stampSalesMemberOnOpportunity(savedLeads, oldMap);
            LeadLogicController.applyConversionRule(savedLeads, oldMap);
            LeadLogicController.closeConvertedLeadTasks(savedLeads, oldMap);
            LeadLogicController.closeLeadsLostOnApproval(savedLeads, oldMap);
            // The agent who submitted a lead Direct Sales already had is told the approval's decision in the portal bell
            LeadLogicController.notifyChannelPartnerLeadDecisions(savedLeads, oldMap);
            // An approved CP lead takes the customer over: the Direct Sales lead behind it is closed
            LeadLogicController.closeDirectLeadsOnApproval(savedLeads, oldMap);
            // The JKP CP team is told about the leads handed over; converted leads' documents follow the customer
            PartnerLeadHandover.afterUpdate(savedLeads, oldMap);
            createRemarketingTasks(savedLeads, oldMap);
        }
        List<Lead> leadsToSendmail  = new List<Lead>();
        List<Task> tasksToCreate = new List<Task>();
        // Which owners of leads just Qualified are partner users, in one query (no Qualified task for their leads)
        if (isUpdate) {
            Set<Id> qualifiedOwners = new Set<Id>();
            for (Lead lead : savedLeads) {
                Lead oldLead = oldMap.get(lead.Id);
                if (oldLead != null && lead.Status == 'Qualified' && oldLead.Status != 'Qualified') {
                    qualifiedOwners.add(lead.OwnerId);
                }
            }
            partnerWebPortalLeadEditController.loadOwners(qualifiedOwners);
        }
        for(Lead lead : savedLeads){
            if(isInsert){
                if(lead.OwnerId !=null && String.valueOf(lead.OwnerId).startsWith('005') && !LeadLogicController.isChannelPartnerLead(lead)){
                    leadsToSendmail.add(lead);
                }
            }else if(isUpdate){
                Lead oldLead = oldMap.get(lead.Id);
                if(oldLead != null && (lead.OwnerId != oldLead.OwnerId) && String.valueOf(lead.OwnerId).startsWith('005')){
                    leadsToSendmail.add(lead);
                }
            }
             // Create Task when Lead Status changes to Qualified; not for a lead a channel partner works on the portal (a
             // partner user owns it): the partner requests the site visit there, and the task would go to a partner user
            if (isUpdate) {
                Lead oldLead = oldMap.get(lead.Id);
                if (oldLead != null && lead.Status == 'Qualified' && oldLead.Status != 'Qualified'
                        && !partnerWebPortalLeadEditController.isPartnerUser(lead.OwnerId)) {
                    tasksToCreate.add(new Task(
                        Subject = 'Schedule a visit',
                        WhoId = lead.Id,
                        OwnerId = lead.OwnerId,
                        Status = 'Not Started',
                        Priority = 'Normal'
                    ));
                }
            }
    
        }
        if(!leadsToSendmail.isEmpty()){
            LeadLogicController.sendEmailToLeadOwnerOnAssignment(leadsToSendmail);
        }
        if (!tasksToCreate.isEmpty()) {
            Database.insert(tasksToCreate, AccessLevel.SYSTEM_MODE);
        }
        // A new channel partner lead has no pre-sales assignment to record
        List<Lead> historyLeads = new List<Lead>();
        for (Lead lead : savedLeads) {
            if (!isInsert || !LeadLogicController.isChannelPartnerLead(lead)) {
                historyLeads.add(lead);
            }
        }
        LeadLogicController.createLeadHistory(historyLeads,oldMap, isInsert);
    }

     private static final Map<String, String> REMARKETING_SUBJECTS = new Map<String, String>{
        'Price'    => 'Assign alternate Project for Price Constraints',
        'Location' => 'Assign alternate Project for Location Constraints'
    };

    private static void createRemarketingTasks(List<Lead> newLeads, Map<Id, Lead> oldMap) {
        List<Group> queues = [SELECT Id FROM Group WHERE Type = 'Queue' AND Name = :REMARKETING_QUEUE_NAME LIMIT 1 ];
        if (queues.isEmpty()) {
            return;
        }
        Id queueId = queues[0].Id;

        List<Lead> leadIds = new List<Lead>();
        for (Lead ld : newLeads) {
            Lead oldLead = oldMap.get(ld.Id);
            if (oldLead != null && ld.OwnerId != oldLead.OwnerId && ld.OwnerId == queueId && REMARKETING_SUBJECTS.containsKey(ld.Loss_Reason__c)) {
                leadIds.add(ld);
            }
        }
        if (leadIds.isEmpty()) {
            return;
        }

        List<User> ssmUsers = [SELECT Id FROM User WHERE IsActive = true AND UserRole.Name = :SSM_ROLE_NAME ORDER BY CreatedDate LIMIT 1 ];
        if (ssmUsers.isEmpty()) {
            System.debug(LoggingLevel.WARN, 'No active user found with role ' + SSM_ROLE_NAME);
            return;
        }

        List<Task> tasks = new List<Task>();
        for (Lead ld : leadIds) {
            tasks.add(new Task(
                Subject      = REMARKETING_SUBJECTS.get(ld.Loss_Reason__c),
                WhoId        = ld.Id,
                OwnerId      = ssmUsers[0].Id,
                Status       = 'Not Started',
                Priority     = 'Normal',
                ActivityDate = Date.today().addDays(2)
            ));
        }
        Database.insert(tasks, AccessLevel.SYSTEM_MODE);
    }
}