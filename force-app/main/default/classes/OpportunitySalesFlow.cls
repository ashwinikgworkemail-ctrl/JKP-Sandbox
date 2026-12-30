/**
 * The Opportunity sales lane from the offer letter to Tranche Payment (BRD v2.0 SW 10 - SW 28):
 * which task each event raises, who owns it, what must be true before it can be completed, and
 * the stage each completion leads to. One engine, so the rules live in one place.
 *
 *   EVENT                                              RAISES / DOES
 *   at Offer Letter and Deposit Collection, once With  Issue Offer Letter               (Sales Advisor)   SW 10.8, 11
 *   / Without Escrow is answered
 *   deposit past its due date, not paid in full        Deposit Amount Overdue           (Sales Advisor)   SW 13
 *   (daily batch)
 *   overdue completed: No Response / Not Paying        offer letter revoked                               SW 15
 *   overdue completed: Requesting Time Extension       approval process Deposit_Extension_1 / 2 / 3
 *                                                      (HoD / Head of Sales / CFO or FC), record
 *                                                      locked while pending                               SW 14
 *   extension approved / rejected                      due date + 7 days / offer letter revoked
 *                                                      (OpportunityDepositStage, Opportunity trigger)     SW 14
 *   a receipt on a booking at that stage               Deposit Payment Confirmation     (Finance)         SW 16
 *   deposit confirmation completed                     receipt confirmed + CS email (Resend Payment
 *                                                      Confirmation Email to CS if it fails)              SW 16.3
 *   the SAP Sales Order number lands on the booking    unit Sold + Collect Documents for SPA (Advisor)    SW 17-18
 *   Collect Documents for SPA completed                stage -> SPA Creation                              SW 20
 *   stage -> SPA Creation                              Verify & Approve SPA Documents   (CS Member)       SW 20
 *   Verify completed, Approved                         Generate SPA Document            (Legal)           SW 22
 *                                                      + the random compliance sample: a Selected booking
 *                                                      gets Compliance Check - SPA Documents (Head of
 *                                                      Compliance), in parallel (ComplianceSampling)      SW 21
 *   Compliance Check completed                         Passed / Failed on the booking, CS + Sales told    SW 21.5
 *   Verify completed, Rejected                         Collect Documents for SPA again, with the reason   SW 20.5
 *   Generate SPA Document completed                    Email for 1st Tranche Payment Balance Payment
 *                                                      (Sales Advisor, balance worked out)                SW 24
 *   that email task completed                          Follow-up Payment & Generate Receipt (Advisor)     SW 25
 *   a receipt on a booking at SPA Creation / Signing   Payment Confirmation             (Finance)         SW 25
 *   SAP receipt synced back after that confirmation    Schedule SPA Signing             (CS Member)       SW 25.4, 26
 *   Schedule SPA Signing completed                     stage -> SPA Signing                               SW 28
 *   stage -> SPA Signing                               SPA Signing & Upload             (CS Member)       SW 28
 *   SPA Signing & Upload completed                     SPA Signed + stage -> Tranche Payment              SW 28
 *
 * WHO and WHEN-DUE come from the Task_Master__c record whose Task_Subject__c matches the task
 * (Owner_Rule__c, Owner_Roles__c, Due_In_Days__c), so an administrator can move a step to another
 * team or change its due date without a deployment. Blank fields fall back to DEFAULTS below. The
 * same record already decides which screen the task's Next Action button opens.
 *
 * WHAT MUST BE TRUE before a task closes is in whatIsStillMissing(), and only there. The trigger
 * holds a task closed from anywhere (task list, list view, data load) to it, and the Next Action
 * screen (OpportunityTaskActionController) reads the same list, so the two can never disagree.
 *
 * The engine only ever moves a booking FORWARD through the stages, and never out of Cancelled. A
 * task is never raised twice: an open task with the same subject on the same booking (for Finance,
 * on the same receipt) stops a second one.
 *
 * What those deposit outcomes do to the booking, the unit and the collection account is in
 * OpportunityDepositStage; this engine raises, gates and routes the tasks.
 *
 * Not yet here, and why:
 *   - SW 07 Negotiation: set when the cost sheet is sent, and that send is SW 06 (build step 6).
 *   - SW 16 completion -> SAP Customer/SO push: build step 7.
 *   - SW 18-19 document checklist, SW 22 parcel-number fallback, SW 27 AML gate: build step 5.
 *   - SW 28 signed escrow document and Escrow Signed Date: not asked for. The client confirmed there is
 *     one agreement, the SPA; the escrow account itself (SW 10) is unchanged.
 *
 * Without sharing for the same reason as the Case lanes: the lane is worked by Sales, Finance, CS
 * and Legal in turn, and a step that silently does nothing because the person closing a task
 * cannot see the next person's records is worse than no automation at all.
 */
