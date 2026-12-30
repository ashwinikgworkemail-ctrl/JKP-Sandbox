/**
 * SW 28.4 / 28.8 - once the SPA is signed and the booking is in Tranche Payment, the customer is emailed their
 * way into the Customer Portal / App: from the CS org-wide address (label Sales_CS_From_Address), to the
 * booking's contact, with the sent copy logged on the booking.
 *
 * A customer contact with no active portal login gets one first: CustomerPortalUserSetup makes it in a queued
 * job (a User cannot be saved beside the booking's stage change) and then sends this email.
 *
 * Anything that stops it - no sender, no contact with an email, a login that could not be made, or a send
 * error - raises "Resend Customer Portal Access Email" to Customer Service with the reason; completing that task
 * tries again (OpportunitySalesFlow.handleTaskCompletion).
 *
 * The portal link is the Customer Portal community's own login page (Network "Customer Portal"), so it is
 * right in every org.
 */
public without sharing class CustomerPortalAccessEmail {

    public static final String NETWORK_NAME = 'Customer Portal';

    /** Sends to the given bookings that are in Tranche Payment, making missing portal logins first. Others are skipped. */
    public static void send(Set<Id> opportunityIds) {
        send(opportunityIds, null, true);
    }

    /**
     * loginProblems: why CustomerPortalUserSetup could not make a booking's login. mayCreateLogins: false once the
     * setup job has run, so a login still missing is reported to Customer Service instead of queued again.
     */
    public static void send(Set<Id> opportunityIds, Map<Id, String> loginProblems, Boolean mayCreateLogins) {
        if (opportunityIds == null || opportunityIds.isEmpty()) {
            return;
        }
        List<Opportunity> opps = [
            SELECT Id, Name, AccountId, Account.Name, Project__r.Name, Unit__r.Unit_Name_Code__c
            FROM Opportunity WHERE Id IN :opportunityIds AND StageName = :OpportunitySalesFlow.STAGE_TRANCHE
        ];
        if (opps.isEmpty()) {
            return;
        }
        Map<Id, Id> accountByOpp = new Map<Id, Id>();
        for (Opportunity opp : opps) {
            if (opp.AccountId != null) {
                accountByOpp.put(opp.Id, opp.AccountId);
            }
        }
        Map<Id, Id> contactByOpp = OpportunityDepositStage.customerContacts(new Map<Id, Opportunity>(opps).keySet(), accountByOpp);
        Map<Id, String> usernameByContact = new Map<Id, String>();
        for (User u : [SELECT ContactId, Username FROM User WHERE ContactId IN :contactByOpp.values() AND IsActive = true]) {
            usernameByContact.put(u.ContactId, u.Username);
        }
        Id sender = OpportunityDepositStage.csFromAddress();
        String portalUrl = portalUrl();

        Map<Id, String> problems = new Map<Id, String>();
        Set<Id> needLogin = new Set<Id>();
        List<Messaging.SingleEmailMessage> messages = new List<Messaging.SingleEmailMessage>();
        List<Opportunity> sentFor = new List<Opportunity>();
        for (Opportunity opp : opps) {
            Id contactId = contactByOpp.get(opp.Id);
            if (sender == null) {
                problems.put(opp.Id, 'the CS sender address (label Sales_CS_From_Address) is not set up or not verified');
            } else if (contactId == null) {
                problems.put(opp.Id, 'the booking has no contact with an email address');
            } else if (!usernameByContact.containsKey(contactId) && mayCreateLogins == true) {
                needLogin.add(opp.Id);   // the login first; the setup job sends this email after it
            } else if (!usernameByContact.containsKey(contactId)) {
                problems.put(opp.Id, loginProblems != null && loginProblems.containsKey(opp.Id)
                    ? loginProblems.get(opp.Id)
                    : 'the customer has no active Customer Portal login');
            } else if (portalUrl == null) {
                problems.put(opp.Id, 'the Customer Portal site could not be found');
            } else {
                messages.add(message(opp, contactId, usernameByContact.get(contactId), sender, portalUrl));
                sentFor.add(opp);
            }
        }
        if (!messages.isEmpty()) {
            try {
                List<Messaging.SendEmailResult> results = Messaging.sendEmail(messages, false);
                for (Integer i = 0; i < results.size(); i++) {
                    if (!results[i].isSuccess()) {
                        List<Messaging.SendEmailError> errors = results[i].getErrors();
                        problems.put(sentFor[i].Id, 'the email could not be sent (' + (errors.isEmpty() ? 'unknown error' : errors[0].getMessage()) + ')');
                    }
                }
            } catch (EmailException e) {
                // e.g. email deliverability is switched off in this org
                for (Opportunity opp : sentFor) {
                    problems.put(opp.Id, 'the email could not be sent (' + e.getMessage() + ')');
                }
            }
        }
        if (!needLogin.isEmpty()) {
            try {
                System.enqueueJob(new CustomerPortalUserSetup(needLogin));
            } catch (Exception e) {
                for (Id oppId : needLogin) {
                    problems.put(oppId, 'the portal login could not be queued (' + e.getMessage() + ')');
                }
            }
        }
        if (problems.isEmpty()) {
            return;
        }
        List<OpportunitySalesFlow.Raise> retries = new List<OpportunitySalesFlow.Raise>();
        for (Id oppId : problems.keySet()) {
            retries.add(new OpportunitySalesFlow.Raise(oppId, OpportunitySalesFlow.TASK_PORTAL_EMAIL,
                'The Customer Portal access email was not sent: ' + problems.get(oppId)
                    + '. Put that right, then complete this task to send it again (SW 28.8).'));
        }
        OpportunitySalesFlow.raise(retries);
    }

    private static Messaging.SingleEmailMessage message(Opportunity opp, Id contactId, String username, Id sender, String portalUrl) {
        Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
        m.setOrgWideEmailAddressId(sender);
        m.setTargetObjectId(contactId);
        m.setWhatId(opp.Id);
        m.setSaveAsActivity(true);   // the sent copy is logged on the booking (SW 28.8)
        m.setSubject('Welcome to the John Keells Properties Customer Portal');
        String unit = opp.Unit__r == null ? '' : ' (' + opp.Unit__r.Unit_Name_Code__c
            + (opp.Project__r == null ? '' : ', ' + opp.Project__r.Name) + ')';
        m.setPlainTextBody(String.join(new List<String>{
            'Dear ' + (opp.Account == null ? 'Customer' : opp.Account.Name) + ',',
            '',
            'Thank you for signing your Sale and Purchase Agreement' + unit + '.',
            '',
            'Your Customer Portal is ready. There you can follow your payment schedule, see your receipts and '
                + 'documents, and raise requests with our Customer Service team.',
            '',
            'Sign in here: ' + portalUrl,
            'Your username: ' + username,
            '',
            'If you have not set your password yet, use the separate email we sent you to set it, or choose '
                + '"Forgot your password?" on the sign-in page. If you need help signing in, reply to this email.',
            '',
            'Yours sincerely,',
            'John Keells Properties'
        }, '\n'));
        return m;
    }

    private static String portalUrl() {
        List<Network> found = [SELECT Id FROM Network WHERE Name = :NETWORK_NAME LIMIT 1];
        if (found.isEmpty()) {
            return null;
        }
        try {
            return Network.getLoginUrl(found[0].Id);
        } catch (Exception e) {
            return null;
        }
    }
}