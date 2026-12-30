/* Author      : Nazir_Patel
   Description : Daily batch runner that checks overdue Payment Schedules 
                 and delegates to Case_DeedOfCancellation.
*/
public class PaymentScheduleDailyRun implements Database.Batchable<sObject>, Schedulable {

    public void execute(SchedulableContext sc) {
        Database.executeBatch(new PaymentScheduleDailyRun(), 50);
    }

    /**
     * The tranches the dunning chain has anything to say about today.
     *
     * Two groups, and the second is easy to forget: tranches that are still owed, AND tranches
     * that are now settled but still have an open ticket chasing them - those are the ones that
     * have to be CLOSED (BRD DOC 09). So the filter is a DATE FLOOR rather than an unpaid test:
     * a settled tranche stays in scope long enough to close its ticket, and the whole chain only
     * takes about seventy-five days. (A semi-join on Case would say it more precisely, but Apex
     * will not allow one inside a nested WHERE.) The old version of this query took every tranche
     * that had ever had a calling letter, settled or not, with no floor at all, which is why
     * fully-paid bookings were collecting cancellation tickets.
     */
    public Database.QueryLocator start(Database.BatchableContext bc) {
        return Database.getQueryLocator([
            SELECT Id, Name, Opportunity__c, Demand_Letter_Sent__c, Demand_Letter_Sent_Date__c,
                   Status__c, Total_Due_Amount__c,
                   Opportunity__r.AccountId, Opportunity__r.CS_Member__c
            FROM Payment_Schedule__c
            WHERE Opportunity__c != null
              AND Demand_Letter_Sent__c = true
              AND Demand_Letter_Sent_Date__c != null
              AND Demand_Letter_Sent_Date__c = LAST_N_DAYS:400
        ]);
    }

    // 2. Pass directly to Case_DeedOfCancellation
    public void execute(Database.BatchableContext bc, List<Payment_Schedule__c> scope) {
        if (scope != null && !scope.isEmpty()) {
            Case_DeedOfCancellation.processOverdueSchedules(scope);
        }
    }

    public void finish(Database.BatchableContext bc) {
        System.debug('PaymentScheduleDailyRun completed successfully.');
        // The 2nd / Final reminders stamped tonight go out as the team's CLM letters
        if (!Test.isRunningTest()) {
            CaseReminderLetters.launch();
        }
    }
}