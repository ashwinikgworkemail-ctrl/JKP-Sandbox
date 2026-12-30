/**
 * The one Next Action screen of the Deed of Cancellation lane (BRD DOC 07, DOC 08).
 *
 * The lane has only two moments a person acts, and they are the same shape as each other: the
 * Notice of Termination and then, thirty days later, the Letter of Termination. Each is SERVED or
 * HELD, and a hold needs a reason. Everything before them - three reminders on a seven-day cadence
 * - is automatic and cannot be stopped by anybody (DOC 04.7), which is why there is no screen for
 * it.
 *
 * A hold is NOT a reprieve. BRD DOC 07.5 is explicit that it stops neither the interest nor the
 * clock; it records that somebody looked at an escalation and decided to wait, and why. The screen
 * says so in those words, because an officer who thinks a hold protects the customer will use it
 * wrongly.
 *
 * Without sharing for the same reason the engine is: the ticket is worked by Customer Service but
 * reads the customer's tranches, interest and booking.
 */
public without sharing class DeedOfCancellationController {

    public class ChainView {
        @AuraEnabled public Id caseId;
        @AuraEnabled public String caseNumber;
        @AuraEnabled public String status;
        @AuraEnabled public String openStep;
        @AuraEnabled public Boolean isCancellationLane = false;

        @AuraEnabled public String customer;
        @AuraEnabled public String bookingName;
        @AuraEnabled public String unitName;
        @AuraEnabled public String trancheName;
        @AuraEnabled public String customerEmail;

        // the money, principal and interest always apart (DOC 02.4)
        @AuraEnabled public Decimal principal;
        @AuraEnabled public Decimal interest;
        @AuraEnabled public Decimal total;
        @AuraEnabled public Date interestTo;

        // the chain so far
        @AuraEnabled public Date demandLetterDate;
        @AuraEnabled public Date firstReminder;
        @AuraEnabled public Date secondReminder;
        @AuraEnabled public Date finalReminder;
        @AuraEnabled public Datetime legalNotified;
        @AuraEnabled public Date noticeServed;
        @AuraEnabled public Date noticeHeld;
        @AuraEnabled public String noticeHoldReason;
        @AuraEnabled public Date letterServed;
        @AuraEnabled public Date letterHeld;
        @AuraEnabled public String letterHoldReason;
        @AuraEnabled public Date chainPaused;
        @AuraEnabled public String chainPausedReason;
        @AuraEnabled public Integer noticeWindowDays;
        @AuraEnabled public Integer daysLeftOnNotice;
        @AuraEnabled public String closedBecause;
    }

    // ====================================================================================
    // LOADING
    // ====================================================================================
    @AuraEnabled
    public static ChainView load(String recordId) {
        Id caseId = resolveCaseId(recordId);
        if (caseId == null) {
            throw problem('This screen could not work out which ticket it belongs to.');
        }
        Case record = ticket(caseId);
        if (record == null) {
            throw problem('That ticket could not be read.');
        }

        ChainView view = new ChainView();
        view.caseId = record.Id;
        view.caseNumber = record.CaseNumber;
        view.status = record.Status;
        view.isCancellationLane = (record.Type == Case_DeedOfCancellation.CASE_TYPE);
        view.customer = record.Account == null ? null : record.Account.Name;
        view.bookingName = record.Opportunity__r == null ? null : record.Opportunity__r.Name;
        view.unitName = record.Unit__r == null ? null : record.Unit__r.Unit_Name_Code__c;
        view.customerEmail = record.Email__c;
        view.trancheName = record.Payment_Schedule__r == null
            ? null : record.Payment_Schedule__r.Name;

        view.principal  = record.Outstanding_Principal__c;
        view.interest   = record.Interest_Amount__c;
        view.total      = record.Total_Demanded__c;
        view.interestTo = record.Interest_Calculated_To__c;

        view.demandLetterDate = record.Demand_Letter_Date__c;
        view.firstReminder    = record.First_Reminder_Sent_On__c;
        view.secondReminder   = record.Second_Reminder_Sent_On__c;
        view.finalReminder    = record.Final_Reminder_Sent_On__c;
        view.legalNotified    = record.Legal_Notified_On__c;
        view.noticeServed     = record.Notice_Served_On__c;
        view.noticeHeld       = record.Notice_Held_On__c;
        view.noticeHoldReason = record.Notice_Hold_Reason__c;
        view.letterServed     = record.Letter_Served_On__c;
        view.letterHeld       = record.Letter_Held_On__c;
        view.letterHoldReason = record.Letter_Hold_Reason__c;
        view.chainPaused      = record.Chain_Paused_On__c;
        view.chainPausedReason = record.Chain_Paused_Reason__c;
        view.closedBecause    = record.Closed_Because__c;

        view.noticeWindowDays = Case_DeedOfCancellation.noticeWindow();
        if (record.Notice_Served_On__c != null && record.Letter_Served_On__c == null) {
            Date due = record.Notice_Served_On__c.addDays(view.noticeWindowDays);
            view.daysLeftOnNotice = Date.today().daysBetween(due);
        }
        if (view.isCancellationLane) {
            view.openStep = openStepOf(caseId);
        }
        return view;
    }

    private static Case ticket(Id caseId) {
        List<Case> found = [
            SELECT Id, CaseNumber, Type, Status, OwnerId, AccountId, Account.Name, Email__c,
                   Opportunity__c, Opportunity__r.Name, Opportunity__r.AccountId,
                   Opportunity__r.CS_Member__c, Opportunity__r.Account.Email__c,
                   Unit__c, Unit__r.Unit_Name_Code__c,
                   Payment_Schedule__c, Payment_Schedule__r.Name,
                   Payment_Schedule__r.Status__c,
                   Payment_Schedule__r.Opportunity__c, Payment_Schedule__r.Opportunity__r.Name,
                   Demand_Letter_Date__c, Outstanding_Principal__c, Interest_Amount__c,
                   Total_Demanded__c, Interest_Calculated_To__c,
                   First_Reminder_Sent_On__c, Second_Reminder_Sent_On__c, Final_Reminder_Sent_On__c,
                   Legal_Notified_On__c, Notice_Served_On__c, Notice_Held_On__c,
                   Notice_Hold_Reason__c, Letter_Served_On__c, Letter_Held_On__c,
                   Letter_Hold_Reason__c, Chain_Paused_On__c, Chain_Paused_Reason__c,
                   Payment_Confirmed_On__c, Closed_Because__c, Termination_Letter_Sent__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    private static String openStepOf(Id caseId) {
        Set<String> open = new Set<String>();
        for (Task t : [
            SELECT Subject FROM Task
            WHERE WhatId = :caseId AND Subject IN :Case_DeedOfCancellation.SEQUENCE
              AND Status != 'Completed' AND Status != 'Closed'
            WITH SYSTEM_MODE
        ]) {
            open.add(t.Subject);
        }
        for (String step : Case_DeedOfCancellation.SEQUENCE) {
            if (open.contains(step)) {
                return step;
            }
        }
        return null;
    }

    // ====================================================================================
    // HOLD  (DOC 07.4, 07.5, 08.2)
    // ====================================================================================
    /**
     * Records that Customer Service looked at this escalation and chose to wait. The task STAYS
     * OPEN - a hold is not a decision taken, it is one deferred - and nothing about the clock or
     * the interest changes.
     */
    @AuraEnabled
    public static Id hold(String recordId, String reason) {
        Id caseId = resolveCaseId(recordId);
        String step = openStepOf(caseId);
        if (String.isBlank(step)) {
            throw problem('There is no open step on this ticket to hold.');
        }
        if (String.isBlank(reason) || reason.trim().length() < 3) {
            throw problem('A hold needs a reason - BRD DOC 07.5 makes it mandatory. Say why you '
                + 'are waiting, so whoever picks this up next knows.');
        }
        Case stamp = new Case(Id = caseId);
        if (step == Case_DeedOfCancellation.TASK_NOTICE) {
            stamp.Notice_Held_On__c = Date.today();
            stamp.Notice_Hold_Reason__c = reason.trim().left(255);
        } else {
            stamp.Letter_Held_On__c = Date.today();
            stamp.Letter_Hold_Reason__c = reason.trim().left(255);
        }
        write(stamp);
        noteOnTask(caseId, step, 'HELD ' + Date.today().format() + ' by ' + UserInfo.getName()
            + '\n' + reason.trim()
            + '\n(The interest and the clock are unaffected - BRD DOC 07.5.)');
        return caseId;
    }

    // ====================================================================================
    // SERVE  (DOC 07, DOC 08)
    // ====================================================================================
    /**
     * Sends whichever of the two is open. Serving the Notice starts the 30-day window; serving the
     * Letter ends the lane and hands the booking to the Sale Order Cancellation route.
     */
    @AuraEnabled
    public static Id serve(String recordId, String remarks, String dgpId) {
        Id caseId = resolveCaseId(recordId);
        String step = openStepOf(caseId);
        if (String.isBlank(step)) {
            throw problem('There is no open step on this ticket. Either it has been dealt with, or '
                + 'the customer has paid and it closed itself - refresh to see.');
        }
        Case record = ticket(caseId);
        if (record == null) {
            throw problem('That ticket could not be read.');
        }
        // A ticket whose tranche has been settled in the meantime must not have a letter sent
        // against it. The daily chain would close it, but a person may be here first.
        if (record.Payment_Schedule__r != null
                && record.Payment_Schedule__r.Status__c == 'Realized') {
            throw problem('This tranche has been settled, so nothing should be sent. The ticket '
                + 'closes itself on the next run - refresh it in a moment.');
        }

        // With the team's CLM notice / letter: the PDF is filed in the ticket's folder first -
        // callouts before anything is written - and the email carries that same PDF. If the email
        // is refused, nothing is served and the step stays open.
        CaseClmDocuments.Filing filing;
        if (String.isNotBlank(dgpId)) {
            try {
                filing = CaseClmDocuments.prepare(caseId, dgpId, CaseClmDocuments.FOLDER_LETTERS);
            } catch (Exception e) {
                throw problem(plainly(e));
            }
        }

        Savepoint before = Database.setSavepoint();
        try {
            if (filing != null) {
                CaseClmDocuments.commitFiling(filing);
            }
            Id served = step == Case_DeedOfCancellation.TASK_NOTICE
                ? serveNotice(record, remarks)
                : serveLetter(record, remarks);
            if (filing != null) {
                CaseClmDocuments.failIfRefused(caseId);
                CaseClmDocuments.discardGenerated(caseId, dgpId);
            }
            return served;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    private static Id serveNotice(Case record, String remarks) {
        write(new Case(Id = record.Id,
            Notice_Served_On__c = Date.today(),
            Status = Case_DeedOfCancellation.ST_NOTICE_SERVED));
        closeStep(record.Id, Case_DeedOfCancellation.TASK_NOTICE, remarks);

        record.Notice_Served_On__c = Date.today();
        sendServed(record, Case_DeedOfCancellation.terminationLetter(record, trancheOf(record), false),
            CaseClmDocuments.KEY_NOTICE);

        Case_DeedOfCancellation.notify('Notice of Termination served',
            record.CaseNumber + ' - the notice has gone to the customer. They have '
                + Case_DeedOfCancellation.noticeWindow() + ' days to settle '
                + Case_DeedOfCancellation.money(record.Total_Demanded__c) + '.',
            record.Id, Case_DeedOfCancellation.legalUser());
        return record.Id;
    }

    /**
     * BRD DOC 08.3 - sending the Letter of Termination is the point the case is ready for the
     * after-SPA Sale Order Cancellation route. So this closes the dunning ticket and RAISES that
     * one; it does not cancel anything itself. The cancellation lane has its own approvals, its own
     * refund letter and its own resale gate before a rupee moves.
     */
    private static Id serveLetter(Case record, String remarks) {
        write(new Case(Id = record.Id,
            Letter_Served_On__c = Date.today(),
            Termination_Letter_Sent__c = true,
            Status = Case_DeedOfCancellation.ST_CLOSED,
            Closed_Because__c = Case_DeedOfCancellation.CLOSED_TERMINATED));
        closeStep(record.Id, Case_DeedOfCancellation.TASK_LETTER, remarks);

        record.Letter_Served_On__c = Date.today();
        sendServed(record, Case_DeedOfCancellation.terminationLetter(record, trancheOf(record), true),
            CaseClmDocuments.KEY_LETTER);

        Id cancellationId = raiseCancellation(record);
        Case_DeedOfCancellation.notify('Letter of Termination sent',
            record.CaseNumber + ' is terminated and closed. A Sale Order Cancellation ticket has '
                + 'been raised against the booking - it needs the signed customer refund letter '
                + 'before it can go anywhere.',
            cancellationId == null ? record.Id : cancellationId,
            Case_DeedOfCancellation.legalUser());
        return record.Id;
    }

    /**
     * Raises the Sale Order Cancellation ticket. Status and the approval fields are deliberately
     * left alone: that lane opens its own ticket New with its own intake task, works the route out
     * from the booking, and submits the right approval chain when that task closes. Setting them
     * here would jump the step where the signed refund letter is collected.
     */
    private static void sendServed(Case record, Messaging.SingleEmailMessage letter, String configKey) {
        if (CaseClmDocuments.hasAttachment(record.Id)) {
            // Served with the generated notice / letter: the team's document email carries it, to
            // the address the lane would have written to. A refusal keeps the step open.
            if (letter == null) {
                CaseClmDocuments.noteRefusal(record.Id,
                    'there is no email address on the ticket or the customer\'s account');
                return;
            }
            List<CaseClmDocuments.Recipient> to = new List<CaseClmDocuments.Recipient>();
            for (String address : letter.getToAddresses()) {
                to.add(new CaseClmDocuments.Recipient(null, address));
            }
            CaseClmDocuments.sendFiledDocument(record.Id, configKey, record.Opportunity__c, to);
            return;
        }
        Case_DeedOfCancellation.send(new List<Messaging.SingleEmailMessage>{ letter });
    }

    private static Id raiseCancellation(Case record) {
        if (record.Opportunity__c == null) {
            return null;
        }
        List<Case> already = [
            SELECT Id FROM Case
            WHERE Type = 'Sale Order Cancellation' AND Opportunity__c = :record.Opportunity__c
              AND Status != 'Closed'
            WITH SYSTEM_MODE LIMIT 1
        ];
        if (!already.isEmpty()) {
            return already[0].Id;
        }
        Case cancellation = new Case(
            Type = 'Sale Order Cancellation',
            Subject = 'Sale order cancellation after termination - ' + record.CaseNumber,
            Opportunity__c = record.Opportunity__c,
            AccountId = record.AccountId,
            Unit__c = record.Unit__c,
            Email__c = record.Email__c,
            Termination_Letter_Sent__c = true,
            Deed_of_Cancellation_Case__c = record.Id,
            OwnerId = record.OwnerId
        );
        try {
            Database.insert(cancellation, AccessLevel.SYSTEM_MODE);
            return cancellation.Id;
        } catch (Exception couldNotRaise) {
            System.debug(LoggingLevel.ERROR,
                'The cancellation ticket was not raised for ' + record.Id + ': '
                    + couldNotRaise.getMessage());
            return null;
        }
    }

    private static Payment_Schedule__c trancheOf(Case record) {
        if (record.Payment_Schedule__c == null) {
            return null;
        }
        List<Payment_Schedule__c> found = [
            SELECT Id, Name, Opportunity__c, Opportunity__r.Name,
                   Opportunity__r.Account.Email__c
            FROM Payment_Schedule__c WHERE Id = :record.Payment_Schedule__c
            WITH SYSTEM_MODE LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    // ====================================================================================
    // SMALL THINGS
    // ====================================================================================
    private static void write(Case stamp) {
        Boolean was = Case_DeedOfCancellation.suppressChaining;
        Case_DeedOfCancellation.suppressChaining = true;
        try {
            Database.update(stamp, AccessLevel.SYSTEM_MODE);
        } finally {
            Case_DeedOfCancellation.suppressChaining = was;
        }
    }

    private static void closeStep(Id caseId, String subject, String remarks) {
        List<Task> open = [
            SELECT Id, Status, Description FROM Task
            WHERE WhatId = :caseId AND Subject = :subject
              AND Status != 'Completed' AND Status != 'Closed'
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC
        ];
        if (open.isEmpty()) {
            throw problem('There is no open "' + subject + '" task on this ticket any more.');
        }
        String note = '\n\n--- SENT ' + Date.today().format() + ' by ' + UserInfo.getName() + ' ---'
            + (String.isBlank(remarks) ? '' : '\n' + remarks.trim());
        for (Task t : open) {
            t.Status = 'Completed';
            t.Description = (String.isBlank(t.Description) ? '' : t.Description) + note;
        }
        Database.update(open, AccessLevel.SYSTEM_MODE);
    }

    /** A hold leaves the task open, so the note goes on without closing it. */
    private static void noteOnTask(Id caseId, String subject, String note) {
        List<Task> open = [
            SELECT Id, Description FROM Task
            WHERE WhatId = :caseId AND Subject = :subject
              AND Status != 'Completed' AND Status != 'Closed'
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC
        ];
        if (open.isEmpty()) {
            return;
        }
        for (Task t : open) {
            t.Description = (String.isBlank(t.Description) ? '' : t.Description)
                + '\n\n--- ' + note;
        }
        Database.update(open, AccessLevel.SYSTEM_MODE);
    }

    public static Id resolveCaseId(String recordId) {
        if (String.isBlank(recordId)) {
            return null;
        }
        Id given = (Id) recordId;
        if (given.getSObjectType() == Task.SObjectType) {
            List<Task> tasks = [SELECT WhatId FROM Task WHERE Id = :given WITH SYSTEM_MODE LIMIT 1];
            return tasks.isEmpty() ? null : tasks[0].WhatId;
        }
        return given;
    }

    private static String plainly(Exception thrown) {
        String message = thrown.getMessage();
        if (String.isBlank(message)) {
            return 'That step could not be completed.';
        }
        if (message.contains('FIELD_CUSTOM_VALIDATION_EXCEPTION,')) {
            message = message.substringAfter('FIELD_CUSTOM_VALIDATION_EXCEPTION,');
        } else if (message.contains('first error:')) {
            message = message.substringAfter('first error:');
        }
        message = message.trim();
        return message.endsWith(': []') ? message.removeEnd(': []').trim() : message;
    }

    private static AuraHandledException problem(String message) {
        AuraHandledException toThrow = new AuraHandledException(message);
        toThrow.setMessage(message);
        return toThrow;
    }
}