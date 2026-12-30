/**
 * The resale settlement gate (BRD SOC 11, and the auto-check box on the approved flow chart).
 *
 * After an executed sale has been unwound, the outgoing customer's refund is funded by the money
 * the NEXT customer puts in. So the refund does not move until, against that same unit:
 *
 *     (a) a new customer has settled funds of AT LEAST what the outgoing buyer paid, and
 *     (b) that new customer has signed the SPA.
 *
 * The chart quantifies the bar - "= or greater than older buyer paid amount" - which is the
 * definition the BRD leaves open as OP-1. The outgoing figure is frozen on the ticket at intake,
 * so later payments on the dead booking cannot move the bar.
 *
 * THREE THINGS ABOUT THIS GATE ARE DELIBERATE AND SHOULD NOT BE "IMPROVED" AWAY:
 *
 *   It is not advisory.   SOC 11.5 and SOC 09.4a make it a hard block with no override, Finance
 *                         included. Nothing here offers a way past it, and
 *                         Case_SalesOrderCancellation refuses the Finance task closures while it
 *                         holds.
 *   Nobody can tick it.   SOC 11.7 says there is no "confirmed" checkbox for a user to set. This
 *                         class is the only thing that writes Resale Gate Cleared, and the field is
 *                         read only on the page.
 *   It re-evaluates.      SOC 11.9 wants the cancellation to release ON THE DAY the second
 *                         condition is met, without anybody re-triggering it. So it runs nightly
 *                         over every held ticket, and again the moment a booking on a held unit is
 *                         saved.
 *
 * Where the unit is never re-sold the ticket holds here indefinitely, by design (SOC 11.10). The
 * note on the ticket says so in words, because somebody has to answer the customer who is waiting
 * for that refund (SOC 11.11).
 */
