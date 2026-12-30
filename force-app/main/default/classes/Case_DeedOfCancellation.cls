/**
 * The Deed of Cancellation lane, end to end (BRD DOC 01 - DOC 09 and the approved flow chart).
 *
 * This is the dunning chain that runs when a customer stops paying their tranches. It is almost
 * entirely automatic, and the shape of it is worth stating plainly because it is easy to build
 * wrong:
 *
 *   NOTHING EXISTS FOR THE FIRST FOURTEEN DAYS. The chain starts from the tranche calling letter,
 *   and the chart puts "Auto-create Ticket" AFTER the 14-day decision. A tranche that is merely
 *   outstanding raises nothing. Only on day fourteen, unpaid, does a ticket appear - and it appears
 *   with the first reminder already sent.
 *
 *   THEN THREE LETTERS, SEVEN DAYS APART, AND NOBODY CAN STOP THEM. 1st, 2nd and Final reminders
 *   go out on their own. BRD DOC 04.7 is explicit that they cannot be suppressed by hand; the Hold
 *   option exists only at the two termination steps.
 *
 *   THEN TWO DECISIONS A HUMAN TAKES. On the lapsed final reminder, Legal is told and Customer
 *   Service is asked to SERVE OR HOLD the Notice of Termination. Thirty days later, the same two
 *   choices on the Letter of Termination. A hold needs a reason and is not a reprieve: interest
 *   keeps accruing and the clock keeps running (DOC 07.5).
 *
 *   AND AT EVERY SINGLE STEP, PAYING CLOSES IT. Five of the chart's arrows are the green "Paid"
 *   line running to one box. A confirmed payment closes the ticket wherever it is, withdraws
 *   whatever was queued, and stops the interest.
 *
 * INTEREST IS NOT CALCULATED HERE. The org already has a daily interest engine -
 * CalculateDailyLateInterestBatch writes one Late_Interest__c row per overdue tranche per day at a
 * rate held in Late_Interest_Rate__c, which carries its own effective dates. That is exactly what
 * BRD DOC 02.6 asks for ("business-configurable, not hard-coded"), so this lane READS those rows
 * rather than working anything out for itself. The chart leaves the formula blank; the org has
 * already answered it.
 *
 * Without sharing because the chain runs as a scheduled job and has to read a customer's tranches,
 * interest and booking whoever happens to own them.
 */