public without sharing class OpportunitySalesFlow {

    // ------------------------------------------------------------------------------------
    // Stages
    // ------------------------------------------------------------------------------------
    public static final String STAGE_OFFER        = 'Offer Letter and Deposit Collection';
    public static final String STAGE_SPA_CREATION = 'SPA Creation';
    public static final String STAGE_SPA_SIGNING  = 'SPA Signing';
    public static final String STAGE_TRANCHE      = 'Tranche Payment';
    public static final String STAGE_CANCELLED    = 'Cancelled';

    /** The order a booking moves in. The engine only moves a booking to a LATER entry. */
    private static final List<String> STAGE_ORDER = new List<String>{
        'Proposal/Quotation', 'Negotiation', STAGE_OFFER, STAGE_SPA_CREATION, STAGE_SPA_SIGNING,
        STAGE_TRANCHE, 'External QC', 'Handover', 'DLP-Active', 'DLP-In-Progress'
    };

    // ------------------------------------------------------------------------------------
    // Task subjects. Each has a Task_Master__c record carrying the SAME text in Task_Subject__c:
    // that match gives the task its Next Action screen, its owner rule and its due days.
    // ------------------------------------------------------------------------------------
    public static final String TASK_ISSUE_OFFER   = 'Issue Offer Letter';
    public static final String TASK_OVERDUE       = 'Deposit Amount Overdue';
    public static final String TASK_DEPOSIT_CONF  = 'Deposit Payment Confirmation';
    public static final String TASK_COLLECT_DOCS  = 'Collect Documents for SPA';
    public static final String TASK_VERIFY_DOCS   = 'Verify & Approve SPA Documents';
    public static final String TASK_LEGAL_SPA     = 'Generate SPA Document';
    public static final String TASK_TRANCHE_EMAIL = 'Email for 1st Tranche Payment Balance Payment';
    public static final String TASK_FOLLOW_UP     = 'Follow-up Payment & Generate Receipt';
    /** What Follow-up Payment waits for. The Next Action screen records the receipt itself when it sees this. */
    public static final String GAP_FOLLOW_UP_RECEIPT = 'record the customer\'s receipt on the booking first (SW 25.1)';
    public static final String TASK_PAYMENT_CONF  = 'Payment Confirmation';
    public static final String TASK_SCHEDULE_SIGN = 'Schedule SPA Signing';
    /** The Schedule SPA Signing gap the Next Action screen fills with its own form. */
    public static final String GAP_SIGNING_EVENT = 'schedule the signing - date, time and venue, with the invitees (SW 26.3)';
    public static final String TASK_SIGN_UPLOAD   = 'SPA Signing & Upload';
    public static final String TASK_RESEND_EMAIL  = 'Resend Payment Confirmation Email';
    public static final String TASK_PORTAL_EMAIL  = 'Resend Customer Portal Access Email';
    /** SW 21: raised only on the bookings ComplianceSampling draws. Approved = Passed, Rejected = Failed. */
    public static final String TASK_COMPLIANCE    = 'Compliance Check - SPA Documents';

    public static final Set<String> LANE = new Set<String>{
        TASK_ISSUE_OFFER, TASK_OVERDUE, TASK_DEPOSIT_CONF, TASK_COLLECT_DOCS, TASK_VERIFY_DOCS,
        TASK_LEGAL_SPA, TASK_TRANCHE_EMAIL, TASK_FOLLOW_UP, TASK_PAYMENT_CONF, TASK_SCHEDULE_SIGN,
        TASK_SIGN_UPLOAD, TASK_RESEND_EMAIL, TASK_PORTAL_EMAIL, TASK_COMPLIANCE
    };

    /** Tasks with an Approved / Rejected decision, and a reason when rejected. */
    public static final Set<String> DECISIONS = new Set<String>{ TASK_VERIFY_DOCS, TASK_COMPLIANCE };

    /** Finance confirmation tasks: one per receipt, and only Finance may close them (SW 16.5, SW 25.6). */
    public static final Set<String> FINANCE_CONFIRMATIONS = new Set<String>{
        TASK_DEPOSIT_CONF, TASK_PAYMENT_CONF
    };

    public static final String DECISION_APPROVED = 'Approved';
    public static final String DECISION_REJECTED = 'Rejected';

    // ------------------------------------------------------------------------------------
    // Owners
    // ------------------------------------------------------------------------------------
    public static final String OWNER_ADVISOR = 'Sales Advisor';
    public static final String OWNER_CS      = 'CS Member';
    public static final String OWNER_OPP     = 'Opportunity Owner';
    public static final String OWNER_ROLE    = 'Role';

    private static final List<String> ROLE_FINANCE = new List<String>{
        'Senior_Accountant_Financial_Accounting', 'Accounts_Executive', 'Manager_Financial_Accounting'
    };
    public static final List<String> ROLE_CS = new List<String>{
        'Executive_Customer_Service', 'Manager_Customer_Service'
    };
    private static final List<String> ROLE_LEGAL      = new List<String>{ 'Head_Legal' };
    private static final List<String> ROLE_COMPLIANCE = new List<String>{ 'Head_Compliance' };
    private static final List<String> ROLE_ADMIN      = new List<String>{ 'Admin' };

    /** Roles and profiles that count as Finance when a confirmation task is closed. */
    private static final Set<String> FINANCE_ROLES = new Set<String>{
        'Senior_Accountant_Financial_Accounting', 'Accounts_Executive', 'Manager_Financial_Accounting',
        'Financial_Controller_Property_Group', 'Chief_Financial_Officer_Property_Group'
    };
    private static final String FINANCE_PROFILE_PREFIX = 'JKP - Finance';

    /** Lets a test walk the lane past the Finance confirmation; the Finance-only gate has its own test. */
    @TestVisible
    private static Boolean FINANCE_BYPASS_FOR_TEST = false;

    private class Step {
        String ownerRule;
        List<String> roles;
        Integer dueDays;
        Step(String ownerRule, List<String> roles, Integer dueDays) {
            this.ownerRule = ownerRule;
            this.roles = roles == null ? new List<String>() : roles;
            this.dueDays = dueDays;
        }
    }

    /** Used where the Task Master leaves a field blank, or has no record for the subject. */
    private static final Map<String, Step> DEFAULTS = new Map<String, Step>{
        TASK_ISSUE_OFFER   => new Step(OWNER_ADVISOR, null, 7),
        TASK_OVERDUE       => new Step(OWNER_ADVISOR, null, 1),
        TASK_DEPOSIT_CONF  => new Step(OWNER_ROLE, ROLE_FINANCE, 2),
        TASK_COLLECT_DOCS  => new Step(OWNER_ADVISOR, null, 7),
        TASK_VERIFY_DOCS   => new Step(OWNER_CS, ROLE_CS, 2),
        TASK_LEGAL_SPA     => new Step(OWNER_ROLE, ROLE_LEGAL, 3),
        TASK_TRANCHE_EMAIL => new Step(OWNER_ADVISOR, null, 1),
        TASK_FOLLOW_UP     => new Step(OWNER_ADVISOR, null, 7),
        TASK_PAYMENT_CONF  => new Step(OWNER_ROLE, ROLE_FINANCE, 2),
        TASK_SCHEDULE_SIGN => new Step(OWNER_CS, ROLE_CS, 3),
        TASK_SIGN_UPLOAD   => new Step(OWNER_CS, ROLE_CS, 7),
        TASK_RESEND_EMAIL  => new Step(OWNER_CS, ROLE_CS, 1),
        TASK_PORTAL_EMAIL  => new Step(OWNER_CS, ROLE_CS, 1),
        TASK_COMPLIANCE    => new Step(OWNER_ROLE, ROLE_COMPLIANCE, 5)
    };

    /**
     * Tasks this transaction closes itself (an overdue task the deposit paid off, the leftovers
     * of a revoked booking). They skip the gates and lead to nothing.
     */
    private static Set<Id> systemClosing = new Set<Id>();

    /** A task to raise: the booking, the subject, and what the owner needs to know. */
    public class Raise {
        public Id opportunityId;
        public String subject;
        public String note;
        /** The receipt it is about: one Finance confirmation per receipt. */
        public Id receiptId;
        public Raise(Id opportunityId, String subject, String note) {
            this.opportunityId = opportunityId;
            this.subject = subject;
            this.note = note;
        }
    }

    // ====================================================================================
    // 1. OPPORTUNITY EVENTS - stage changes and the SAP Sales Order number
    // ====================================================================================
    public static void handleOpportunityAfterUpdate(List<Opportunity> newOpps, Map<Id, Opportunity> oldMap) {
        if (oldMap == null) {
            return;
        }
        List<Raise> toRaise = new List<Raise>();
        List<Opportunity> handedToCs = new List<Opportunity>();
        Set<Id> missingWindow = new Set<Id>();
        Set<Id> sold = new Set<Id>();

        for (Opportunity now : newOpps) {
            Opportunity before = oldMap.get(now.Id);
            if (before == null) {
                continue;
            }
            Boolean stageMoved = now.StageName != before.StageName;

            // SW 10.8: not before With / Without Escrow has been answered. Finalising answers it
            // before it moves the stage; an answer given after the stage moved raises it then.
            Boolean answered = String.isNotBlank(now.Collection_Account_Type__c);
            Boolean justAnswered = answered && String.isBlank(before.Collection_Account_Type__c);
            if (now.StageName == STAGE_OFFER && answered && (stageMoved || justAnswered)) {
                toRaise.add(new Raise(now.Id, TASK_ISSUE_OFFER,
                    'Generate the offer letter, send it to the customer and follow up the deposit. '
                        + 'Every follow-up is logged against this task (SW 11).'));
            }
            if (stageMoved && now.StageName == STAGE_OFFER) {
                missingWindow.add(now.Id);
                if (!answered) {
                    notify('Escrow question not answered', 'Issue Offer Letter for ' + now.Name + ' will be '
                        + 'raised once With or Without Escrow is answered when the cost sheet is finalised (SW 10.8).',
                        now.Id, now.Sales_Member__c != null ? now.Sales_Member__c : now.OwnerId);
                }
            }
            if (stageMoved && now.StageName == STAGE_SPA_CREATION) {
                toRaise.add(new Raise(now.Id, TASK_VERIFY_DOCS,
                    'Check every SPA document collected by Sales. Approve, or reject naming the '
                        + 'document that is wrong or missing (SW 20).'));
                if (now.OwnerId != before.OwnerId) {
                    handedToCs.add(now);
                }
            }
            if (stageMoved && now.StageName == STAGE_SPA_SIGNING) {
                toRaise.add(new Raise(now.Id, TASK_SIGN_UPLOAD,
                    'Upload the signed SPA and record the SPA Signed Date (SW 28).'));
            }
            if (String.isBlank(before.SAP_Sales_Order_No__c) && String.isNotBlank(now.SAP_Sales_Order_No__c)) {
                sold.add(now.Id);
                toRaise.add(new Raise(now.Id, TASK_COLLECT_DOCS,
                    'The sale is in SAP (Sales Order ' + now.SAP_Sales_Order_No__c + '). Collect every '
                        + 'SPA document for the customer type (SW 18).'));
            }
        }

        if (!handedToCs.isEmpty()) {
            // The round-robin hands the booking to CS at SPA Creation. The advisor still owns the
            // 1st tranche tasks (SW 24, 25), so they keep read access to the booking.
            OpportunityTriggerHandler.shareWithPreviousOwner(handedToCs, oldMap);
        }
        if (!missingWindow.isEmpty()) {
            alertWhereNoDepositWindow(missingWindow);
        }
        if (!sold.isEmpty()) {
            // SW 17.3: the unit is Sold once the sale is in SAP, and only then are the SPA documents collected.
            OpportunityDepositStage.markSold(sold);
        }
        raise(toRaise);
    }

    /**
     * SW 12.4d: a project with no deposit window must not leave a deposit running on an unstated
     * one. The Issue Offer Letter task refuses to close (whatIsStillMissing), and the admin and the
     * advisor are told now rather than on the day the task is closed.
     */
    private static void alertWhereNoDepositWindow(Set<Id> oppIds) {
        Id admin = userForRoles(ROLE_ADMIN);
        for (Opportunity opp : [
            SELECT Id, Name, OwnerId, Sales_Member__c, Project__c, Project__r.Name,
                   Project__r.Deposit_Collection_Threshold__c
            FROM Opportunity WHERE Id IN :oppIds WITH SYSTEM_MODE
        ]) {
            if (opp.Project__c != null && opp.Project__r.Deposit_Collection_Threshold__c != null) {
                continue;
            }
            String project = opp.Project__c == null ? 'this booking has no project' : opp.Project__r.Name;
            String body = 'No deposit collection window is configured (' + project + '). The offer '
                + 'letter for ' + opp.Name + ' cannot be issued until an administrator sets it on the project.';
            notify('Deposit window missing', body, opp.Id, admin);
            notify('Deposit window missing', body, opp.Id,
                opp.Sales_Member__c != null ? opp.Sales_Member__c : opp.OwnerId);
        }
    }

    // ====================================================================================
    // 2. RECEIPTS - one Finance confirmation task per receipt (SW 16, SW 25)
    // ====================================================================================
    public static void handleReceiptsInserted(List<Receipt_Log__c> receipts) {
        Set<Id> oppIds = new Set<Id>();
        for (Receipt_Log__c r : receipts) {
            if (isCustomerPayment(r)) {
                oppIds.add(r.Opportunity__c);
            }
        }
        if (oppIds.isEmpty()) {
            return;
        }
        Map<Id, Opportunity> opps = new Map<Id, Opportunity>([
            SELECT Id, StageName FROM Opportunity WHERE Id IN :oppIds WITH SYSTEM_MODE
        ]);
        List<Raise> toRaise = new List<Raise>();
        for (Receipt_Log__c r : receipts) {
            Opportunity opp = isCustomerPayment(r) ? opps.get(r.Opportunity__c) : null;
            if (opp == null) {
                continue;
            }
            String subject = confirmationFor(opp.StageName);
            if (subject == null) {
                continue;
            }
            Raise raise = new Raise(opp.Id, subject, null);
            raise.receiptId = r.Id;
            toRaise.add(raise);
        }
        raise(toRaise);
    }

    /** A customer's payment on a booking. Refunds (Debit) and ticket receipts are not ours. */
    public static Boolean isCustomerPayment(Receipt_Log__c r) {
        return r.Opportunity__c != null && r.Case__c == null && r.Type__c != 'Debit';
    }

    /**
     * Deposit receipts are confirmed as the deposit; receipts during SPA creation and signing as
     * the 1st tranche. Receipts in Tranche Payment and later belong to the Tranche workflow (TP).
     */
    private static String confirmationFor(String stage) {
        if (stage == STAGE_OFFER) {
            return TASK_DEPOSIT_CONF;
        }
        if (stage == STAGE_SPA_CREATION || stage == STAGE_SPA_SIGNING) {
            return TASK_PAYMENT_CONF;
        }
        return null;
    }

    // ====================================================================================
    // 3. SAP RECEIPTS - the payment is in SAP, so the signing can be scheduled (SW 25.4, SW 26)
    // ====================================================================================
    public static void handleSapReceipts(List<SAP_Receipt__c> receipts, Map<Id, SAP_Receipt__c> oldMap) {
        Set<Id> oppIds = new Set<Id>();
        for (SAP_Receipt__c r : receipts) {
            SAP_Receipt__c before = oldMap == null ? null : oldMap.get(r.Id);
            Boolean newlyLinked = r.Opportunity__c != null
                && (before == null || before.Opportunity__c != r.Opportunity__c);
            if (newlyLinked && r.Reversed__c != true) {
                oppIds.add(r.Opportunity__c);
            }
        }
        if (oppIds.isEmpty()) {
            return;
        }
        raiseSigningWhenReady(oppIds);
    }

    /** SAP document types that are a customer's payment: Customer Receipt, and the escrow customer document. */
    public static final Set<String> SAP_PAYMENT_TYPES = new Set<String>{ 'DZ', 'DA' };
    /** The transaction type of a payment towards the apartment itself: the only one that pays the installments. */
    public static final String SAP_DEPOSIT = 'DEPOSIT';

    /**
     * SW 26.1: Schedule SPA Signing is raised once BOTH have happened, in either order - Finance has confirmed
     * the 1st tranche receipt (a completed Payment Confirmation) and SAP has sent a payment line for the
     * booking since that receipt was recorded. Only a DEPOSIT payment (DZ or DA) counts: invoices, tranche calls and
     * payments of late interest, customization, utility, ACT, insurance or facility booking do not, nor does the
     * deposit's SAP line from before. An unconfirmed receipt does not release it (SW 25.6).
     */
    public static void raiseSigningWhenReady(Set<Id> oppIds) {
        if (oppIds == null || oppIds.isEmpty()) {
            return;
        }
        Map<Id, Datetime> confirmedSince = new Map<Id, Datetime>();
        for (Task t : [
            SELECT WhatId, CreatedDate FROM Task
            WHERE WhatId IN :oppIds AND Subject = :TASK_PAYMENT_CONF AND Status = 'Completed'
            WITH SYSTEM_MODE ORDER BY CreatedDate ASC
        ]) {
            if (!confirmedSince.containsKey(t.WhatId)) {
                confirmedSince.put(t.WhatId, t.CreatedDate);
            }
        }
        if (confirmedSince.isEmpty()) {
            return;
        }
        Set<Id> inSap = new Set<Id>();
        for (SAP_Receipt__c line : [
            SELECT Opportunity__c, CreatedDate FROM SAP_Receipt__c
            WHERE Opportunity__c IN :confirmedSince.keySet() AND Reversed__c != true
              AND Document_Type__c IN :SAP_PAYMENT_TYPES AND Transaction_type__c = :SAP_DEPOSIT
            WITH SYSTEM_MODE
        ]) {
            if (line.CreatedDate >= confirmedSince.get(line.Opportunity__c)) {
                inSap.add(line.Opportunity__c);
            }
        }
        List<Raise> toRaise = new List<Raise>();
        for (Opportunity opp : [
            SELECT Id FROM Opportunity
            WHERE Id IN :inSap AND StageName = :STAGE_SPA_CREATION WITH SYSTEM_MODE
        ]) {
            toRaise.add(new Raise(opp.Id, TASK_SCHEDULE_SIGN,
                'The 1st tranche payment is confirmed and in SAP. Agree the signing with the customer, then '
                    + 'schedule it from Next Action - date, time and venue. The customer, Sales and Legal are '
                    + 'invited, and this task completes once it is scheduled (SW 26).'));
        }
        raise(toRaise);
    }

    // ====================================================================================
    // 4. BEFORE A TASK CLOSES - the gates
    // ====================================================================================
    public static void validateTaskClosure(List<Task> updatedTasks, Map<Id, Task> oldMap) {
        List<Task> closing = new List<Task>();
        for (Task now : updatedTasks) {
            Task before = oldMap == null ? null : oldMap.get(now.Id);
            if (before != null && isOurs(now) && isShut(now) && !isShut(before) && !systemClosing.contains(now.Id)) {
                closing.add(now);
            }
        }
        if (closing.isEmpty()) {
            return;
        }
        Map<Id, List<String>> missing = whatIsStillMissing(closing, UserInfo.getUserId());
        for (Task now : closing) {
            List<String> gaps = missing.get(now.Id);
            if (gaps != null && !gaps.isEmpty()) {
                now.addError('This task cannot be completed yet: ' + andList(gaps) + '.');
            }
        }
    }

    /**
     * The one list of what each step needs before it can close, per task, as it would be saved
     * by closingUser. The Next Action screen passes the values it is about to save, so it shows
     * exactly what the save will refuse.
     */
    public static Map<Id, List<String>> whatIsStillMissing(List<Task> tasks, Id closingUser) {
        Map<Id, List<String>> result = new Map<Id, List<String>>();
        Set<Id> oppIds = new Set<Id>();
        Date earliest = Date.today();
        for (Task t : tasks) {
            if (isOurs(t)) {
                oppIds.add(t.WhatId);
                Date raised = raisedOn(t);
                if (raised < earliest) {
                    earliest = raised;
                }
            }
        }
        if (oppIds.isEmpty()) {
            return result;
        }

        Map<Id, Opportunity> opps = new Map<Id, Opportunity>([
            SELECT Id, Bank_Detail__c, SPA_Signed_Date__c, Project__c,
                   Project__r.Deposit_Collection_Threshold__c, Offer_Letter_Issued_Date__c,
                   Number_Of_Extension__c
            FROM Opportunity WHERE Id IN :oppIds WITH SYSTEM_MODE
        ]);
        Set<Id> extensionPending = OpportunityDepositStage.extensionAwaitingDecision(oppIds);
        Set<Id> withEscrow = oppsWithActiveEscrow(oppIds);
        Datetime since = Datetime.newInstance(earliest, Time.newInstance(0, 0, 0, 0));

        Map<Id, List<Receipt_Log__c>> receipts = new Map<Id, List<Receipt_Log__c>>();
        for (Receipt_Log__c r : [
            SELECT Id, Opportunity__c, Case__c, Type__c, CreatedDate FROM Receipt_Log__c
            WHERE Opportunity__c IN :oppIds AND CreatedDate >= :since
            WITH SYSTEM_MODE
        ]) {
            if (isCustomerPayment(r)) {
                if (!receipts.containsKey(r.Opportunity__c)) {
                    receipts.put(r.Opportunity__c, new List<Receipt_Log__c>());
                }
                receipts.get(r.Opportunity__c).add(r);
            }
        }
        Boolean closerIsFinance = FINANCE_BYPASS_FOR_TEST || isFinanceUser(closingUser);
        Set<Id> signingScheduled = SpaSigningSchedule.scheduled(oppIds);
        // SW 18 / 20: the mandatory SPA documents, only worked out when one of those tasks is being closed
        Set<Id> docsToCheck = new Set<Id>();
        for (Task t : tasks) {
            if (isOurs(t) && (t.Subject == TASK_COLLECT_DOCS
                    || (t.Subject == TASK_VERIFY_DOCS && t.Decision__c == DECISION_APPROVED))) {
                docsToCheck.add(t.WhatId);
            }
        }
        Set<Id> signingToCheck = new Set<Id>();
        for (Task t : tasks) {
            if (isOurs(t) && t.Subject == TASK_SIGN_UPLOAD) {
                signingToCheck.add(t.WhatId);
            }
        }
        Set<Id> withSignedSpa = signedSpaFiles(signingToCheck).keySet();
        Map<Id, List<String>> docsMissing = docsToCheck.isEmpty()
            ? new Map<Id, List<String>>() : SpaDocumentChecklist.missing(docsToCheck);

        for (Task t : tasks) {
            Opportunity opp = isOurs(t) ? opps.get(t.WhatId) : null;
            if (opp == null) {
                continue;
            }
            List<String> gaps = new List<String>();
            String s = t.Subject;
            Date raised = raisedOn(t);

            if (s == TASK_ISSUE_OFFER) {
                if (opp.Project__c == null || opp.Project__r.Deposit_Collection_Threshold__c == null) {
                    gaps.add('the project has no deposit collection window - ask an administrator to set it (SW 12.4d)');
                }
                if (opp.Bank_Detail__c == null && !withEscrow.contains(opp.Id)) {
                    gaps.add('no collection account (virtual or escrow) is mapped to the booking (SW 10.10)');
                }
                if (opp.Offer_Letter_Issued_Date__c == null) {
                    gaps.add('generate the offer letter first (SW 11)');
                }
            } else if (s == TASK_OVERDUE) {
                if (String.isBlank(t.Customer_Response__c)) {
                    gaps.add('record the Customer Response (SW 13.4)');
                } else if (t.Customer_Response__c == OpportunityDepositStage.RESPONSE_EXTENSION) {
                    Integer granted = opp.Number_Of_Extension__c == null ? 0 : opp.Number_Of_Extension__c.intValue();
                    if (granted >= OpportunityDepositStage.MAX_EXTENSIONS) {
                        gaps.add('all ' + OpportunityDepositStage.MAX_EXTENSIONS + ' extensions have been used, '
                            + 'so a further one is a governed exception - record No Response or Not Paying, or '
                            + 'ask an administrator (SW 14.7)');
                    } else if (extensionPending.contains(opp.Id)) {
                        gaps.add('an extension request is already awaiting a decision');
                    }
                }
            } else if (FINANCE_CONFIRMATIONS.contains(s)) {
                if (!closerIsFinance) {
                    gaps.add('only Finance can confirm a receipt (SW 16.5)');
                }
            } else if (s == TASK_COLLECT_DOCS) {
                List<String> docGaps = docsMissing.get(opp.Id);
                if (docGaps != null && !docGaps.isEmpty()) {
                    gaps.add('upload the mandatory SPA documents on the Booking Form - ' + String.join(docGaps, '; ') + ' (SW 18.3)');
                }
            } else if (s == TASK_VERIFY_DOCS) {
                List<String> docGaps = docsMissing.get(opp.Id);
                if (t.Decision__c == DECISION_APPROVED && docGaps != null && !docGaps.isEmpty()) {
                    gaps.add('mandatory SPA documents are missing, so this cannot be approved - ' + String.join(docGaps, '; ')
                        + '. Reject it back to Sales (SW 20.4)');
                }
                if (String.isBlank(t.Decision__c)) {
                    gaps.add('choose a Decision - Approved or Rejected (SW 20.3)');
                } else if (t.Decision__c == DECISION_REJECTED && String.isBlank(t.Decision_Reason__c)) {
                    gaps.add('give the Decision Reason, naming the document that is wrong or missing (SW 20.5)');
                }
            } else if (s == TASK_COMPLIANCE) {
                if (String.isBlank(t.Decision__c)) {
                    gaps.add('choose the outcome - Passed or Failed (SW 21.5)');
                } else if (t.Decision__c == DECISION_REJECTED && String.isBlank(t.Decision_Reason__c)) {
                    gaps.add('say what was found - the findings are required when the check fails (SW 21.5)');
                }
            } else if (s == TASK_TRANCHE_EMAIL) {
                if (t.Email_Sent_Confirmed__c != true) {
                    gaps.add('confirm the 1st tranche balance email has been sent to the customer (SW 24.7)');
                }
            } else if (s == TASK_FOLLOW_UP) {
                if (!hasReceiptSince(receipts.get(opp.Id), t.CreatedDate == null ? Datetime.now() : t.CreatedDate)) {
                    gaps.add(GAP_FOLLOW_UP_RECEIPT);
                }
            } else if (s == TASK_SCHEDULE_SIGN) {
                if (!signingScheduled.contains(opp.Id)) {
                    gaps.add(GAP_SIGNING_EVENT);
                }
            } else if (s == TASK_SIGN_UPLOAD) {
                if (opp.SPA_Signed_Date__c == null) {
                    gaps.add('enter the SPA Signed Date (SW 28.5)');
                } else if (opp.SPA_Signed_Date__c > Date.today()) {
                    gaps.add('the SPA Signed Date cannot be in the future (SW 28.6)');
                }
                if (!withSignedSpa.contains(opp.Id)) {
                    gaps.add('upload the signed SPA (SW 28.5)');
                }
            }
            if (!gaps.isEmpty()) {
                result.put(t.Id, gaps);
            }
        }
        return result;
    }

    /** A receipt recorded after the task was raised: the deposit receipt does not count for the 1st tranche. */
    private static Boolean hasReceiptSince(List<Receipt_Log__c> receipts, Datetime raisedAt) {
        if (receipts != null) {
            for (Receipt_Log__c r : receipts) {
                if (r.CreatedDate >= raisedAt) {
                    return true;
                }
            }
        }
        return false;
    }

    private static Date raisedOn(Task t) {
        return t.CreatedDate == null ? Date.today() : t.CreatedDate.date();
    }

    // ====================================================================================
    // 5. AFTER A TASK CLOSES - the next step
    // ====================================================================================
    public static void handleTaskCompletion(List<Task> newTasks, Map<Id, Task> oldMap) {
        List<Task> closed = new List<Task>();
        for (Task now : newTasks) {
            Task before = oldMap == null ? null : oldMap.get(now.Id);
            if (isOurs(now) && isShut(now) && (before == null || !isShut(before)) && !systemClosing.contains(now.Id)) {
                closed.add(now);
            }
        }
        if (closed.isEmpty()) {
            return;
        }

        Map<Id, String> moveTo = new Map<Id, String>();
        Set<Id> spaSigned = new Set<Id>();
        Set<Id> verifyAgain = new Set<Id>();
        Set<Id> trancheBalance = new Set<Id>();
        List<Raise> toRaise = new List<Raise>();
        Set<Id> complianceToTell = new Set<Id>();
        List<Task> complianceChecked = new List<Task>();
        List<Task> overdueAnswered = new List<Task>();
        Set<Id> receiptsConfirmed = new Set<Id>();
        Set<Id> depositsConfirmed = new Set<Id>();
        Set<Id> emailsToResend = new Set<Id>();
        Set<Id> paymentConfirmed = new Set<Id>();
        Set<Id> portalToResend = new Set<Id>();

        for (Task t : closed) {
            if (t.Subject == TASK_OVERDUE) {
                overdueAnswered.add(t);
            } else if (FINANCE_CONFIRMATIONS.contains(t.Subject)) {
                if (t.Subject == TASK_PAYMENT_CONF) {
                    paymentConfirmed.add(t.WhatId);
                }
                if (t.Receipt__c != null) {
                    receiptsConfirmed.add(t.Receipt__c);
                    if (t.Subject == TASK_DEPOSIT_CONF) {
                        depositsConfirmed.add(t.Receipt__c);
                    }
                }
            } else if (t.Subject == TASK_PORTAL_EMAIL) {
                portalToResend.add(t.WhatId);
            } else if (t.Subject == TASK_RESEND_EMAIL) {
                if (t.Receipt__c != null) {
                    emailsToResend.add(t.Receipt__c);
                }
            } else if (t.Subject == TASK_COLLECT_DOCS) {
                moveTo.put(t.WhatId, STAGE_SPA_CREATION);
                // Already at SPA Creation after a CS rejection: the stage does not move, so the
                // verification task is raised here rather than by the stage change.
                verifyAgain.add(t.WhatId);
            } else if (t.Subject == TASK_VERIFY_DOCS) {
                if (t.Decision__c == DECISION_REJECTED) {
                    toRaise.add(new Raise(t.WhatId, TASK_COLLECT_DOCS,
                        'Returned by Customer Service: ' + t.Decision_Reason__c
                            + '\nCollect the corrected documents, then complete this task (SW 20.5).'));
                } else if (t.Decision__c == DECISION_APPROVED) {
                    complianceToTell.add(t.WhatId);
                    toRaise.add(new Raise(t.WhatId, TASK_LEGAL_SPA,
                        'Customer Service has approved the SPA documents. Generate the '
                            + 'SPA (SW 22).'));
                }
            } else if (t.Subject == TASK_COMPLIANCE) {
                complianceChecked.add(t);
            } else if (t.Subject == TASK_LEGAL_SPA) {
                trancheBalance.add(t.WhatId);
            } else if (t.Subject == TASK_TRANCHE_EMAIL) {
                toRaise.add(new Raise(t.WhatId, TASK_FOLLOW_UP,
                    'Follow up the 1st tranche balance with the customer and record the receipt when '
                        + 'it is paid. Finance confirms it, and the signing is scheduled once it is in '
                        + 'SAP (SW 25).'));
            } else if (t.Subject == TASK_SCHEDULE_SIGN) {
                moveTo.put(t.WhatId, STAGE_SPA_SIGNING);
            } else if (t.Subject == TASK_SIGN_UPLOAD) {
                moveTo.put(t.WhatId, STAGE_TRANCHE);
                spaSigned.add(t.WhatId);
            }
        }

        if (!trancheBalance.isEmpty()) {
            Map<Id, Decimal> balances = firstTrancheBalance(trancheBalance);
            for (Id oppId : trancheBalance) {
                Raise r = new Raise(oppId, TASK_TRANCHE_EMAIL,
                    '1st tranche balance to request: ' + money(balances.get(oppId)) + ' (the 1st tranche, '
                        + 'less anything already paid beyond the booking amount). Email it to the customer, then tick '
                        + 'Email Sent Confirmed and complete this task (SW 24).');
                toRaise.add(r);
            }
        }

        Map<Id, Task> closingTaskByOpp = new Map<Id, Task>();
        for (Task t : closed) {
            if (moveTo.containsKey(t.WhatId)) {
                closingTaskByOpp.put(t.WhatId, t);
            }
        }
        moveForward(moveTo, spaSigned, closingTaskByOpp);
        // SW 28.4: signed and in Tranche Payment - the customer's way into the portal (sent only if the move went)
        portalToResend.addAll(spaSigned);
        CustomerPortalAccessEmail.send(portalToResend);

        for (Id oppId : verifyAgain) {
            toRaise.add(new Raise(oppId, TASK_VERIFY_DOCS,
                'Sales has collected the SPA documents again. Check every document and approve, or '
                    + 'reject naming the document that is wrong or missing (SW 20).'));
        }
        // SW 21: the random compliance sample - its tasks go out with the rest, in the same raise
        List<Raise> complianceChecks = ComplianceSampling.sample(complianceToTell);
        toRaise.addAll(complianceChecks);
        raise(toRaise);
        ComplianceSampling.tellCompliance(complianceChecks);
        ComplianceSampling.recordOutcome(complianceChecked);

        // The deposit stage (SW 13 - 16): what a response or a confirmation means for the booking.
        // A revocation or an extension request in here that fails takes the task completion back with it.
        if (!overdueAnswered.isEmpty()) {
            OpportunityDepositStage.routeOverdueResponses(overdueAnswered);
        }
        if (!receiptsConfirmed.isEmpty()) {
            OpportunityDepositStage.receiptsConfirmed(receiptsConfirmed, depositsConfirmed);
        }
        if (!emailsToResend.isEmpty()) {
            OpportunityDepositStage.sendPaymentConfirmation(emailsToResend);
        }
        // SW 26.1: the SAP line may have landed before Finance confirmed
        raiseSigningWhenReady(paymentConfirmed);
    }

    /**
     * Closes tasks on the system's behalf, with a note saying why. They skip the gates and lead to
     * nothing (see systemClosing), and the stamp lets them past the "only your own task" rule.
     */
    public static void closeBySystem(List<Task> tasks, String note) {
        if (tasks == null || tasks.isEmpty()) {
            return;
        }
        List<Task> changes = new List<Task>();
        for (Task t : tasks) {
            systemClosing.add(t.Id);
            changes.add(new Task(
                Id = t.Id,
                Status = 'Completed',
                Automation_Stamp__c = Datetime.now(),
                Description = (String.isBlank(t.Description) ? '' : t.Description + '\n') + note
            ));
        }
        Database.update(changes, AccessLevel.SYSTEM_MODE);
    }

    /**
     * Moves each booking to its target stage, only forwards and never out of Cancelled. The
     * bookings in spaSigned also get SPA Signed ticked. A booking that cannot move (a validation
     * rule, a lookup filter, the CS round-robin) fails the task being closed with the real reason.
     * Without this the exception escapes the trigger and the Mark Complete button only says
     * "You no longer have permission to change tasks".
     */
    private static void moveForward(Map<Id, String> moveTo, Set<Id> spaSigned, Map<Id, Task> closingTaskByOpp) {
        if (moveTo.isEmpty()) {
            return;
        }
        List<Opportunity> updates = new List<Opportunity>();
        for (Opportunity opp : [
            SELECT Id, StageName, SPA_Signed__c FROM Opportunity WHERE Id IN :moveTo.keySet() WITH SYSTEM_MODE
        ]) {
            String target = moveTo.get(opp.Id);
            Boolean change = false;
            if (isForward(opp.StageName, target)) {
                opp.StageName = target;
                change = true;
            }
            if (spaSigned.contains(opp.Id) && opp.SPA_Signed__c != true && opp.StageName == target) {
                opp.SPA_Signed__c = true;
                change = true;
            }
            if (change) {
                updates.add(opp);
            }
        }
        if (updates.isEmpty()) {
            return;
        }
        List<Database.SaveResult> results;
        try {
            results = Database.update(updates, false, AccessLevel.SYSTEM_MODE);
        } catch (Exception e) {
            // An exception thrown by a trigger on the booking (not a row error) fails them all.
            for (Opportunity opp : updates) {
                failClosure(closingTaskByOpp.get(opp.Id), moveTo.get(opp.Id), e.getMessage());
            }
            return;
        }
        for (Integer i = 0; i < results.size(); i++) {
            if (!results[i].isSuccess()) {
                List<String> reasons = new List<String>();
                for (Database.Error err : results[i].getErrors()) {
                    reasons.add(err.getMessage());
                }
                failClosure(closingTaskByOpp.get(updates[i].Id), moveTo.get(updates[i].Id), String.join(reasons, '; '));
            }
        }
    }

    private static void failClosure(Task closing, String stage, String reason) {
        String message = 'The booking could not move to ' + stage + ', so this task stays open: ' + reason;
        if (closing != null) {
            closing.addError(message);
        } else {
            throw new SalesFlowException(message);
        }
    }

    public class SalesFlowException extends Exception {}

    @TestVisible
    private static Boolean isForward(String current, String target) {
        if (current == STAGE_CANCELLED || current == target) {
            return false;
        }
        Integer fromIndex = STAGE_ORDER.indexOf(current);
        Integer to = STAGE_ORDER.indexOf(target);
        return to >= 0 && fromIndex < to;
    }

    /**
     * SW 24.4: the 1st tranche balance. The schedule's first row by sequence is always the booking
     * amount and the second is the 1st tranche. Customer receipts go to the booking amount first, so
     * only what was paid beyond it reduces the tranche: balance = tranche - max(0, receipts - booking
     * amount), floored at 0. The advisor never calculates it. Null when the schedule has no 2nd row.
     */
    @TestVisible
    public static Map<Id, Decimal> firstTrancheBalance(Set<Id> oppIds) {
        Map<Id, Decimal> bookingAmount = new Map<Id, Decimal>();
        Map<Id, Decimal> firstTranche = new Map<Id, Decimal>();
        for (Payment_Schedule__c row : [
            SELECT Opportunity__c, Total_Amount_Inclusive_Of_Tax__c FROM Payment_Schedule__c
            WHERE Opportunity__c IN :oppIds AND Schedule_Type__c != 'Customization'
            WITH SYSTEM_MODE
            ORDER BY Opportunity__c, Installment_Sequence__c ASC NULLS LAST, CreatedDate ASC
        ]) {
            Decimal amount = nz(row.Total_Amount_Inclusive_Of_Tax__c);
            if (!bookingAmount.containsKey(row.Opportunity__c)) {
                bookingAmount.put(row.Opportunity__c, amount);
            } else if (!firstTranche.containsKey(row.Opportunity__c)) {
                firstTranche.put(row.Opportunity__c, amount);
            }
        }
        Map<Id, Decimal> received = new Map<Id, Decimal>();
        for (Receipt_Log__c r : [
            SELECT Opportunity__c, Case__c, Type__c, Amount__c FROM Receipt_Log__c
            WHERE Opportunity__c IN :oppIds WITH SYSTEM_MODE
        ]) {
            if (isCustomerPayment(r)) {
                Decimal sofar = received.containsKey(r.Opportunity__c) ? received.get(r.Opportunity__c) : 0;
                received.put(r.Opportunity__c, sofar + nz(r.Amount__c));
            }
        }
        Map<Id, Decimal> balance = new Map<Id, Decimal>();
        for (Id oppId : oppIds) {
            if (!firstTranche.containsKey(oppId)) {
                balance.put(oppId, null);
                continue;
            }
            Decimal paid = received.containsKey(oppId) ? received.get(oppId) : 0;
            Decimal towardTranche = Math.max(paid - bookingAmount.get(oppId), 0);
            balance.put(oppId, Math.max(firstTranche.get(oppId) - towardTranche, 0));
        }
        return balance;
    }

    // ====================================================================================
    // 6. RAISING TASKS
    // ====================================================================================
    public static void raise(List<Raise> requests) {
        if (requests == null || requests.isEmpty()) {
            return;
        }
        Set<Id> oppIds = new Set<Id>();
        Set<Id> receiptIds = new Set<Id>();
        for (Raise r : requests) {
            oppIds.add(r.opportunityId);
            if (r.receiptId != null) {
                receiptIds.add(r.receiptId);
            }
        }
        Map<Id, Opportunity> opps = new Map<Id, Opportunity>([
            SELECT Id, Name, StageName, OwnerId, Sales_Member__c, CS_Member__c,
                   Unit__c, Unit__r.Unit_Name_Code__c
            FROM Opportunity WHERE Id IN :oppIds WITH SYSTEM_MODE
        ]);

        // A task is never raised twice: one open task per subject per booking, one per receipt per
        // subject - and a Finance confirmation never again for a receipt, even once it is done.
        Set<String> open = new Set<String>();
        for (Task t : [
            SELECT WhatId, Subject, Receipt__c FROM Task
            WHERE WhatId IN :oppIds AND Subject IN :LANE AND Status != 'Completed'
            WITH SYSTEM_MODE
        ]) {
            open.add(dedupeKey(t.WhatId, t.Subject, t.Receipt__c));
        }
        for (Task t : [
            SELECT WhatId, Subject, Receipt__c FROM Task
            WHERE Receipt__c IN :receiptIds AND Subject IN :FINANCE_CONFIRMATIONS WITH SYSTEM_MODE
        ]) {
            open.add(dedupeKey(t.WhatId, t.Subject, t.Receipt__c));
        }

        Map<Id, Receipt_Log__c> receipts = receiptIds.isEmpty() ? new Map<Id, Receipt_Log__c>()
            : new Map<Id, Receipt_Log__c>([
                SELECT Id, Name, Amount__c, Receipt_Date__c, Mode_of_Payment__c, Reference_Number__c
                FROM Receipt_Log__c WHERE Id IN :receiptIds WITH SYSTEM_MODE
            ]);
        Map<String, Task_Master__c> masters = masters();
        Set<Id> active = activeUsers(opps.values());

        List<Task> tasks = new List<Task>();
        for (Raise r : requests) {
            Opportunity opp = opps.get(r.opportunityId);
            if (opp == null || opp.StageName == STAGE_CANCELLED) {
                continue;
            }
            String key = dedupeKey(opp.Id, r.subject, r.receiptId);
            if (open.contains(key)) {
                continue;
            }
            open.add(key);
            Step step = stepFor(r.subject, masters.get(r.subject));
            Task t = new Task(
                Subject = r.subject,
                WhatId = opp.Id,
                OwnerId = ownerFor(step, opp, active),
                Status = 'Not Started',
                Priority = 'Normal',
                ActivityDate = Date.today().addDays(step.dueDays == null ? 1 : step.dueDays),
                Receipt__c = r.receiptId,
                Description = describe(r, opp, receipts.get(r.receiptId))
            );
            Task_Master__c master = masters.get(r.subject);
            if (master != null) {
                t.Task_Master__c = master.Id;
            }
            tasks.add(t);
        }
        if (tasks.isEmpty()) {
            return;
        }
        Database.insert(tasks, AccessLevel.SYSTEM_MODE);
        for (Task t : tasks) {
            notify('New Task Assigned', 'You have been assigned: ' + t.Subject + ' on '
                + opps.get(t.WhatId).Name, t.WhatId, t.OwnerId);
        }
    }

    /** What makes a task the same task: the receipt for receipt tasks, else the booking. */
    private static String dedupeKey(Id oppId, String subject, Id receiptId) {
        if (receiptId != null) {
            return receiptId + '|' + subject;
        }
        return oppId + '|' + subject;
    }

    private static String describe(Raise r, Opportunity opp, Receipt_Log__c receipt) {
        List<String> lines = new List<String>();
        lines.add('Booking: ' + opp.Name + (opp.Unit__r != null && opp.Unit__r.Unit_Name_Code__c != null
            ? ' - unit ' + opp.Unit__r.Unit_Name_Code__c : ''));
        if (receipt != null) {
            lines.add('Receipt ' + receipt.Name + ': ' + money(receipt.Amount__c)
                + (receipt.Receipt_Date__c != null ? ' received ' + receipt.Receipt_Date__c.format() : '')
                + (String.isNotBlank(receipt.Mode_of_Payment__c) ? ' by ' + receipt.Mode_of_Payment__c : '')
                + (String.isNotBlank(receipt.Reference_Number__c) ? ' (ref ' + receipt.Reference_Number__c + ')' : '')
                + '.');
            if (FINANCE_CONFIRMATIONS.contains(r.subject)) {
                lines.add('Verify it against the bank, then complete this task. Only Finance can complete it (SW 16).');
            }
        }
        if (String.isNotBlank(r.note)) {
            lines.add(r.note);
        }
        return String.join(lines, '\n').left(32000);
    }

    private static Step stepFor(String subject, Task_Master__c master) {
        Step fallback = DEFAULTS.containsKey(subject) ? DEFAULTS.get(subject) : new Step(OWNER_OPP, null, 1);
        if (master == null) {
            return fallback;
        }
        List<String> roles = new List<String>();
        if (String.isNotBlank(master.Owner_Roles__c)) {
            for (String role : master.Owner_Roles__c.split(',')) {
                if (String.isNotBlank(role)) {
                    roles.add(role.trim());
                }
            }
        }
        return new Step(
            String.isNotBlank(master.Owner_Rule__c) ? master.Owner_Rule__c : fallback.ownerRule,
            roles.isEmpty() ? fallback.roles : roles,
            master.Due_In_Days__c != null ? master.Due_In_Days__c.intValue() : fallback.dueDays
        );
    }

    /** The rule's person if active, else the first active holder of the step's roles, else the booking owner. */
    private static Id ownerFor(Step step, Opportunity opp, Set<Id> active) {
        Id chosen;
        if (step.ownerRule == OWNER_ADVISOR) {
            chosen = firstActive(new List<Id>{ opp.Sales_Member__c, opp.OwnerId }, active);
        } else if (step.ownerRule == OWNER_CS) {
            chosen = firstActive(new List<Id>{ opp.CS_Member__c }, active);
        } else if (step.ownerRule == OWNER_OPP) {
            chosen = firstActive(new List<Id>{ opp.OwnerId }, active);
        }
        if (chosen == null) {
            chosen = userForRoles(step.roles);
        }
        return chosen != null ? chosen : opp.OwnerId;
    }

    private static Id firstActive(List<Id> candidates, Set<Id> active) {
        for (Id candidate : candidates) {
            if (candidate != null && active.contains(candidate)) {
                return candidate;
            }
        }
        return null;
    }

    private static Set<Id> activeUsers(List<Opportunity> opps) {
        Set<Id> ids = new Set<Id>();
        for (Opportunity opp : opps) {
            ids.add(opp.OwnerId);
            if (opp.Sales_Member__c != null) {
                ids.add(opp.Sales_Member__c);
            }
            if (opp.CS_Member__c != null) {
                ids.add(opp.CS_Member__c);
            }
        }
        return new Map<Id, User>([SELECT Id FROM User WHERE Id IN :ids AND IsActive = true WITH SYSTEM_MODE]).keySet();
    }

    private static Map<String, Task_Master__c> masterCache;

    /** The Task Master record for a lane subject (the active one when there is one), or null. */
    public static Task_Master__c masterFor(String subject) {
        return masters().get(subject);
    }
    /** Configuration, read in system mode: whether a user may read an admin object is not the question. */
    @TestVisible
    private static Map<String, Task_Master__c> masters() {
        if (masterCache == null) {
            masterCache = new Map<String, Task_Master__c>();
            // Active records last, so an active record wins over an inactive one for the subject.
            for (Task_Master__c tm : [
                SELECT Id, Task_Subject__c, Owner_Rule__c, Owner_Roles__c, Due_In_Days__c, IsActive__c, Sample_Percent__c
                FROM Task_Master__c
                WHERE Object_Type__c = 'Opportunity' AND Task_Subject__c IN :LANE
                WITH SYSTEM_MODE
                ORDER BY IsActive__c ASC, CreatedDate ASC
            ]) {
                masterCache.put(tm.Task_Subject__c, tm);
            }
        }
        return masterCache;
    }

    // ====================================================================================
    // Helpers
    // ====================================================================================
    /** An Opportunity task this lane owns. */
    public static Boolean isOurs(Task t) {
        return t != null && t.WhatId != null && LANE.contains(t.Subject)
            && t.WhatId.getSObjectType() == Opportunity.SObjectType;
    }

    private static Boolean isShut(Task t) {
        return t.Status == 'Completed';
    }

    /** The folder of a booking the signed SPA is kept in, and the name its file is given (SW 28). */
    public static final String SIGNED_SPA_FOLDER = 'Property Documents';
    public static final String SIGNED_SPA_NAME = 'Signed SPA';

    /** The latest signed SPA in each booking's Property Documents, by booking. */
    public static Map<Id, String> signedSpaFiles(Set<Id> oppIds) {
        Map<Id, String> files = new Map<Id, String>();
        if (oppIds.isEmpty()) {
            return files;
        }
        for (Sub_Document__c file : [
            SELECT Name, Document__r.Opportunity__c FROM Sub_Document__c
            WHERE Document__r.Opportunity__c IN :oppIds AND Document__r.Name = :SIGNED_SPA_FOLDER
              AND Name LIKE :(SIGNED_SPA_NAME + '%')
            WITH SYSTEM_MODE ORDER BY CreatedDate
        ]) {
            files.put(file.Document__r.Opportunity__c, file.Name);
        }
        return files;
    }

    /** Bookings with an active escrow account mapped: it is the collection account. */
    public static Set<Id> oppsWithActiveEscrow(Set<Id> oppIds) {
        Set<Id> result = new Set<Id>();
        for (Escrow_Account__c e : [
            SELECT Opportunity__c FROM Escrow_Account__c
            WHERE Opportunity__c IN :oppIds AND Status__c = true WITH SYSTEM_MODE
        ]) {
            result.add(e.Opportunity__c);
        }
        return result;
    }

    @TestVisible
    private static Boolean isFinanceUser(Id userId) {
        List<User> users = [
            SELECT Profile.Name, UserRole.DeveloperName FROM User WHERE Id = :userId WITH SYSTEM_MODE LIMIT 1
        ];
        if (users.isEmpty()) {
            return false;
        }
        User u = users[0];
        return (u.Profile != null && u.Profile.Name != null && u.Profile.Name.startsWith(FINANCE_PROFILE_PREFIX))
            || (u.UserRole != null && FINANCE_ROLES.contains(u.UserRole.DeveloperName));
    }

    /** One active user in the first of these roles that has one. Named users never appear here. */
    public static Id userForRoles(List<String> roleDeveloperNames) {
        if (roleDeveloperNames == null) {
            return null;
        }
        for (String roleName : roleDeveloperNames) {
            Id found = Case_DeedOfAssignment.getUserByRole(roleName);
            if (found != null) {
                return found;
            }
        }
        return null;
    }

    public static void notify(String title, String body, Id targetId, Id recipientId) {
        Case_DeedOfAssignment.sendBellNotification(title, body, targetId, recipientId);
    }

    private static Decimal nz(Decimal value) {
        return value == null ? 0 : value;
    }

    public static String money(Decimal amount) {
        return amount == null ? 'not available - check the payment schedule' : amount.setScale(2).format();
    }

    public static String andList(List<String> items) {
        if (items == null || items.isEmpty()) {
            return '';
        }
        if (items.size() == 1) {
            return items[0];
        }
        List<String> head = new List<String>(items);
        String last = head.remove(head.size() - 1);
        return String.join(head, '; ') + ' and ' + last;
    }
}