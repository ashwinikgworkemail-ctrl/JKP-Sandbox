/**
 * Emails the confirmed Deed of Transfer to the customer, with the deed attached (BRD QC 23.2), and
 * believes only what comes back (QC 23.7, 23.8). The email is the team's document email
 * (DocGenDelivery.sendDocumentEmail, through CaseClmDocuments.sendDocument), one per address.
 *
 * The deed is the exact draft Legal confirmed - pinned on the ticket as DOT Draft Version when the
 * review task was raised - so a file uploaded since can never go out in its place (QC 22.8). It
 * lives in SharePoint, so it is fetched with a callout: a trigger cannot call out, which is why the
 * send runs as a queued job straight after Legal's closure. The same send runs synchronously when
 * Customer Service presses Retry on the ticket.
 *
 * The ticket records the outcome either way:
 *   Sent    - DOT Sent On, DOT Sent To; the problem is cleared
 *   Failed  - DOT Send Problem says why, and the CS officer gets a bell
 * Nothing claims "sent" before the mail server has accepted the message.
 */
public without sharing class DeedOfTransferSender implements Queueable, Database.AllowsCallouts {

    private static final String ROLE_CS = 'Executive Customer Service';
    // The job's heap is 12 MB and the file is held twice while the mail is built
    private static final Integer MAX_ATTACHMENT_BYTES = 5 * 1024 * 1024;

    /** Stands in for SharePoint in tests: the bytes of the deed, or null to make the fetch fail. */
    @TestVisible
    private static Blob testFileBody;
    @TestVisible
    private static Boolean testFetchFails = false;

    private final List<Id> caseIds;

    public DeedOfTransferSender(List<Id> caseIds) {
        this.caseIds = caseIds;
    }

    public static void queue(List<Id> caseIds) {
        if (caseIds == null || caseIds.isEmpty()) {
            return;
        }
        try {
            System.enqueueJob(new DeedOfTransferSender(caseIds));
        } catch (Exception couldNotQueue) {
            // Recorded as a failure CS can retry, rather than a send that silently never happened
            List<Outcome> failed = new List<Outcome>();
            for (Id caseId : caseIds) {
                Outcome o = new Outcome(caseId);
                o.problem = 'The send could not be started: ' + couldNotQueue.getMessage();
                failed.add(o);
            }
            record(failed);
        }
    }

    public void execute(QueueableContext context) {
        if (caseIds == null || caseIds.isEmpty()) {
            return;
        }
        // One ticket per job. The deed is fetched from SharePoint (a callout) and the team's email
        // logs itself on the booking (a save); a callout cannot follow a save in the same
        // transaction, so any further tickets go on in a job of their own.
        List<Id> rest = new List<Id>();
        for (Integer at = 1; at < caseIds.size(); at++) {
            rest.add(caseIds[at]);
        }
        record(new List<Outcome>{ attempt(caseIds[0]) });
        if (rest.isEmpty()) {
            return;
        }
        if (Test.isRunningTest()) {
            // Tests fetch no real file and cannot chain jobs
            for (Id caseId : rest) {
                record(new List<Outcome>{ attempt(caseId) });
            }
        } else {
            queue(rest);
        }
    }

    /** One attempt, then the ticket updated with what happened. Used by Retry. */
    public static Outcome sendNow(Id caseId) {
        Outcome result = attempt(caseId);
        record(new List<Outcome>{ result });
        return result;
    }

    // ====================================================================================
    public class Outcome {
        public Id caseId;
        public Boolean sent = false;
        public String sentTo;
        public String fileName;
        public String problem;
        public Id csOfficer;
        public String caseNumber;
        public Outcome(Id caseId) {
            this.caseId = caseId;
        }
    }

    @TestVisible
    private static Outcome attempt(Id caseId) {
        Outcome result = new Outcome(caseId);
        try {
            List<Case> found = [
                SELECT Id, CaseNumber, OwnerId, ContactEmail, Email__c, Name__c, Account.Name, Opportunity__c,
                       Unit__r.Unit_Name_Code__c, Project__r.Name, Opportunity__r.CS_Member__c,
                       DOT_Draft_Version__c, DOT_Draft_Version__r.Name, DOT_Draft_Version__r.Item_Id__c,
                       DOT_Confirmed_On__c
                FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
            ];
            if (found.isEmpty()) {
                result.problem = 'The ticket could not be read.';
                return result;
            }
            Case ticket = found[0];
            result.caseNumber = ticket.CaseNumber;
            result.csOfficer = ticket.Opportunity__r != null && ticket.Opportunity__r.CS_Member__c != null
                ? ticket.Opportunity__r.CS_Member__c : Case_DeedOfAssignment.getUserByRole(ROLE_CS);
            if (result.csOfficer == null && ticket.OwnerId != null
                    && ticket.OwnerId.getSObjectType() == User.SObjectType) {
                result.csOfficer = ticket.OwnerId;
            }
            if (ticket.DOT_Confirmed_On__c == null) {
                result.problem = 'Legal has not confirmed the deed yet, so there is nothing to send.';
                return result;
            }
            if (ticket.DOT_Draft_Version__c == null) {
                result.problem = 'The confirmed draft is no longer on the ticket (it was deleted).';
                return result;
            }
            List<String> recipients = addressesOf(new List<String>{ ticket.ContactEmail, ticket.Email__c });
            if (recipients.isEmpty()) {
                result.problem = 'The customer has no email address on the ticket or on their contact. '
                    + 'Add one, then retry.';
                return result;
            }

            Sub_Document__c file = ticket.DOT_Draft_Version__r;
            result.fileName = file.Name;
            Blob body = fetch(file);
            if (body.size() > MAX_ATTACHMENT_BYTES) {
                result.problem = 'The confirmed deed (' + file.Name + ') is '
                    + (body.size() / 1048576) + ' MB - too large to attach. Upload a smaller PDF as a '
                    + 'new draft or send it by hand.';
                return result;
            }

            List<CaseClmDocuments.Recipient> to = new List<CaseClmDocuments.Recipient>();
            for (String address : recipients) {
                to.add(new CaseClmDocuments.Recipient(
                    String.isNotBlank(ticket.Name__c) ? ticket.Name__c : null, address));
            }
            String fileName = file.Name.toLowerCase().endsWith('.pdf') ? file.Name : file.Name + '.pdf';
            CaseClmDocuments.Sent sent = CaseClmDocuments.sendDocument(
                CaseClmDocuments.KEY_DOT, ticket.Opportunity__c, fileName, body, to);
            if (sent.missed.isEmpty() && !sent.reached.isEmpty()) {
                result.sent = true;
                result.sentTo = String.join(sent.reached, ', ');
            } else {
                // Anyone missed counts as not sent, so Retry goes to everyone again
                result.problem = 'The email was not sent to ' + String.join(sent.missed, '; ')
                    + (sent.reached.isEmpty() ? '.' : ' (it did go to ' + String.join(sent.reached, ', ') + ').');
            }
        } catch (Exception failed) {
            result.problem = failed.getMessage();
        }
        return result;
    }

    /** The deed's bytes from SharePoint: a short-lived address from Graph, then the file itself. */
    private static Blob fetch(Sub_Document__c file) {
        if (Test.isRunningTest()) {
            if (testFetchFails || testFileBody == null) {
                throw new SendException('SharePoint could not be reached to fetch ' + file.Name + '.');
            }
            return testFileBody;
        }
        String address = SharePointLinks.urlFor(file);
        if (String.isBlank(address)) {
            throw new SendException('SharePoint did not return the file ' + file.Name
                + '. It may have been moved or deleted there.');
        }
        HttpRequest request = new HttpRequest();
        request.setMethod('GET');
        request.setEndpoint(address);
        request.setTimeout(120000);
        HttpResponse response = new Http().send(request);
        if (response.getStatusCode() != 200) {
            throw new SendException('SharePoint answered ' + response.getStatusCode()
                + ' when the deed ' + file.Name + ' was fetched.');
        }
        return response.getBodyAsBlob();
    }

    /** The outcome on the ticket, and a bell to CS when it did not go (QC 23.7). */
    private static void record(List<Outcome> outcomes) {
        List<Case> changes = new List<Case>();
        for (Outcome o : outcomes) {
            if (o.sent) {
                changes.add(new Case(Id = o.caseId, DOT_Send_Status__c = Case_DeedOfTransfer.SEND_SENT,
                    DOT_Sent_On__c = System.now(), DOT_Sent_To__c = o.sentTo.left(255),
                    DOT_Send_Problem__c = null));
            } else {
                changes.add(new Case(Id = o.caseId, DOT_Send_Status__c = Case_DeedOfTransfer.SEND_FAILED,
                    DOT_Send_Problem__c = String.isBlank(o.problem) ? 'Unknown problem.' : o.problem.left(255)));
            }
        }
        Boolean wasSaving = Case_DeedOfTransfer.systemIsSaving;
        Case_DeedOfTransfer.systemIsSaving = true;
        try {
            Database.update(changes, false, AccessLevel.SYSTEM_MODE);
        } finally {
            Case_DeedOfTransfer.systemIsSaving = wasSaving;
        }
        for (Outcome o : outcomes) {
            if (!o.sent) {
                Case_DeedOfAssignment.sendBellNotification('Deed of Transfer was NOT emailed',
                    'Case ' + (o.caseNumber == null ? '' : o.caseNumber) + ': ' + o.problem
                        + ' Put it right and press Retry on the ticket\'s Despatch panel.',
                    o.caseId, o.csOfficer);
            }
        }
    }

    private static List<String> addressesOf(List<String> given) {
        Set<String> kept = new Set<String>();
        for (String address : given) {
            if (String.isNotBlank(address)) {
                kept.add(address.trim().toLowerCase());
            }
        }
        return new List<String>(kept);
    }

    public class SendException extends Exception {}
}