public without sharing class Case_DeedOfCancellation {

    public static final String CASE_TYPE = 'Deed of Cancellation';

    // The two steps a person takes. Each has a Task_Master__c record carrying the SAME text in
    // Task_Subject__c - that match is what puts a working Next Action button on the task.
    public static final String TASK_NOTICE = 'Serve the Notice of Termination';
    public static final String TASK_LETTER = 'Serve the Letter of Termination';
    public static final List<String> SEQUENCE = new List<String>{ TASK_NOTICE, TASK_LETTER };

    // The letters record themselves as completed tasks. They are history, not work: nobody is
    // meant to open them, and BRD DOC 04.7 says nobody may stop them either.
    public static final String LOG_FIRST = '1st Reminder letter sent';
    public static final String LOG_SECOND = '2nd Reminder letter sent';
    public static final String LOG_FINAL = 'Final Reminder letter sent';
    public static final String LOG_NOTICE = 'Notice of Termination sent';
    public static final String LOG_LETTER = 'Letter of Termination sent';

    public static final String ST_NEW            = 'New';
    public static final String ST_REMINDERS      = 'Reminders Running';
    public static final String ST_NOTICE_PENDING = 'Notice Pending';
    public static final String ST_NOTICE_SERVED  = 'Notice Served';
    public static final String ST_LETTER_PENDING = 'Letter Pending';
    public static final String ST_CLOSED         = 'Closed';

    public static final String CLOSED_PAID       = 'Payment confirmed';
    public static final String CLOSED_TERMINATED = 'Terminated - letter sent';

    // The tranche's own Status formula: Not Due / Unpaid / Partial Paid / Realized.
    private static final String TRANCHE_REALIZED = 'Realized';
    private static final String TRANCHE_PARTIAL  = 'Partial Paid';

    private static final List<String> ROLE_CS = new List<String>{
        'Executive_Customer_Service', 'Manager_Customer_Service' };
    private static final List<String> ROLE_LEGAL = new List<String>{ 'Head_Legal' };
    private static final List<String> ROLE_FINANCE = new List<String>{
        'Senior_Accountant_Financial_Accounting', 'Accounts_Executive' };

    /** Set while this class or the screen is writing, so our own saves do not re-enter. */
    public static Boolean suppressChaining = false;

    // ====================================================================================
    // THE WINDOWS
    // ====================================================================================
    /**
     * BRD DOC 04's own heading calls the windows "configurable", so they are read from the Case
     * Setting record rather than frozen here. The defaults are the chart's own figures, so an org
     * with no setting row behaves exactly as drawn.
     */
    private static Case_Setting__mdt settings {
        get {
            if (settings == null) {
                List<Case_Setting__mdt> found = [
                    SELECT Demand_Window_Days__c, Reminder_Window_Days__c, Notice_Window_Days__c
                    FROM Case_Setting__mdt WHERE DeveloperName = 'Default' LIMIT 1
                ];
                settings = found.isEmpty() ? new Case_Setting__mdt() : found[0];
            }
            return settings;
        }
        set;
    }

    public static Integer demandWindow() {
        return settings.Demand_Window_Days__c == null ? 14 : (Integer) settings.Demand_Window_Days__c;
    }
    public static Integer reminderWindow() {
        return settings.Reminder_Window_Days__c == null ? 7 : (Integer) settings.Reminder_Window_Days__c;
    }
    public static Integer noticeWindow() {
        return settings.Notice_Window_Days__c == null ? 30 : (Integer) settings.Notice_Window_Days__c;
    }

    // ====================================================================================
    // THE DAILY CHAIN
    // ====================================================================================
    /**
     * Called once a day for every tranche that has had a calling letter. Each tranche either opens
     * a ticket, moves one on, pauses one, or closes one - and most days, does nothing at all.
     */
    public static void processOverdueSchedules(List<Payment_Schedule__c> tranches) {
        if (tranches == null || tranches.isEmpty()) {
            return;
        }

        Set<Id> bookingIds = new Set<Id>();
        Set<Id> trancheIds = new Set<Id>();
        for (Payment_Schedule__c tranche : tranches) {
            if (tranche.Opportunity__c != null) {
                bookingIds.add(tranche.Opportunity__c);
                trancheIds.add(tranche.Id);
            }
        }
        if (bookingIds.isEmpty()) {
            return;
        }

        // Everything the chain reads, in three queries rather than three per tranche.
        Map<Id, Payment_Schedule__c> fullTranches = new Map<Id, Payment_Schedule__c>([
            SELECT Id, Name, Opportunity__c, Status__c, Due_Date__c, Pay_Date__c,
                   Demand_Letter_Sent__c, Demand_Letter_Sent_Date__c,
                   Total_Due_Amount__c, Total_Received_Amount__c, Total_Amount_Inclusive_Of_Tax__c,
                   Installment__c, Opportunity__r.Name, Opportunity__r.AccountId,
                   Opportunity__r.CS_Member__c, Opportunity__r.Account.Email__c,
                   Opportunity__r.Unit__c, Opportunity__r.StageName
            FROM Payment_Schedule__c WHERE Id IN :trancheIds WITH SYSTEM_MODE
        ]);
        // A sale the chain has already terminated is finished with: once the Letter of Termination
        // has gone (and the booking is cancelled by the Sale Order Cancellation that follows), no
        // new ticket may be raised for it. Only an OPEN ticket used to be looked for, so the night
        // after the terminating ticket closed, the whole reminder chain started again.
        Set<Id> terminated = new Set<Id>();
        for (Case done : [
            SELECT Opportunity__c FROM Case
            WHERE Opportunity__c IN :bookingIds AND Type = :CASE_TYPE AND Termination_Letter_Sent__c = true
            WITH SYSTEM_MODE
        ]) {
            terminated.add(done.Opportunity__c);
        }
        Map<Id, Decimal> interestByTranche = interestFor(trancheIds);

        Map<Id, Case> openByBooking = new Map<Id, Case>();
        for (Case open : [
            SELECT Id, CaseNumber, Status, Opportunity__c, AccountId, OwnerId, Email__c,
                   Payment_Schedule__c, Demand_Letter_Date__c, Outstanding_Principal__c,
                   Interest_Amount__c, Total_Demanded__c, Interest_Calculated_To__c,
                   First_Reminder_Sent_On__c, Second_Reminder_Sent_On__c, Final_Reminder_Sent_On__c,
                   Legal_Notified_On__c, Notice_Served_On__c, Letter_Served_On__c,
                   Chain_Paused_On__c, Termination_Letter_Sent__c
            FROM Case
            WHERE Opportunity__c IN :bookingIds AND Type = :CASE_TYPE AND Status != :ST_CLOSED
            WITH SYSTEM_MODE ORDER BY CreatedDate
        ]) {
            // BRD DOC 03.3 - ONE ticket serves the whole chain. Where a booking has somehow
            // collected more than one, the oldest is the real one and the rest are left alone.
            if (!openByBooking.containsKey(open.Opportunity__c)) {
                openByBooking.put(open.Opportunity__c, open);
            }
        }

        Id csFallback = userForRoles(ROLE_CS);
        Id legalUser  = userForRoles(ROLE_LEGAL);

        List<Case> toOpen = new List<Case>();
        Set<Id> clmReminders = new Set<Id>();
        List<Case> toStamp = new List<Case>();
        List<Task> toLog = new List<Task>();
        List<Task> toRaise = new List<Task>();
        List<Messaging.SingleEmailMessage> letters = new List<Messaging.SingleEmailMessage>();
        Map<Id, Id> tellLegal = new Map<Id, Id>();
        Set<Id> closing = new Set<Id>();
        Set<Id> handled = new Set<Id>();
        Set<Id> openingFor = new Set<Id>();

        for (Id trancheId : trancheIds) {
            Payment_Schedule__c tranche = fullTranches.get(trancheId);
            if (tranche == null || tranche.Demand_Letter_Sent__c != true
                    || tranche.Demand_Letter_Sent_Date__c == null) {
                continue;
            }
            if (terminated.contains(tranche.Opportunity__c)
                    || tranche.Opportunity__r?.StageName == 'Cancelled') {
                continue;
            }
            Case ticket = openByBooking.get(tranche.Opportunity__c);
            // BRD DOC 09.6 - the ticket belongs to the tranche that raised it. Another tranche of the
            // same booking must not close it by being paid, or move it on by being late: it waits
            // until this ticket is closed and then raises its own. Each ticket is also written once
            // per run, as two tranches of one booking used to put the same Case in the update twice.
            if (ticket != null) {
                if (ticket.Payment_Schedule__c != null && ticket.Payment_Schedule__c != trancheId) {
                    continue;
                }
                if (handled.contains(ticket.Id)) {
                    continue;
                }
                handled.add(ticket.Id);
            }
            Decimal interest = interestByTranche.containsKey(trancheId)
                ? interestByTranche.get(trancheId) : 0;
            Decimal principal = tranche.Total_Due_Amount__c == null ? 0 : tranche.Total_Due_Amount__c;
            String trancheStatus = tranche.Status__c;

            // ------------------------------------------------------------ PAID (DOC 09)
            // The five green arrows on the chart all run here. Paying closes the ticket wherever it
            // has got to, and stops everything still queued.
            if (trancheStatus == TRANCHE_REALIZED) {
                if (ticket != null) {
                    toStamp.add(new Case(Id = ticket.Id,
                        Status = ST_CLOSED,
                        Closed_Because__c = CLOSED_PAID,
                        Payment_Confirmed_On__c = tranche.Pay_Date__c == null
                            ? Date.today() : tranche.Pay_Date__c,
                        Outstanding_Principal__c = 0,
                        Interest_Amount__c = interest,
                        Total_Demanded__c = 0,
                        Interest_Calculated_To__c = Date.today(),
                        Chain_Paused_On__c = null,
                        Chain_Paused_Reason__c = null));
                    closing.add(ticket.Id);
                }
                continue;
            }

            // ------------------------------------------------------------ PART PAID (DOC 01.7)
            // A part payment STOPS the chain and reduces the balance, while interest carries on
            // against what is left. The ticket stays open and stays where it is.
            if (trancheStatus == TRANCHE_PARTIAL) {
                if (ticket != null) {
                    toStamp.add(new Case(Id = ticket.Id,
                        Outstanding_Principal__c = principal,
                        Interest_Amount__c = interest,
                        Total_Demanded__c = principal + interest,
                        Interest_Calculated_To__c = Date.today(),
                        Chain_Paused_On__c = ticket.Chain_Paused_On__c == null
                            ? Date.today() : ticket.Chain_Paused_On__c,
                        Chain_Paused_Reason__c = ('A part payment has been received, so the reminder '
                            + 'chain is held. ' + money(principal) + ' is still outstanding and '
                            + 'interest continues on that balance.').left(255)));
                }
                continue;
            }

            Integer sinceDemand = tranche.Demand_Letter_Sent_Date__c.daysBetween(Date.today());

            // ------------------------------------------------------------ DEFAULT (DOC 01, 03, 04)
            if (ticket == null) {
                if (sinceDemand < demandWindow()) {
                    continue;                    // still inside the 14 days - nothing exists yet
                }
                if (!openingFor.add(tranche.Opportunity__c)) {
                    continue;                    // one ticket per booking: a later tranche waits its turn
                }
                Case raised = new Case(
                    Type = CASE_TYPE,
                    Subject = 'Payment default - ' + bookingName(tranche)
                        + ' (' + trancheName(tranche) + ')',
                    Status = ST_NEW,
                    Opportunity__c = tranche.Opportunity__c,
                    AccountId = tranche.Opportunity__r == null ? null : tranche.Opportunity__r.AccountId,
                    Unit__c = tranche.Opportunity__r == null ? null : tranche.Opportunity__r.Unit__c,
                    Payment_Schedule__c = tranche.Id,
                    Demand_Letter_Date__c = tranche.Demand_Letter_Sent_Date__c,
                    Outstanding_Principal__c = principal,
                    Interest_Amount__c = interest,
                    Total_Demanded__c = principal + interest,
                    Interest_Calculated_To__c = Date.today(),
                    First_Reminder_Sent_On__c = Date.today(),
                    OwnerId = csOfficer(tranche, csFallback),
                    Description = 'Raised automatically: the ' + demandWindow() + '-day window from '
                        + 'the tranche calling letter of '
                        + tranche.Demand_Letter_Sent_Date__c.format() + ' lapsed unpaid.'
                );
                toOpen.add(raised);
                continue;
            }

            // ------------------------------------------------------------ the ticket is open
            Case stamp = new Case(Id = ticket.Id,
                Outstanding_Principal__c = principal,
                Interest_Amount__c = interest,
                Total_Demanded__c = principal + interest,
                Interest_Calculated_To__c = Date.today());
            // A chain paused by a part payment restarts when the balance goes unpaid again.
            if (ticket.Chain_Paused_On__c != null) {
                stamp.Chain_Paused_On__c = null;
                stamp.Chain_Paused_Reason__c = null;
            }
            Decimal demanded = principal + interest;

            // ---- 1st -> 2nd reminder (DOC 05)
            if (ticket.First_Reminder_Sent_On__c != null && ticket.Second_Reminder_Sent_On__c == null
                    && lapsed(ticket.First_Reminder_Sent_On__c, reminderWindow())) {
                stamp.Second_Reminder_Sent_On__c = Date.today();
                stamp.Status = ST_REMINDERS;
                toLog.add(letterLog(ticket.Id, ticket.OwnerId, LOG_SECOND, principal, interest));
                // The letter itself is the team's CLM template, generated and emailed after this
                // run by CaseReminderLetters (which falls back to the plain letter if it cannot).
                clmReminders.add(ticket.Id);
            }
            // ---- 2nd -> final reminder (DOC 06)
            else if (ticket.Second_Reminder_Sent_On__c != null && ticket.Final_Reminder_Sent_On__c == null
                    && lapsed(ticket.Second_Reminder_Sent_On__c, reminderWindow())) {
                stamp.Final_Reminder_Sent_On__c = Date.today();
                stamp.Status = ST_REMINDERS;
                toLog.add(letterLog(ticket.Id, ticket.OwnerId, LOG_FINAL, principal, interest));
                clmReminders.add(ticket.Id);
            }
            // ---- final reminder lapses -> tell Legal, ask CS for the Notice (DOC 06.4, DOC 07)
            else if (ticket.Final_Reminder_Sent_On__c != null && ticket.Legal_Notified_On__c == null
                    && lapsed(ticket.Final_Reminder_Sent_On__c, reminderWindow())) {
                stamp.Legal_Notified_On__c = System.now();
                stamp.Status = ST_NOTICE_PENDING;
                tellLegal.put(ticket.Id, legalUser);
                toRaise.add(new Task(
                    Subject = TASK_NOTICE,
                    Status = 'Not Started',
                    Priority = 'High',
                    ActivityDate = Date.today().addDays(2),
                    WhatId = ticket.Id,
                    OwnerId = ticket.OwnerId,
                    Description = 'All three reminders have lapsed on ' + bookingName(tranche)
                        + ' and ' + money(demanded) + ' is outstanding.\n\n'
                        + 'Legal has been told. The Notice of Termination is ready for you, and it '
                        + 'is NOT sent automatically - use Next Action and choose:\n\n'
                        + '  SEND  - the notice goes to the customer and a '
                        + noticeWindow() + '-day window starts.\n'
                        + '  HOLD  - you wait, and say why. A hold does not stop the interest or '
                        + 'the clock; it records that somebody decided to wait.\n\n'
                        + 'If the customer pays before you act, this ticket closes itself.'
                ));
            }
            // ---- notice served, window lapses -> ask CS for the Letter (DOC 08)
            else if (ticket.Notice_Served_On__c != null && ticket.Letter_Served_On__c == null
                    && lapsed(ticket.Notice_Served_On__c, noticeWindow())
                    && ticket.Status != ST_LETTER_PENDING) {
                stamp.Status = ST_LETTER_PENDING;
                toRaise.add(new Task(
                    Subject = TASK_LETTER,
                    Status = 'Not Started',
                    Priority = 'High',
                    ActivityDate = Date.today().addDays(2),
                    WhatId = ticket.Id,
                    OwnerId = ticket.OwnerId,
                    Description = 'The ' + noticeWindow() + ' days since the Notice of Termination '
                        + 'have passed and ' + money(demanded) + ' is still outstanding.\n\n'
                        + 'The Letter of Termination is ready for you, with the same two choices:\n\n'
                        + '  SEND  - the sale is terminated. This ticket closes and the booking '
                        + 'becomes ready for a Sale Order Cancellation, which has its own '
                        + 'approvals before any money moves.\n'
                        + '  HOLD  - you wait, and say why.\n\n'
                        + 'A confirmed payment still closes this ticket instead.'
                ));
            }
            toStamp.add(stamp);
        }

        // ------------------------------------------------------------------ write it all down
        Boolean was = suppressChaining;
        suppressChaining = true;
        try {
            if (!toOpen.isEmpty()) {
                Database.insert(toOpen, AccessLevel.SYSTEM_MODE);
                for (Case raised : toOpen) {
                    Payment_Schedule__c tranche = fullTranches.get(raised.Payment_Schedule__c);
                    toLog.add(letterLog(raised.Id, raised.OwnerId, LOG_FIRST,
                        raised.Outstanding_Principal__c, raised.Interest_Amount__c));
                    letters.add(reminderLetter(raised, tranche, '1st Reminder',
                        raised.Outstanding_Principal__c, raised.Interest_Amount__c));
                    notify('Payment default - ticket raised',
                        raised.CaseNumber + ' has opened on ' + bookingName(tranche) + '. The '
                            + demandWindow() + '-day window lapsed unpaid and the 1st reminder has '
                            + 'gone out.', raised.Id, raised.OwnerId);
                }
            }
            if (!toStamp.isEmpty()) {
                Database.update(toStamp, AccessLevel.SYSTEM_MODE);
            }
            // The team's reminder templates read the sent dates off the tranche
            if (!clmReminders.isEmpty()) {
                CaseClmDocuments.syncTrancheDates(clmReminders);
            }
            if (!closing.isEmpty()) {
                withdrawOpenTasks(closing);
            }
            if (!toLog.isEmpty()) {
                Database.insert(toLog, AccessLevel.SYSTEM_MODE);
            }
            if (!toRaise.isEmpty()) {
                Database.insert(toRaise, AccessLevel.SYSTEM_MODE);
                for (Task raised : toRaise) {
                    notify('Action needed on a termination', 'You have been assigned: '
                        + raised.Subject, raised.WhatId, raised.OwnerId);
                }
            }
        } finally {
            suppressChaining = was;
        }

        for (Id caseId : tellLegal.keySet()) {
            notify('Termination chain reached Legal',
                'All three reminders have lapsed on this ticket. It is now with Customer Service '
                    + 'for the Notice of Termination, and you have visibility of it from here on.',
                caseId, tellLegal.get(caseId));
        }
        send(letters);
    }

    private static Boolean lapsed(Date sentOn, Integer days) {
        return sentOn != null && sentOn.addDays(days) <= Date.today();
    }

    /**
     * What the customer owes in interest, from the rows the daily interest engine has already
     * written. Waived rows are excluded, which is what the waiver is for.
     */
    private static Map<Id, Decimal> interestFor(Set<Id> trancheIds) {
        Map<Id, Decimal> byTranche = new Map<Id, Decimal>();
        if (trancheIds.isEmpty()) {
            return byTranche;
        }
        for (AggregateResult row : [
            SELECT Payment_Schedule__c tranche, SUM(Late_Interest_Amount__c) total
            FROM Late_Interest__c
            WHERE Payment_Schedule__c IN :trancheIds AND Waived_Off__c = false
            WITH SYSTEM_MODE GROUP BY Payment_Schedule__c
        ]) {
            Decimal total = (Decimal) row.get('total');
            byTranche.put((Id) row.get('tranche'), total == null ? 0 : total.setScale(2));
        }
        return byTranche;
    }

    /** DOC 09.5 - anything queued is withdrawn on closure and never sent afterwards. */
    private static void withdrawOpenTasks(Set<Id> caseIds) {
        List<Task> open = [
            SELECT Id, Status, Description FROM Task
            WHERE WhatId IN :caseIds AND Subject IN :SEQUENCE
              AND Status != 'Completed' AND Status != 'Closed'
            WITH SYSTEM_MODE
        ];
        if (open.isEmpty()) {
            return;
        }
        for (Task t : open) {
            t.Status = 'Completed';
            t.Description = (String.isBlank(t.Description) ? '' : t.Description)
                + '\n\n--- Withdrawn ' + Date.today().format() + ' ---\n'
                + 'The customer paid, so this step was never taken and the letter was never sent.';
        }
        Database.update(open, AccessLevel.SYSTEM_MODE);
    }

    // ====================================================================================
    // NOBODY CLOSES ONE OF THESE BY HAND  (DOC 03.5, DOC 09.4)
    // ====================================================================================
    /**
     * The ticket cannot be closed manually while a balance is outstanding. Closure belongs to the
     * chain: it happens when Finance confirms the payment, or when the Letter of Termination goes.
     */
    public static void guardManualClosure(List<Case> newCases, Map<Id, Case> oldMap) {
        if (suppressChaining || oldMap == null) {
            return;
        }
        for (Case record : newCases) {
            if (record.Type != CASE_TYPE) {
                continue;
            }
            Case before = oldMap.get(record.Id);
            if (before == null || before.Status == ST_CLOSED || record.Status != ST_CLOSED) {
                continue;
            }
            if (String.isBlank(record.Closed_Because__c)) {
                record.addError('A Deed of Cancellation ticket closes itself - when Finance '
                    + 'confirms the payment, or when the Letter of Termination is sent. It cannot '
                    + 'be closed by hand while a balance is outstanding (BRD DOC 03.5). Use Next '
                    + 'Action on the open task, or wait for the payment to be confirmed.');
            }
        }
    }

    // ====================================================================================
    // THE LETTERS
    // ====================================================================================
    /**
     * Every reminder states the principal, the interest to its own send date and the total
     * (BRD DOC 04.6), with the interest shown separately from the principal (DOC 02.4). The old
     * version of this lane sent a bare "please settle your overdue schedule" with no figures at
     * all, and fell back to a developer's personal gmail address when the ticket had no email.
     */
    /**
     * The plain 2nd / Final reminder, for a ticket whose CLM letter could not be generated
     * (CaseReminderLetters). Sent at once; true when it went.
     */
    public static Boolean sendPlainReminder(Id caseId, Boolean isFinal) {
        List<Case> found = [
            SELECT Id, CaseNumber, Email__c, OwnerId, Payment_Schedule__c,
                   Outstanding_Principal__c, Interest_Amount__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        if (found.isEmpty() || found[0].Payment_Schedule__c == null) {
            return false;
        }
        List<Payment_Schedule__c> tranche = [
            SELECT Id, Name, Opportunity__c, Opportunity__r.Name, Opportunity__r.Account.Email__c
            FROM Payment_Schedule__c WHERE Id = :found[0].Payment_Schedule__c WITH SYSTEM_MODE LIMIT 1
        ];
        Messaging.SingleEmailMessage letter = reminderLetter(found[0], tranche.isEmpty() ? null : tranche[0],
            isFinal ? 'Final Reminder' : '2nd Reminder',
            found[0].Outstanding_Principal__c, found[0].Interest_Amount__c);
        if (letter == null) {
            return false;
        }
        send(new List<Messaging.SingleEmailMessage>{ letter });
        return CaseClmDocuments.refusalFor(caseId) == null;
    }

    private static Messaging.SingleEmailMessage reminderLetter(Case ticket,
            Payment_Schedule__c tranche, String stage, Decimal principal, Decimal interest) {
        String to = recipient(ticket, tranche);
        if (String.isBlank(to)) {
            return null;
        }
        Decimal total = (principal == null ? 0 : principal) + (interest == null ? 0 : interest);
        String closing = stage == 'Final Reminder'
            ? 'This is the FINAL reminder. If the amount is not settled within '
              + reminderWindow() + ' days, this matter passes to our Legal team and termination '
              + 'proceedings will begin.'
            : 'Please settle the amount within ' + reminderWindow() + ' days of this letter.';

        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(new List<String>{ to });
        mail.setSubject(stage + ' - overdue payment on ' + bookingName(tranche)
            + ' - John Keells Properties');
        mail.setPlainTextBody(
            'Dear Customer,\n\n'
            + 'This is the ' + stage + ' regarding the overdue payment on ' + bookingName(tranche)
            + ' (' + trancheName(tranche) + ').\n\n'
            + 'Outstanding principal : ' + money(principal) + '\n'
            + 'Accrued interest      : ' + money(interest) + '\n'
            + 'Total due             : ' + money(total) + '\n\n'
            + 'The interest is calculated to ' + Date.today().format()
            + ' and continues to accrue daily until the payment is confirmed.\n\n'
            + closing + '\n\n'
            + 'If you have already paid, please disregard this letter - the matter closes itself '
            + 'once your payment is confirmed.\n\n'
            + 'John Keells Properties');
        mail.setWhatId(ticket.Id);
        mail.setSaveAsActivity(false);
        return mail;
    }

    public static Messaging.SingleEmailMessage terminationLetter(Case ticket,
            Payment_Schedule__c tranche, Boolean isTheLetter) {
        String to = recipient(ticket, tranche);
        if (String.isBlank(to)) {
            return null;
        }
        String heading = isTheLetter ? 'Letter of Termination' : 'Notice of Termination';
        String body = isTheLetter
            ? 'Despite the notice served on '
              + (ticket.Notice_Served_On__c == null ? 'you' : ticket.Notice_Served_On__c.format())
              + ', the outstanding amount has not been settled. This letter terminates the sale '
              + 'agreement.\n\nThe cancellation of your sale order and the treatment of amounts '
              + 'already paid will be dealt with separately, and we will write to you about it.'
            : 'The outstanding amount on your booking has not been settled despite three reminders. '
              + 'This notice is served under the terms of your agreement.\n\nYou have '
              + noticeWindow() + ' days from the date of this notice to settle the amount in full. '
              + 'If it is settled within that time, no further action is taken.';

        // Served from the Next Action screen with the team's CLM document, the PDF goes with the
        // team's document email instead (DeedOfCancellationController.sendServed) - this message
        // is then only read for its address.

        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(new List<String>{ to });
        mail.setSubject(heading + ' - ' + bookingName(tranche) + ' - John Keells Properties');
        mail.setPlainTextBody(
            'Dear Customer,\n\n' + body + '\n\n'
            + 'Outstanding principal : ' + money(ticket.Outstanding_Principal__c) + '\n'
            + 'Accrued interest      : ' + money(ticket.Interest_Amount__c) + '\n'
            + 'Total due             : ' + money(ticket.Total_Demanded__c) + '\n\n'
            + 'John Keells Properties');
        mail.setWhatId(ticket.Id);
        mail.setSaveAsActivity(false);
        return mail;
    }

    /**
     * Where the letter goes. The ticket's own email first, then the customer's account. There is
     * deliberately NO hardcoded fallback: a letter demanding money from the wrong person is worse
     * than a letter that did not go, and an undeliverable one bells Customer Service instead.
     */
    private static String recipient(Case ticket, Payment_Schedule__c tranche) {
        if (ticket != null && String.isNotBlank(ticket.Email__c)) {
            return ticket.Email__c;
        }
        if (tranche != null && tranche.Opportunity__r != null
                && tranche.Opportunity__r.Account != null
                && String.isNotBlank(tranche.Opportunity__r.Account.Email__c)) {
            return tranche.Opportunity__r.Account.Email__c;
        }
        return null;
    }

    public static void send(List<Messaging.SingleEmailMessage> letters) {
        List<Messaging.SingleEmailMessage> real = new List<Messaging.SingleEmailMessage>();
        for (Messaging.SingleEmailMessage letter : letters) {
            if (letter != null) {
                real.add(letter);
            }
        }
        if (real.isEmpty() || Test.isRunningTest()) {
            return;
        }
        try {
            PartnerEmailSender.apply(real);          // the org-wide "JKP Support" sender
            List<Messaging.SendEmailResult> results = Messaging.sendEmail(real, false);
            for (Integer at = 0; at < results.size() && at < real.size(); at++) {
                CaseClmDocuments.noteResults(real[at].getWhatId(),
                    new List<Messaging.SendEmailResult>{ results[at] });
            }
        } catch (Exception couldNotSend) {
            for (Messaging.SingleEmailMessage letter : real) {
                CaseClmDocuments.noteRefusal(letter.getWhatId(), couldNotSend.getMessage());
            }
            System.debug(LoggingLevel.ERROR,
                'Dunning letters were not sent: ' + couldNotSend.getMessage());
        }
    }

    private static Task letterLog(Id caseId, Id ownerId, String subject,
                                  Decimal principal, Decimal interest) {
        return new Task(
            Subject = subject,
            Status = 'Completed',
            Priority = 'Normal',
            ActivityDate = Date.today(),
            WhatId = caseId,
            OwnerId = ownerId,
            Description = 'Sent automatically. Principal ' + money(principal)
                + ', interest ' + money(interest) + ', total '
                + money((principal == null ? 0 : principal) + (interest == null ? 0 : interest))
                + ' as at ' + Date.today().format() + '.'
        );
    }

    // ====================================================================================
    // SMALL THINGS
    // ====================================================================================
    public static Id csOfficer(Payment_Schedule__c tranche, Id fallback) {
        if (tranche != null && tranche.Opportunity__r != null
                && tranche.Opportunity__r.CS_Member__c != null) {
            return tranche.Opportunity__r.CS_Member__c;
        }
        return fallback != null ? fallback : UserInfo.getUserId();
    }

    public static String bookingName(Payment_Schedule__c tranche) {
        if (tranche != null && tranche.Opportunity__r != null
                && String.isNotBlank(tranche.Opportunity__r.Name)) {
            return tranche.Opportunity__r.Name;
        }
        return 'this booking';
    }

    public static String trancheName(Payment_Schedule__c tranche) {
        if (tranche == null) {
            return 'the unpaid tranche';
        }
        return String.isBlank(tranche.Name) ? 'the unpaid tranche' : tranche.Name;
    }

    public static String money(Decimal amount) {
        return amount == null ? '-' : amount.setScale(2).format();
    }

    public static Id userForRoles(List<String> roleDeveloperNames) {
        for (String roleName : roleDeveloperNames) {
            Id found = Case_DeedOfAssignment.getUserByRole(roleName);
            if (found != null) {
                return found;
            }
        }
        return null;
    }

    public static Id financeUser() {
        return userForRoles(ROLE_FINANCE);
    }

    public static Id legalUser() {
        return userForRoles(ROLE_LEGAL);
    }

    public static void notify(String title, String body, Id targetId, Id recipientId) {
        Case_DeedOfAssignment.sendBellNotification(title, body, targetId, recipientId);
    }
}