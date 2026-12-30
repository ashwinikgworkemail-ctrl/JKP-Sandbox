public class UpdatePaymentDueDateBatch implements Database.Batchable<SObject> {

    private Set<Id> projectIds;

    public UpdatePaymentDueDateBatch(Set<Id> projectIds) {
        this.projectIds = projectIds;
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        return Database.getQueryLocator([
            SELECT Id,
                   Due_Date__c,
                   Grace_Period__c,
                   Schedule_Type__c,
                   Agreed_Date__c,
                   Opportunity__r.Project__r.Allowed_Days_To_Calculate_Late_Interest__c,
                   Payment_Scheme_Installment__r.Milestone_Completion_Date__c,
                   Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Completion_Date__c,
                   Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Due_Date_Window_Period__c
            FROM Payment_Schedule__c
            WHERE Opportunity__r.Project__c IN :projectIds
            AND (Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Completion_Date__c != null
                OR Payment_Scheme_Installment__r.Milestone_Completion_Date__c != null
                OR (Schedule_Type__c = 'Customization' AND Agreed_Date__c != null))
        ]);
    }

    public void execute(Database.BatchableContext bc, List<Payment_Schedule__c> scope) {
        List<Payment_Schedule__c> updates = new List<Payment_Schedule__c>();

        for (Payment_Schedule__c ps : scope) {
            Decimal allowedDays = ps.Opportunity__r.Project__r.Allowed_Days_To_Calculate_Late_Interest__c;
            // The milestone's window; a customization or an installment named on a special plan has none.
            Decimal windowDays = ps.Payment_Scheme_Installment__r?.Payment_Schedule_Master__r?.Due_Date_Window_Period__c;
            Decimal graceDays = ps.Grace_Period__c;

            Integer totalDays =
                (allowedDays == null ? 0 : allowedDays.intValue()) +
                (windowDays == null ? 0 : windowDays.intValue()) +
                (graceDays == null ? 0 : graceDays.intValue());

            // From a customization's or special plan's agreed date, else the milestone's completion date.
            Date baseDate = PaymentScheduleTriggerHandler.isCustomization(ps) ? ps.Agreed_Date__c : PaymentScheduleMasterTriggerHandler.baseDateOf(
                ps.Payment_Scheme_Installment__r.Milestone_Completion_Date__c,
                ps.Payment_Scheme_Installment__r.Payment_Schedule_Master__r);
            if (baseDate == null) {
                continue;
            }
            Date newDueDate = baseDate.addDays(totalDays);

            if (ps.Due_Date__c != newDueDate) {
                updates.add(new Payment_Schedule__c(Id = ps.Id, Due_Date__c = newDueDate));
            }
        }

        for (Database.SaveResult result : Database.update(updates, false)) {
            if (!result.isSuccess()) {
                System.debug(LoggingLevel.ERROR, 'Due date update failed for ' +
                    result.getId() + ': ' + result.getErrors()[0].getMessage());
            }
        }
    }

    public void finish(Database.BatchableContext bc) {}
}