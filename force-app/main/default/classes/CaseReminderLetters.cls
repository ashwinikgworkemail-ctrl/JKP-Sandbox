/**
 * The 2nd and Final reminder letters of the Deed of Cancellation lane (BRD DOC 05, DOC 06), as the
 * team's CLM documents.
 *
 * The nightly run (PaymentScheduleDailyRun -> Case_DeedOfCancellation) decides which tickets are due
 * a reminder today, stamps them and copies the dates onto the tranche. It starts this batch when it
 * finishes, and this batch, one ticket at a time:
 *   1. makes the ticket's SharePoint folder if it has none (the team's delivery files the letter
 *      there and refuses a ticket without one),
 *   2. asks the team's DocGenController for the letter (Tranche_Call_2_Reminder /
 *      Tranche_Call_Final_Reminder). Their own automatic delivery then files it, emails it to the
 *      customer and removes the Salesforce copy - nothing of that is repeated here.
 * If the letter cannot be generated, the plain reminder goes instead and Customer Service is told,
 * so a customer is never left without the reminder.
 *
 * Scope is ONE ticket: the team's generation queues its delivery job, and a batch transaction may
 * queue only one. Callouts (folder, logo) come before anything is written.
 *
 * To send for one ticket by hand: CaseReminderLetters.runFor(caseId).
 */
public with sharing class CaseReminderLetters implements Database.Batchable<SObject>, Database.AllowsCallouts {

    private Set<Id> onlyThese;

    public CaseReminderLetters() {}

    public CaseReminderLetters(Set<Id> caseIds) {
        this.onlyThese = caseIds;
    }

    /** Starts the batch; never throws, so the nightly run is never failed by it. */
    public static Id launch() {
        try {
            return Database.executeBatch(new CaseReminderLetters(), 1);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'The CLM reminder letters were not started: ' + e.getMessage());
            return null;
        }
    }

    /** Generates (again) the reminder a ticket is on, e.g. after fixing its email address. */
    public static Id runFor(Id caseId) {
        return Database.executeBatch(new CaseReminderLetters(new Set<Id>{ caseId }), 1);
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        String caseType = Case_DeedOfCancellation.CASE_TYPE;
        String closed = Case_DeedOfCancellation.ST_CLOSED;
        if (onlyThese != null) {
            Set<Id> ids = onlyThese;
            return Database.getQueryLocator([
                SELECT Id FROM Case
                WHERE Id IN :ids AND Type = :caseType AND Second_Reminder_Sent_On__c != null
                WITH SYSTEM_MODE
            ]);
        }
        return Database.getQueryLocator([
            SELECT Id FROM Case
            WHERE Type = :caseType AND Status != :closed
              AND (Second_Reminder_Sent_On__c = TODAY OR Final_Reminder_Sent_On__c = TODAY)
            WITH SYSTEM_MODE
        ]);
    }

    public void execute(Database.BatchableContext bc, List<Case> scope) {
        for (Case each : scope) {
            sendFor(each.Id, onlyThese != null);
        }
    }

    public void finish(Database.BatchableContext bc) {}

    // ------------------------------------------------------------------------------------------
    private static void sendFor(Id caseId, Boolean byHand) {
        Case ticket = [
            SELECT Id, CaseNumber, Type, OwnerId, Document_Id__c, Opportunity__c,
                   Opportunity__r.Document_Id__c, Second_Reminder_Sent_On__c, Final_Reminder_Sent_On__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        Boolean isFinal = ticket.Final_Reminder_Sent_On__c != null;
        String key = isFinal ? CaseClmDocuments.KEY_REMINDER_FINAL : CaseClmDocuments.KEY_REMINDER_2;

        // Once a day per ticket: a second start of the batch must not send the letter twice
        String ticketRef = String.valueOf(caseId);
        if (!byHand && [
                SELECT COUNT() FROM DocumentGenerationProcess
                WHERE ReferenceObject = :ticketRef AND CreatedDate = TODAY WITH SYSTEM_MODE] > 0) {
            return;
        }

        String problem;
        String newFolderId;
        DocGenController.GenerateResult result;
        try {
            if (String.isBlank(ticket.Document_Id__c)) {
                newFolderId = SharePointDocumentManagerController.createFolder(
                    ticket.Opportunity__r?.Document_Id__c,
                    ticket.CaseNumber + ' - ' + (String.isBlank(ticket.Type) ? 'Case' : ticket.Type));
            }
            result = Test.isRunningTest() ? testResult : DocGenController.generateDocument(caseId, key, null, null);
            if (result == null || result.isSuccess != true) {
                problem = result == null ? 'no answer from the document generator' : result.errorMessage;
            }
        } catch (Exception e) {
            problem = e.getMessage();
        }

        if (newFolderId != null) {
            Database.update(new Case(Id = caseId, Document_Id__c = newFolderId), false, AccessLevel.SYSTEM_MODE);
        }
        if (problem == null) {
            return;
        }

        // The customer still gets the reminder - the plain one - and CS knows why it was not the letter.
        Boolean sent = false;
        try {
            sent = Case_DeedOfCancellation.sendPlainReminder(caseId, isFinal);
        } catch (Exception e) {
            problem += '; the plain reminder failed too: ' + e.getMessage();
        }
        Case_DeedOfCancellation.notify(
            (isFinal ? 'Final' : '2nd') + ' reminder letter not generated',
            ticket.CaseNumber + ' - the reminder letter could not be generated (' + String.valueOf(problem).left(150)
                + '). ' + (sent ? 'The plain reminder email went instead.'
                                : 'NO reminder reached the customer - please send it by hand.'),
            caseId, ticket.OwnerId);
    }

    @TestVisible private static DocGenController.GenerateResult testResult;
}