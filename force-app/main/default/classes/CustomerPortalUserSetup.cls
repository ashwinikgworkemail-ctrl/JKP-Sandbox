/**
 * SW 28.4: the customer's Customer Portal login, made when the booking reaches Tranche Payment.
 *
 * CustomerPortalAccessEmail finds bookings whose customer contact has no active portal login and queues this job:
 * a User cannot be saved in the same transaction as the booking's stage change (mixed DML). The job makes the
 * login (profile PROFILE_NAME, username = the contact's email; an inactive login of the contact is switched on
 * again), Salesforce emails the customer how to set the password, and a second job then sends the portal access
 * email. Anything that stops the login is passed on to that email step, which raises "Resend Customer Portal
 * Access Email" to Customer Service with the reason.
 */
public without sharing class CustomerPortalUserSetup implements Queueable {

    public static final String PROFILE_NAME = 'Customer Community Plus User Cloned';
    @TestVisible
    private static final String USERNAME_SUFFIX = '.jkpcustomer';

    private final Set<Id> opportunityIds;

    // What the last run could not do, per booking (tests read it: they cannot chain the email job)
    @TestVisible
    private static Map<Id, String> lastProblems = new Map<Id, String>();

    public CustomerPortalUserSetup(Set<Id> opportunityIds) {
        this.opportunityIds = opportunityIds == null ? new Set<Id>() : new Set<Id>(opportunityIds);
    }

    public void execute(QueueableContext context) {
        Map<Id, String> problems = createLogins(opportunityIds);
        lastProblems = problems;
        if (Test.isRunningTest()) {
            return;   // a test cannot chain a second job; it calls the email step itself
        }
        System.enqueueJob(new SendAccessEmail(opportunityIds, problems));
    }

    /** Makes (or switches back on) the portal login of each booking's customer contact. Returns what failed. */
    public static Map<Id, String> createLogins(Set<Id> oppIds) {
        Map<Id, String> problems = new Map<Id, String>();
        Map<Id, Id> accountByOpp = new Map<Id, Id>();
        for (Opportunity opp : [SELECT Id, AccountId FROM Opportunity WHERE Id IN :oppIds AND AccountId != null]) {
            accountByOpp.put(opp.Id, opp.AccountId);
        }
        Map<Id, Id> contactByOpp = OpportunityDepositStage.customerContacts(oppIds, accountByOpp);
        if (contactByOpp.isEmpty()) {
            return problems;
        }
        Map<Id, User> existing = new Map<Id, User>();
        for (User u : [SELECT Id, ContactId, IsActive FROM User WHERE ContactId IN :contactByOpp.values()]) {
            existing.put(u.ContactId, u);
        }
        List<Profile> profiles = [SELECT Id FROM Profile WHERE Name = :PROFILE_NAME LIMIT 1];
        List<User> reactivate = new List<User>();
        Map<Id, Contact> toCreate = new Map<Id, Contact>();
        Set<Id> contactIdsToCreate = new Set<Id>();
        for (Id contactId : contactByOpp.values()) {
            User u = existing.get(contactId);
            if (u == null) {
                contactIdsToCreate.add(contactId);
            } else if (!u.IsActive) {
                reactivate.add(new User(Id = u.Id, IsActive = true));
            }
        }
        if (!contactIdsToCreate.isEmpty()) {
            toCreate = new Map<Id, Contact>([
                SELECT Id, FirstName, LastName, Email, Phone, Account.Name FROM Contact WHERE Id IN :contactIdsToCreate
            ]);
        }
        Map<Id, String> problemByContact = new Map<Id, String>();
        if (!toCreate.isEmpty() && profiles.isEmpty()) {
            for (Id contactId : toCreate.keySet()) {
                problemByContact.put(contactId, 'the portal profile "' + PROFILE_NAME + '" was not found');
            }
            toCreate.clear();
        }

        Set<String> takenHere = new Set<String>();
        for (Contact c : toCreate.values()) {
            takenHere.add(c.Email.toLowerCase());
        }
        Set<String> taken = new Set<String>();
        for (User u : [SELECT Username FROM User WHERE Username IN :takenHere]) {
            taken.add(u.Username.toLowerCase());
        }
        String timeZone = [SELECT TimeZoneSidKey FROM Organization LIMIT 1].TimeZoneSidKey;
        List<User> users = new List<User>();
        for (Contact c : toCreate.values()) {
            users.add(newUser(c, profiles[0].Id, timeZone, taken.contains(c.Email.toLowerCase())));
        }

        if (!users.isEmpty()) {
            Database.DMLOptions options = new Database.DMLOptions();
            options.EmailHeader.triggerUserEmail = true;   // Salesforce's welcome email: how to set the password
            options.OptAllOrNone = false;
            List<Database.SaveResult> results = Database.insert(users, options);
            // A username is unique across every Salesforce org: one taken elsewhere gets the suffix and one more try
            List<User> retry = new List<User>();
            for (Integer i = 0; i < results.size(); i++) {
                if (results[i].isSuccess()) {
                    continue;
                }
                Database.Error e = results[i].getErrors()[0];
                if (e.getStatusCode() == StatusCode.DUPLICATE_USERNAME && !users[i].Username.endsWith(USERNAME_SUFFIX)) {
                    User again = users[i].clone(false, true);
                    again.Username = users[i].Email + USERNAME_SUFFIX;
                    retry.add(again);
                } else {
                    problemByContact.put(users[i].ContactId, 'the portal login could not be created (' + e.getMessage() + ')');
                }
            }
            if (!retry.isEmpty()) {
                List<Database.SaveResult> again = Database.insert(retry, options);
                for (Integer i = 0; i < again.size(); i++) {
                    if (!again[i].isSuccess()) {
                        problemByContact.put(retry[i].ContactId, 'the portal login could not be created ('
                            + again[i].getErrors()[0].getMessage() + ')');
                    }
                }
            }
        }
        if (!reactivate.isEmpty()) {
            List<Database.SaveResult> results = Database.update(reactivate, false);
            for (Integer i = 0; i < results.size(); i++) {
                if (!results[i].isSuccess()) {
                    for (Id contactId : existing.keySet()) {
                        if (existing.get(contactId).Id == reactivate[i].Id) {
                            problemByContact.put(contactId, 'the portal login could not be switched on again ('
                                + results[i].getErrors()[0].getMessage() + ')');
                        }
                    }
                }
            }
        }
        for (Id oppId : contactByOpp.keySet()) {
            if (problemByContact.containsKey(contactByOpp.get(oppId))) {
                problems.put(oppId, problemByContact.get(contactByOpp.get(oppId)));
            }
        }
        return problems;
    }

    private static User newUser(Contact c, Id profileId, String timeZone, Boolean usernameTaken) {
        String first = String.isBlank(c.FirstName) ? '' : c.FirstName.trim();
        String last = String.isBlank(c.LastName) ? (c.Account == null ? 'Customer' : c.Account.Name) : c.LastName.trim();
        String letters = (first + last).replaceAll('[^A-Za-z0-9]', '');
        String random = String.valueOf(Math.abs(Crypto.getRandomInteger())).leftPad(6, '0').left(6);
        return new User(
            ContactId = c.Id,
            ProfileId = profileId,
            FirstName = first.left(40),
            LastName = last.left(80),
            Email = c.Email,
            Phone = c.Phone,
            Username = usernameTaken ? c.Email + USERNAME_SUFFIX : c.Email,
            Alias = (letters.left(4) + random).left(8),
            CommunityNickname = (letters.left(30) + random).left(40),
            TimeZoneSidKey = timeZone,
            LocaleSidKey = 'en_US',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            IsActive = true
        );
    }

    /** The second job: the access email, now that the logins exist (and the reasons for any that do not). */
    public class SendAccessEmail implements Queueable {
        private final Set<Id> opportunityIds;
        private final Map<Id, String> problems;
        public SendAccessEmail(Set<Id> opportunityIds, Map<Id, String> problems) {
            this.opportunityIds = opportunityIds;
            this.problems = problems;
        }
        public void execute(QueueableContext context) {
            CustomerPortalAccessEmail.send(opportunityIds, problems, false);
        }
    }
}