public without sharing class SaleOrderCancellationGate implements Database.Batchable<SObject>, Schedulable {

    public static final String JOB_NAME = 'Sale Order Cancellation - Resale Gate';

    /**
     * Bookings that cannot be the resale this gate is waiting for.
     *
     * This does NOT use IsClosed or IsWon, and that is deliberate: no Opportunity stage in this org
     * is flagged closed or won - not Handover, not Cancelled - so IsClosed = false matches every
     * booking ever created. Filtering on it let a CANCELLED booking clear the gate and release a
     * refund against a sale that had itself fallen through. The stage names are the only honest
     * signal here.
     */
    private static final Set<String> DEAD_STAGES = new Set<String>{
        'Cancelled', 'Closed Lost', 'Closed Won'
    };

    // ====================================================================================
    // THE CHECK
    // ====================================================================================
    /**
     * Evaluates the gate on the given cancellations and releases any that now qualify.
     * Safe to call as often as you like: a ticket that is already through is left alone.
     */
    public static void evaluate(Set<Id> caseIds) {
        if (caseIds == null || caseIds.isEmpty()) {
            return;
        }
        Map<Id, Case> cases = Case_SalesOrderCancellation.casesById(caseIds);

        List<Case> held = new List<Case>();
        Set<Id> unitIds = new Set<Id>();
        for (Case parent : cases.values()) {
            if (parent.Type != Case_SalesOrderCancellation.CASE_TYPE
                    || parent.Resale_Gate_Required__c != true
                    || parent.Resale_Gate_Cleared__c == true
                    || parent.Status == Case_SalesOrderCancellation.ST_CLOSED) {
                continue;
            }
            held.add(parent);
            if (parent.Unit__c != null) {
                unitIds.add(parent.Unit__c);
            }
        }
        if (held.isEmpty()) {
            return;
        }

        // Every live booking on those units. The outgoing booking is excluded per ticket below -
        // it is on the same unit, and letting it answer its own gate would release every refund.
        Map<Id, List<Opportunity>> bookingsByUnit = new Map<Id, List<Opportunity>>();
        if (!unitIds.isEmpty()) {
            for (Opportunity booking : [
                SELECT Id, Name, Unit__c, StageName, IsClosed, IsWon, SPA_Signed_Date__c,
                       Total_Amount_Paid__c, CreatedDate
                FROM Opportunity
                WHERE Unit__c IN :unitIds AND StageName NOT IN :DEAD_STAGES
                WITH SYSTEM_MODE ORDER BY CreatedDate DESC
            ]) {
                if (!bookingsByUnit.containsKey(booking.Unit__c)) {
                    bookingsByUnit.put(booking.Unit__c, new List<Opportunity>());
                }
                bookingsByUnit.get(booking.Unit__c).add(booking);
            }
        }

        List<Case> toStamp = new List<Case>();
        List<Case> released = new List<Case>();
        for (Case parent : held) {
            Decimal bar = parent.Outgoing_Amount_Paid__c == null ? 0 : parent.Outgoing_Amount_Paid__c;
            Opportunity qualifying = null;

            if (parent.Unit__c != null && bookingsByUnit.containsKey(parent.Unit__c)) {
                for (Opportunity candidate : bookingsByUnit.get(parent.Unit__c)) {
                    if (candidate.Id == parent.Opportunity__c) {
                        continue;                       // the booking being cancelled
                    }
                    Decimal settled = candidate.Total_Amount_Paid__c == null
                        ? 0 : candidate.Total_Amount_Paid__c;
                    if (candidate.SPA_Signed_Date__c != null && settled >= bar) {
                        qualifying = candidate;
                        break;
                    }
                }
            }

            Case stamp = new Case(Id = parent.Id, Resale_Gate_Checked_On__c = System.now());
            if (qualifying != null) {
                stamp.Resale_Gate_Cleared__c    = true;
                stamp.Resale_Gate_Cleared_On__c = System.now();
                stamp.Resale_Opportunity__c     = qualifying.Id;
                stamp.Resale_Settled_Amount__c  = qualifying.Total_Amount_Paid__c;
                stamp.Resale_SPA_Signed_On__c   = qualifying.SPA_Signed_Date__c;
                stamp.Status                    = Case_SalesOrderCancellation.ST_REFUND;
                stamp.Resale_Gate_Note__c       = ('Released: ' + qualifying.Name + ' settled '
                    + Case_SalesOrderCancellation.money(qualifying.Total_Amount_Paid__c)
                    + ' and signed the SPA on '
                    + qualifying.SPA_Signed_Date__c.format() + '.').left(255);
                released.add(parent);
            } else {
                stamp.Resale_Gate_Note__c = whyItIsHolding(parent, bar, bookingsByUnit).left(255);
            }
            toStamp.add(stamp);
        }

        Boolean was = Case_SalesOrderCancellation.suppressChaining;
        Case_SalesOrderCancellation.suppressChaining = true;
        try {
            Database.update(toStamp, AccessLevel.SYSTEM_MODE);
        } finally {
            Case_SalesOrderCancellation.suppressChaining = was;
        }

        if (!released.isEmpty()) {
            openTheFinanceChain(released);
        }
    }

    /**
     * Why this ticket is still waiting, in words somebody can repeat to the customer. The BRD
     * carries "what the waiting customer is told" as OP-3; this at least means the ticket can
     * answer the question.
     */
    private static String whyItIsHolding(Case parent, Decimal bar,
                                         Map<Id, List<Opportunity>> bookingsByUnit) {
        if (parent.Unit__c == null) {
            return 'There is no unit on this ticket, so there is nothing to check a resale against.';
        }
        if (parent.Unit_Released_On__c == null) {
            return 'The unit has not been released back on sale yet, so no resale can have happened.';
        }
        List<Opportunity> candidates = bookingsByUnit.get(parent.Unit__c);
        Integer others = 0;
        Opportunity closest = null;
        Decimal best = -1;
        if (candidates != null) {
            for (Opportunity candidate : candidates) {
                if (candidate.Id == parent.Opportunity__c) {
                    continue;
                }
                others++;
                Decimal settled = candidate.Total_Amount_Paid__c == null
                    ? 0 : candidate.Total_Amount_Paid__c;
                if (settled > best) {
                    best = settled;
                    closest = candidate;
                }
            }
        }
        if (others == 0) {
            return 'This unit has not been re-sold yet. The refund of '
                + Case_SalesOrderCancellation.money(parent.Refund_Amount__c)
                + ' is approved and waiting on a new buyer.';
        }
        String who = closest.Name;
        if (closest.SPA_Signed_Date__c == null && best < bar) {
            return who + ' has not signed the SPA and has settled '
                + Case_SalesOrderCancellation.money(best) + ' of the '
                + Case_SalesOrderCancellation.money(bar) + ' needed.';
        }
        if (closest.SPA_Signed_Date__c == null) {
            return who + ' has settled enough but has not signed the SPA yet.';
        }
        return who + ' has signed the SPA but has settled '
            + Case_SalesOrderCancellation.money(best) + ' of the '
            + Case_SalesOrderCancellation.money(bar) + ' needed.';
    }

    /** SOC 11.4 - on confirmation the cancellation goes into the Finance verification task. */
    private static void openTheFinanceChain(List<Case> released) {
        Set<Id> caseIds = new Map<Id, Case>(released).keySet();
        Set<Id> alreadyOpen = new Set<Id>();
        for (Task existing : [
            SELECT WhatId FROM Task
            WHERE WhatId IN :caseIds AND Subject = :Case_SalesOrderCancellation.TASK_VERIFY
            WITH SYSTEM_MODE
        ]) {
            alreadyOpen.add(existing.WhatId);
        }

        Id financeUser = Case_SalesOrderCancellation.userForRoles(
            new List<String>{ 'Senior_Accountant_Financial_Accounting', 'Accounts_Executive' });
        Id hosUser = Case_SalesOrderCancellation.userForRoles(
            new List<String>{ 'Head_Sales', 'Senior_Manager_Sales', 'Chief_Commercial_Officer' });

        List<Task> toRaise = new List<Task>();
        for (Case parent : released) {
            if (alreadyOpen.contains(parent.Id)) {
                continue;
            }
            // The gate has just cleared, so build the task off a case that knows it.
            parent.Resale_Gate_Cleared__c = true;
            toRaise.add(Case_SalesOrderCancellation.verificationTask(parent, financeUser));
            Case_SalesOrderCancellation.notify('Resale settled - refund released',
                parent.CaseNumber + ' has cleared the resale settlement gate. The unit has been '
                    + 'sold again and the refund can now be processed.', parent.Id, hosUser);
        }
        if (toRaise.isEmpty()) {
            return;
        }
        Database.insert(toRaise, AccessLevel.SYSTEM_MODE);
        for (Task raised : toRaise) {
            Case_SalesOrderCancellation.notify('New Task Assigned',
                'You have been assigned: ' + raised.Subject, raised.WhatId, raised.OwnerId);
        }
    }

    // ====================================================================================
    // RE-EVALUATION AS THE NEW SALE PROGRESSES  (SOC 11.9)
    // ====================================================================================
    /**
     * Called when bookings are saved. A booking on a unit that some cancellation is waiting on is
     * the only thing that can move that gate, so this looks for exactly those and re-checks them -
     * which is what makes the refund release on the day rather than overnight.
     */
    public static void bookingsChanged(List<Opportunity> bookings) {
        if (bookings == null || bookings.isEmpty()) {
            return;
        }
        Set<Id> unitIds = new Set<Id>();
        for (Opportunity booking : bookings) {
            if (booking.Unit__c != null) {
                unitIds.add(booking.Unit__c);
            }
        }
        if (unitIds.isEmpty()) {
            return;
        }
        Set<Id> waiting = new Set<Id>();
        for (Case parent : [
            SELECT Id FROM Case
            WHERE Type = :Case_SalesOrderCancellation.CASE_TYPE
              AND Resale_Gate_Required__c = true AND Resale_Gate_Cleared__c = false
              AND Unit__c IN :unitIds
            WITH SYSTEM_MODE LIMIT 200
        ]) {
            waiting.add(parent.Id);
        }
        if (!waiting.isEmpty()) {
            evaluate(waiting);
        }
    }

    // ====================================================================================
    // THE NIGHTLY SWEEP
    // ====================================================================================
    public Database.QueryLocator start(Database.BatchableContext context) {
        return Database.getQueryLocator([
            SELECT Id FROM Case
            WHERE Type = :Case_SalesOrderCancellation.CASE_TYPE
              AND Resale_Gate_Required__c = true
              AND Resale_Gate_Cleared__c = false
              AND Status != :Case_SalesOrderCancellation.ST_CLOSED
        ]);
    }

    public void execute(Database.BatchableContext context, List<Case> scope) {
        evaluate(new Map<Id, Case>(scope).keySet());
    }

    public void finish(Database.BatchableContext context) {
        // Nothing to tidy: every ticket carries its own note of where it got to.
    }

    public void execute(SchedulableContext context) {
        Database.executeBatch(new SaleOrderCancellationGate(), 50);
    }

    /**
     * Schedules the nightly sweep at 02:00. Run once from anonymous Apex:
     *     SaleOrderCancellationGate.schedule();
     * Aborting and re-running it is how you move the time - a scheduled job cannot be redeployed
     * over while it holds the class.
     */
    public static String schedule() {
        return System.schedule(JOB_NAME, '0 0 2 * * ?', new SaleOrderCancellationGate());
    }
}