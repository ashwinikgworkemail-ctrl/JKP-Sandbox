/**
 * BRD QC 20 - the Defect Liability Period expiry reminders, run once a day by DlpJobs.
 *
 *   Reminder 1  three months before the unit's DLP End date (suppressed, never sent late, when the
 *               whole window is shorter than three months)
 *   Reminder 2  one month before the End date
 *   Reminder 3  after the End date: the window has closed - no route to raise a ticket
 *
 * Each goes by Customer App notification AND email, once per booking (20.9). The dates are read
 * fresh every day from the unit, so an edited End date moves the unsent reminders with it, and a
 * reminder already logged is never sent again (20.7). Every send, failure and suppression is a
 * DLP_Reminder__c row on the unit (20.11).
 */
public without sharing class DlpReminderRun implements Database.Batchable<SObject> {

    public static final String R1 = 'Reminder 1 - 3 months before';
    public static final String R2 = 'Reminder 2 - 1 month before';
    public static final String R3 = 'Reminder 3 - window closed';

    public static final Integer R1_MONTHS = 3;
    public static final Integer R2_MONTHS = 1;
    // Reminder 3 goes in the month after the window closes, not to every unit that ever expired
    public static final Integer R3_WITHIN_DAYS = 30;

    public static final String CHANNEL_EMAIL = 'Email';
    public static final String CHANNEL_APP = 'Customer App';

    private final Set<Id> onlyBookings;
    private final Date today;

    public DlpReminderRun() {
        this(null, Date.today());
    }

    /** For one booking (a check, or a test) and/or a given day. */
    public DlpReminderRun(Set<Id> onlyBookings, Date today) {
        this.onlyBookings = onlyBookings;
        this.today = today == null ? Date.today() : today;
    }

    public Database.QueryLocator start(Database.BatchableContext context) {
        String soql = 'SELECT Id FROM Opportunity WHERE StageName IN :stages AND Unit__c != null '
            + 'AND Unit__r.DLP_End_Date__c != null';
        if (onlyBookings != null) {
            soql += ' AND Id IN :only';
        }
        return Database.getQueryLocatorWithBinds(soql + ' ORDER BY Id', new Map<String, Object>{
            'stages' => new List<String>{ Case_DlpIssue.STAGE_ACTIVE, Case_DlpIssue.STAGE_IN_PROGRESS },
            'only' => onlyBookings == null ? new Set<Id>() : onlyBookings
        }, AccessLevel.SYSTEM_MODE);
    }

    public void execute(Database.BatchableContext context, List<Opportunity> scope) {
        Set<Id> ids = new Map<Id, Opportunity>(scope).keySet();
        if (onlyBookings != null) {
            ids.retainAll(onlyBookings);
        }
        run(ids, today);
    }

    public void finish(Database.BatchableContext context) {
    }

    private static String sentKey(String reminder, Date endDate) {
        return reminder + '|' + String.valueOf(endDate);
    }

    /** Works out and sends the reminders due on the day for these bookings. Returns the rows logged. */
    public static List<DLP_Reminder__c> run(Set<Id> bookingIds, Date onDay) {
        List<DLP_Reminder__c> log = new List<DLP_Reminder__c>();
        if (bookingIds == null || bookingIds.isEmpty()) {
            return log;
        }
        // A reminder is logged once per booking and DLP end date: when the end date is overridden, the
        // reminders of the new window are due again (a sent reminder is never repeated for the same date)
        Map<Id, Set<String>> alreadyByBooking = new Map<Id, Set<String>>();
        for (DLP_Reminder__c row : [
            SELECT Opportunity__c, Reminder__c, DLP_End_Date__c FROM DLP_Reminder__c
            WHERE Opportunity__c IN :bookingIds WITH SYSTEM_MODE
        ]) {
            if (!alreadyByBooking.containsKey(row.Opportunity__c)) {
                alreadyByBooking.put(row.Opportunity__c, new Set<String>());
            }
            alreadyByBooking.get(row.Opportunity__c).add(sentKey(row.Reminder__c, row.DLP_End_Date__c));
        }
        List<Opportunity> bookings = [
            SELECT Id, Name, StageName, AccountId, Account.Name, Account.Email__c, Email__c,
                   Unit__c, Unit__r.Name, Unit__r.Unit_Name_Code__c, Unit__r.DLP_Start_Date__c, Unit__r.DLP_End_Date__c,
                   Unit__r.Floor__r.Block__r.Project__r.Name, Project__r.Name
            FROM Opportunity WHERE Id IN :bookingIds WITH SYSTEM_MODE
        ];
        Set<Id> accountIds = new Set<Id>();
        for (Opportunity booking : bookings) {
            accountIds.add(booking.AccountId);
        }
        Map<Id, User> loginByAccount = new Map<Id, User>();
        for (User login : [
            SELECT Id, Name, Email, Contact.Email, Contact.AccountId FROM User
            WHERE Contact.AccountId IN :accountIds AND IsActive = true WITH SYSTEM_MODE ORDER BY CreatedDate
        ]) {
            if (!loginByAccount.containsKey(login.Contact.AccountId)) {
                loginByAccount.put(login.Contact.AccountId, login);
            }
        }

        List<Messaging.SingleEmailMessage> mails = new List<Messaging.SingleEmailMessage>();
        List<DLP_Reminder__c> emailRows = new List<DLP_Reminder__c>();
        List<Notification__c> inApp = new List<Notification__c>();
        List<DLP_Reminder__c> appRows = new List<DLP_Reminder__c>();
        Datetime now = System.now();

        for (Opportunity booking : bookings) {
            Date startDate = booking.Unit__r.DLP_Start_Date__c;
            Date endDate = booking.Unit__r.DLP_End_Date__c;
            Set<String> already = alreadyByBooking.containsKey(booking.Id)
                ? alreadyByBooking.get(booking.Id) : new Set<String>();
            String due = dueReminder(startDate, endDate, onDay);
            if (due == null) {
                continue;
            }
            if (due == 'suppress ' + R1) {
                if (!already.contains(sentKey(R1, endDate))) {
                    log.add(row(booking, R1, CHANNEL_EMAIL, null, 'Suppressed', now,
                        'The DLP window is shorter than three months, so Reminder 1 is not sent (BRD QC 20.8).'));
                }
                continue;
            }
            if (already.contains(sentKey(due, endDate))) {
                continue;
            }
            String unit = String.isNotBlank(booking.Unit__r.Unit_Name_Code__c)
                ? booking.Unit__r.Unit_Name_Code__c : booking.Unit__r.Name;
            String project = booking.Unit__r.Floor__r != null && booking.Unit__r.Floor__r.Block__r != null
                && booking.Unit__r.Floor__r.Block__r.Project__r != null
                    ? booking.Unit__r.Floor__r.Block__r.Project__r.Name
                    : (booking.Project__r == null ? '-' : booking.Project__r.Name);
            String timeLeft = timeLeft(onDay, endDate);
            Boolean closed = due == R3;

            // The app notification
            User login = loginByAccount.get(booking.AccountId);
            if (login == null) {
                appRows.add(row(booking, due, CHANNEL_APP, null, 'Failed', now,
                    'The customer has no active Customer App login.'));
            } else {
                inApp.add(DlpNotices.appNotification(login.Id,
                    closed ? 'Your Defect Liability Period has ended' : 'Your Defect Liability Period ends on ' + Case_DlpIssue.fmt(endDate),
                    closed
                        ? 'The Defect Liability Period of ' + unit + ' ended on ' + Case_DlpIssue.fmt(endDate)
                          + '. The window has closed, so no further defect tickets can be raised.'
                        : 'The Defect Liability Period of ' + unit + ' ends on ' + Case_DlpIssue.fmt(endDate)
                          + ' (' + timeLeft + ' from today). To report a defect, go to Support and raise a DLP Issue '
                          + 'ticket before then.',
                    booking.Unit__c, booking.Id));
                appRows.add(row(booking, due, CHANNEL_APP, login.Name, 'Sent', now, null));
            }

            // The email
            String to = firstOf(new List<String>{
                login == null || login.Contact == null ? null : login.Contact.Email,
                booking.Account == null ? null : booking.Account.Email__c,
                booking.Email__c });
            if (String.isBlank(to)) {
                log.add(row(booking, due, CHANNEL_EMAIL, null, 'Failed', now, 'The customer has no email address.'));
            } else {
                Map<String, String> values = new Map<String, String>{
                    '[[Customer]]' => booking.Account == null || String.isBlank(booking.Account.Name) ? 'Customer' : booking.Account.Name,
                    '[[Unit]]' => unit,
                    '[[Project]]' => project,
                    '[[DLP End]]' => Case_DlpIssue.fmt(endDate),
                    '[[Time Left]]' => timeLeft,
                    '[[Reminder]]' => due == R1 ? 'the first of two reminders' : 'the final reminder before the window closes',
                    '[[Link]]' => DlpNotices.portalLink(),
                    '[[Link Label]]' => 'Open the Customer Portal'
                };
                Messaging.SingleEmailMessage mail = DlpNotices.customerMail(
                    closed ? 'DLP_Window_Closed' : 'DLP_Expiry_Reminder', values, to, booking.Id);
                if (mail == null) {
                    log.add(row(booking, due, CHANNEL_EMAIL, to, 'Failed', now, 'The email template is missing.'));
                } else {
                    mails.add(mail);
                    emailRows.add(row(booking, due, CHANNEL_EMAIL, to, 'Sent', now, null));
                }
            }
        }

        if (!inApp.isEmpty()) {
            List<Database.SaveResult> saved = Database.insert(inApp, false, AccessLevel.SYSTEM_MODE);
            Integer n = 0;
            for (DLP_Reminder__c appRow : appRows) {
                if (appRow.Delivery_Status__c == 'Sent') {
                    if (!saved[n].isSuccess()) {
                        appRow.Delivery_Status__c = 'Failed';
                        appRow.Detail__c = String.valueOf(saved[n].getErrors()).left(255);
                    }
                    n++;
                }
            }
        }
        log.addAll(appRows);
        if (!mails.isEmpty()) {
            List<Messaging.SendEmailResult> results = DlpNotices.send(mails);
            for (Integer i = 0; i < emailRows.size(); i++) {
                if (results == null || !results[i].isSuccess()) {
                    emailRows[i].Delivery_Status__c = 'Failed';
                    emailRows[i].Detail__c = (results == null ? 'The email could not be sent.'
                        : String.valueOf(results[i].getErrors())).left(255);
                }
            }
        }
        log.addAll(emailRows);
        if (!log.isEmpty()) {
            Database.insert(log, AccessLevel.SYSTEM_MODE);
        }
        return log;
    }

    /**
     * Which reminder is due on the day, "suppress Reminder 1 ..." when Reminder 1 must be suppressed,
     * or null when none is.
     */
    public static String dueReminder(Date startDate, Date endDate, Date onDay) {
        if (endDate == null) {
            return null;
        }
        if (onDay > endDate) {
            return onDay <= endDate.addDays(R3_WITHIN_DAYS) ? R3 : null;
        }
        if (onDay >= endDate.addMonths(-R2_MONTHS)) {
            return R2;
        }
        if (onDay >= endDate.addMonths(-R1_MONTHS)) {
            Boolean shortWindow = startDate != null && startDate > endDate.addMonths(-R1_MONTHS);
            return shortWindow ? 'suppress ' + R1 : R1;
        }
        // Not yet - but a window shorter than three months is recorded as suppressed once it has started
        if (startDate != null && startDate > endDate.addMonths(-R1_MONTHS) && onDay >= startDate) {
            return 'suppress ' + R1;
        }
        return null;
    }

    public static String timeLeft(Date onDay, Date endDate) {
        Integer days = onDay.daysBetween(endDate);
        if (days <= 0) {
            return days == 0 ? 'today is the last day' : 'none';
        }
        if (days < 45) {
            return days + (days == 1 ? ' day' : ' days');
        }
        Integer months = (Integer) Math.round(days / 30.4);
        return 'about ' + months + (months == 1 ? ' month' : ' months') + ' (' + days + ' days)';
    }

    private static DLP_Reminder__c row(Opportunity booking, String reminder, String channel, String recipient,
            String status, Datetime sentOn, String detail) {
        return new DLP_Reminder__c(
            Unit__c = booking.Unit__c,
            Opportunity__c = booking.Id,
            Reminder__c = reminder,
            Channel__c = channel,
            Recipient__c = recipient == null ? null : recipient.left(255),
            Sent_On__c = sentOn,
            Delivery_Status__c = status,
            Detail__c = detail == null ? null : detail.left(255),
            DLP_End_Date__c = booking.Unit__r.DLP_End_Date__c
        );
    }

    private static String firstOf(List<String> candidates) {
        for (String candidate : candidates) {
            if (String.isNotBlank(candidate)) {
                return candidate.trim();
            }
        }
        return null;
    }
}