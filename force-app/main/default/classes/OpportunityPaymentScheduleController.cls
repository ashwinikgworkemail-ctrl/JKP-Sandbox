public with sharing class OpportunityPaymentScheduleController {

    public class PaymentScheduleWrapper {
        @AuraEnabled public Id Id;
        @AuraEnabled public Id OpportunityId;
        @AuraEnabled public Id ProjectId;
        @AuraEnabled public Id UnitId;
        @AuraEnabled public Id PaymentScheduleMasterId;

        @AuraEnabled public String Name;
        @AuraEnabled public String customerName;
        @AuraEnabled public String ProjectName;
        @AuraEnabled public String UnitName;
        @AuraEnabled public String InstallmentSequence;
        @AuraEnabled public String PaymentScheduleMasterName;

        @AuraEnabled public Decimal CurrentAmount;
        @AuraEnabled public Decimal OutstandingAmount;
        @AuraEnabled public Decimal Interest;

        @AuraEnabled public Date PayDate;
        @AuraEnabled public Date CompletionDate;

        @AuraEnabled public Boolean isGenerateDisabled;
        @AuraEnabled public Boolean sendInterest;
        @AuraEnabled public Boolean sendInterestForFirstReminder;

        

    }

    public class ProjectOption {
        @AuraEnabled public String label;
        @AuraEnabled public String value;

        public ProjectOption(Id projectId, String projectName) {
            label = projectName;
            value = String.valueOf(projectId);
        }
    }
    @AuraEnabled(cacheable=true)
    public static List<ProjectOption> getProjects() {
        List<ProjectOption> options = new List<ProjectOption>();
        for (AggregateResult r : [
            SELECT Opportunity__r.Project__c projectId,
                Opportunity__r.Project__r.Name projectName
            FROM Payment_Schedule__c
            WHERE Demand_Letter_Sent__c = false
            AND Opportunity__r.Project__c != null
            GROUP BY Opportunity__r.Project__c, Opportunity__r.Project__r.Name
        ]) {
            options.add(new ProjectOption(
                (Id) r.get('projectId'), (String) r.get('projectName')));
        }
        return options;
    }

    @AuraEnabled(cacheable=true)
    public static List<ProjectOption> getPaymentScheduleMasters(Id projectId) {

        List<ProjectOption> options = new List<ProjectOption>();
        Map<Id, String> masterMap = new Map<Id, String>();

        List<AggregateResult> results = [
            SELECT
                Payment_Scheme_Installment__r.Payment_Schedule_Master__c masterId,
                Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Name masterName,
                Opportunity__r.Project__c projectId
            FROM Payment_Schedule__c
            WHERE Demand_Letter_Sent__c = false
            AND Payment_Scheme_Installment__c != null
            AND Payment_Scheme_Installment__r.Payment_Schedule_Master__c != null
            AND Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Completion_Date__c != null
            GROUP BY
                Payment_Scheme_Installment__r.Payment_Schedule_Master__c,
                Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Name,
                Opportunity__r.Project__c
        ];

        for (AggregateResult result : results) {

            Id currentProjectId = (Id) result.get('projectId');

            if (projectId != null && currentProjectId != projectId) {
                continue;
            }

            Id masterId = (Id) result.get('masterId');
            String masterName = (String) result.get('masterName');

            if (!masterMap.containsKey(masterId)) {
                masterMap.put(masterId, masterName);
            }
        }

        for (Id masterId : masterMap.keySet()) {
            options.add(new ProjectOption(masterId, masterMap.get(masterId)));
        }

        return options;
    }

    @AuraEnabled(cacheable=true)
    public static List<PaymentScheduleWrapper> getEligiblePaymentSchedules(Id opportunityId, Id projectId, Id paymentScheduleMasterId ) {

        Date todayDate = Date.today();

        List<Payment_Schedule__c> schedules = [
            SELECT Id,
                   Name,
                   Opportunity__c,
                   Opportunity__r.Name,Opportunity__r.Project__c, Opportunity__r.Unit__c,
                   Opportunity__r.Project__r.Name,
                   Opportunity__r.Unit__r.Unit_Name_Code__c,
                   Installment_Sequence__c,
                   Total_Due_Amount__c,
                   Pay_Date__c,
                   Payment_Scheme_Installment__c,Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Name,
                   Payment_Scheme_Installment__r.Payment_Schedule_Master__c,
                   Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Completion_Date__c,
                   Send_Interest__c
            FROM Payment_Schedule__c
            WHERE Demand_Letter_Sent__c = false
            AND Payment_Scheme_Installment__c != null AND Opportunity__r.StageName != 'Cancelled'
            AND Payment_Scheme_Installment__r.Payment_Schedule_Master__c != null
            AND Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Completion_Date__c <= :todayDate
            ORDER BY Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Completion_Date__c ASC
        ];
        List<Payment_Schedule__c> filteredSchedules = new List<Payment_Schedule__c>();
        for (Payment_Schedule__c ps : schedules) {
            if ( opportunityId != null && ps.Opportunity__c != opportunityId ) {
                continue;
            }
            if (projectId != null && ps.Opportunity__r.Project__c != projectId ) {
                continue;
            }
            if (paymentScheduleMasterId != null && ps.Payment_Scheme_Installment__r.Payment_Schedule_Master__c != paymentScheduleMasterId ) {
                continue;
            }
            filteredSchedules.add(ps);
        }
        schedules = filteredSchedules;
        Set<Id> opportunityIds = new Set<Id>();
        for (Payment_Schedule__c ps : schedules) {
            if (ps.Opportunity__c != null) {
                opportunityIds.add(ps.Opportunity__c);
            }
        }

        Map<Id, List<Payment_Schedule__c>> previousSchedulesMap = new Map<Id, List<Payment_Schedule__c>>();
        if (!opportunityIds.isEmpty()) {
            List<Payment_Schedule__c> previousSchedules = [
                SELECT Id,
                       Opportunity__c,
                       Installment_Sequence__c,
                       Total_Due_Amounts__c,
                       Total_Due_Amount__c,
                       Late_Interest_Amount__c
                FROM Payment_Schedule__c
                WHERE Opportunity__c IN :opportunityIds
                AND Installment_Sequence__c != null
            ];

            for (Payment_Schedule__c previousPS : previousSchedules) {

                if (!previousSchedulesMap.containsKey(previousPS.Opportunity__c)) {
                    previousSchedulesMap.put( previousPS.Opportunity__c,new List<Payment_Schedule__c>());
                }
                previousSchedulesMap.get(previousPS.Opportunity__c).add(previousPS);
            }
        }

        List<PaymentScheduleWrapper> response = new List<PaymentScheduleWrapper>();

        for (Payment_Schedule__c ps : schedules) {
            PaymentScheduleWrapper item = new PaymentScheduleWrapper();
            item.Id = ps.Id;
            item.OpportunityId = ps.Opportunity__c;
            item.Name = ps.Name;
            item.customerName = ps.Opportunity__r != null? ps.Opportunity__r.Name : '';
            item.ProjectId = ps.Opportunity__r.Project__c;
            item.ProjectName =ps.Opportunity__r != null && ps.Opportunity__r.Project__r != null ? ps.Opportunity__r.Project__r.Name : '';
            item.UnitId = ps.Opportunity__r.Unit__c;
            item.UnitName = ps.Opportunity__r != null && ps.Opportunity__r.Unit__r != null? ps.Opportunity__r.Unit__r.Unit_Name_Code__c : '';
            item.sendInterest = ps.Send_Interest__c == true;
            item.InstallmentSequence =  ps.Installment_Sequence__c == null ? '' : String.valueOf(ps.Installment_Sequence__c);
            item.CurrentAmount = ps.Total_Due_Amount__c;
            item.PayDate = ps.Pay_Date__c;
            item.CompletionDate = ps.Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Completion_Date__c;
            item.PaymentScheduleMasterId =ps.Payment_Scheme_Installment__r.Payment_Schedule_Master__c;
            item.PaymentScheduleMasterName =  ps.Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Name;

            Decimal totalOutstanding = 0;
            Decimal totalInterest = 0;
            if (ps.Opportunity__c != null && ps.Installment_Sequence__c != null &&  previousSchedulesMap.containsKey(ps.Opportunity__c) ) {
                for ( Payment_Schedule__c previousPS : previousSchedulesMap.get(ps.Opportunity__c)   ) {
                    if (previousPS.Installment_Sequence__c < ps.Installment_Sequence__c) {

                        if (previousPS.Total_Due_Amounts__c != null) {
                            totalOutstanding += previousPS.Total_Due_Amounts__c;
                        }
                        if (previousPS.Late_Interest_Amount__c != null && previousPS.Late_Interest_Amount__c != 0 && previousPS.Total_Due_Amount__c != null &&  previousPS.Total_Due_Amount__c != 0  ) {
                            totalInterest += previousPS.Late_Interest_Amount__c;
                        }
                    }
                }
            }

            item.OutstandingAmount = totalOutstanding;
            item.Interest = totalInterest;

            response.add(item);
        }
        return response;
    }

    @AuraEnabled
    public static void updateSendInterest( Map<String, Boolean> interestUpdates) {
        if (interestUpdates == null || interestUpdates.isEmpty()) {
            return;
        }
        Set<Id> scheduleIds = new Set<Id>();
        for (String scheduleId : interestUpdates.keySet()) {
            scheduleIds.add((Id) scheduleId);
        }
        List<Payment_Schedule__c> schedules = [ SELECT Id, Send_Interest__c FROM Payment_Schedule__c WHERE Id IN :scheduleIds ];
        for (Payment_Schedule__c ps : schedules) {
            ps.Send_Interest__c =interestUpdates.get(String.valueOf(ps.Id));
        }
        update schedules;
    }
    @AuraEnabled(cacheable=true)
    public static List<PaymentScheduleWrapper> getEligiblePaymentSchedulesForReminder(Id opportunityId, Id projectId, Id paymentScheduleMasterId ) {
        Date todayDate = Date.today();
        List<Payment_Schedule__c> schedules = [SELECT Id, Name, Total_Due_Amounts__c,Opportunity__c,Opportunity__r.Name,Opportunity__r.Project__c, Opportunity__r.Unit__c, Opportunity__r.Project__r.Name,
            Opportunity__r.Unit__r.Unit_Name_Code__c,Installment_Sequence__c, Total_Due_Amount__c, Pay_Date__c, Payment_Scheme_Installment__c,Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Name,
            Payment_Scheme_Installment__r.Payment_Schedule_Master__c, Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Completion_Date__c,Send_Interest_For_First_Reminder__c
            FROM Payment_Schedule__c WHERE Demand_Letter_Sent__c = True AND First_Reminder_Sent_Date__c = null
            AND Payment_Scheme_Installment__c != null AND Opportunity__r.StageName != 'Cancelled'
            AND Payment_Scheme_Installment__r.Payment_Schedule_Master__c != null
            ORDER BY Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Completion_Date__c ASC
        ];
        List<Payment_Schedule__c> filteredSchedules = new List<Payment_Schedule__c>();
        for (Payment_Schedule__c ps : schedules) {
            if ( opportunityId != null && ps.Opportunity__c != opportunityId ) {
                continue;
            }
            if (projectId != null && ps.Opportunity__r.Project__c != projectId ) {
                continue;
            }
            if (paymentScheduleMasterId != null && ps.Payment_Scheme_Installment__r.Payment_Schedule_Master__c != paymentScheduleMasterId ) {
                continue;
            }
            filteredSchedules.add(ps);
        }
        schedules = filteredSchedules;
        Set<Id> opportunityIds = new Set<Id>();
        for (Payment_Schedule__c ps : schedules) {
            if (ps.Opportunity__c != null) {
                opportunityIds.add(ps.Opportunity__c);
            }
        }

        Map<Id, List<Payment_Schedule__c>> previousSchedulesMap = new Map<Id, List<Payment_Schedule__c>>();
        if (!opportunityIds.isEmpty()) {
            List<Payment_Schedule__c> previousSchedules = [SELECT Id,Opportunity__c, Installment_Sequence__c,Total_Due_Amounts__c,Total_Due_Amount__c,Late_Interest_Amount__c
                FROM Payment_Schedule__c WHERE Opportunity__c IN :opportunityIds AND Installment_Sequence__c != null];
            for (Payment_Schedule__c previousPS : previousSchedules) {
                if (!previousSchedulesMap.containsKey(previousPS.Opportunity__c)) {
                    previousSchedulesMap.put( previousPS.Opportunity__c,new List<Payment_Schedule__c>());
                }
                previousSchedulesMap.get(previousPS.Opportunity__c).add(previousPS);
            }
        }
        List<PaymentScheduleWrapper> response = new List<PaymentScheduleWrapper>();
        for (Payment_Schedule__c ps : schedules) {
            PaymentScheduleWrapper item = new PaymentScheduleWrapper();
            item.Id = ps.Id;
            item.OpportunityId = ps.Opportunity__c;
            item.Name = ps.Name;
            item.customerName = ps.Opportunity__r != null? ps.Opportunity__r.Name : '';
            item.ProjectId = ps.Opportunity__r.Project__c;
            item.ProjectName =ps.Opportunity__r != null && ps.Opportunity__r.Project__r != null ? ps.Opportunity__r.Project__r.Name : '';
            item.UnitId = ps.Opportunity__r.Unit__c;
            item.UnitName = ps.Opportunity__r != null && ps.Opportunity__r.Unit__r != null? ps.Opportunity__r.Unit__r.Unit_Name_Code__c : '';
            item.sendInterestForFirstReminder = ps.Send_Interest_For_First_Reminder__c == true;
            item.InstallmentSequence =  ps.Installment_Sequence__c == null ? '' : String.valueOf(ps.Installment_Sequence__c);
            item.CurrentAmount = ps.Total_Due_Amount__c;
            item.PayDate = ps.Pay_Date__c;
            item.CompletionDate = ps.Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Completion_Date__c;
            item.PaymentScheduleMasterId =ps.Payment_Scheme_Installment__r.Payment_Schedule_Master__c;
            item.PaymentScheduleMasterName =  ps.Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Name;

            Decimal totalOutstanding = 0;
            Decimal totalInterest = 0;

            if (
                ps.Opportunity__c != null &&
                ps.Installment_Sequence__c != null &&
                previousSchedulesMap.containsKey(ps.Opportunity__c)
            ) {
                for (Payment_Schedule__c previousPS :
                    previousSchedulesMap.get(ps.Opportunity__c)) {

                    if (previousPS.Installment_Sequence__c <
                        ps.Installment_Sequence__c) {
                        if (previousPS.Total_Due_Amounts__c != null) {
                            totalOutstanding += previousPS.Total_Due_Amounts__c;
                        }
                        if ( previousPS.Late_Interest_Amount__c != null && previousPS.Late_Interest_Amount__c != 0 && previousPS.Total_Due_Amount__c != null && previousPS.Total_Due_Amount__c != 0) {
                            totalInterest += previousPS.Late_Interest_Amount__c;
                        }
                    }
                }
            }
            if (ps.Total_Due_Amounts__c != null) {
                totalOutstanding += ps.Total_Due_Amounts__c;
            }
            item.OutstandingAmount = totalOutstanding;
            item.Interest = totalInterest;

            response.add(item);
        }
        return response;
    }
    @AuraEnabled
    public static void updateSendInterestForFirstReminder( Map<String, Boolean> interestUpdates ) {
        if (interestUpdates == null || interestUpdates.isEmpty()) {
            return;
        }
        Set<Id> scheduleIds = new Set<Id>();
        for (String scheduleId : interestUpdates.keySet()) {
            scheduleIds.add((Id) scheduleId);
        }
        List<Payment_Schedule__c> schedules = [
            SELECT Id, Send_Interest_For_First_Reminder__c
            FROM Payment_Schedule__c
            WHERE Id IN :scheduleIds
        ];
        for (Payment_Schedule__c ps : schedules) {
            ps.Send_Interest_For_First_Reminder__c =
                interestUpdates.get(String.valueOf(ps.Id));
        }
        if (!schedules.isEmpty()) {
            update schedules;
        }
    }

    @AuraEnabled(cacheable=true)
    public static List<ProjectOption> getProjectsForReminder() {

        List<ProjectOption> options = new List<ProjectOption>();

        for (AggregateResult result : [
            SELECT
                Opportunity__r.Project__c projectId,
                Opportunity__r.Project__r.Name projectName
            FROM Payment_Schedule__c
            WHERE Demand_Letter_Sent__c = true
            AND First_Reminder_Sent_Date__c = null
            AND Payment_Scheme_Installment__c != null
            AND Opportunity__r.StageName != 'Cancelled'
            AND Payment_Scheme_Installment__r.Payment_Schedule_Master__c != null
            AND Opportunity__r.Project__c != null
            GROUP BY
                Opportunity__r.Project__c,
                Opportunity__r.Project__r.Name
        ]) {
            options.add(new ProjectOption(
                (Id) result.get('projectId'),
                (String) result.get('projectName')
            ));
        }

        return options;
    }


    @AuraEnabled(cacheable=true)
    public static List<ProjectOption> getPaymentScheduleMastersForReminder(
        Id projectId
    ) {

        List<ProjectOption> options = new List<ProjectOption>();

        Map<Id, String> masterMap = new Map<Id, String>();

        for (AggregateResult result : [
            SELECT
                Payment_Scheme_Installment__r.Payment_Schedule_Master__c masterId,
                Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Name masterName,
                Opportunity__r.Project__c projectId
            FROM Payment_Schedule__c
            WHERE Demand_Letter_Sent__c = true
            AND First_Reminder_Sent_Date__c = null
            AND Payment_Scheme_Installment__c != null
            AND Opportunity__r.StageName != 'Cancelled'
            AND Payment_Scheme_Installment__r.Payment_Schedule_Master__c != null
            GROUP BY
                Payment_Scheme_Installment__r.Payment_Schedule_Master__c,
                Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Name,
                Opportunity__r.Project__c
        ]) {

            Id currentProjectId = (Id) result.get('projectId');

            if (projectId != null && currentProjectId != projectId) {
                continue;
            }

            Id masterId = (Id) result.get('masterId');

            String masterName = (String) result.get('masterName');

            if (!masterMap.containsKey(masterId)) {
                masterMap.put(masterId, masterName);
            }
        }

        for (Id masterId : masterMap.keySet()) {
            options.add(
                new ProjectOption(masterId, masterMap.get(masterId))
            );
        }

        return options;
    }

}