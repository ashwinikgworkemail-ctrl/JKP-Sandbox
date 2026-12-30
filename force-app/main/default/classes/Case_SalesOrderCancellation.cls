/**
 * The Sale Order Cancellation lane, end to end (BRD SOC 01 - SOC 11 and the approved flow chart).
 *
 * A cancellation starts from a signed Customer Refund Letter and takes one of two routes, decided
 * by the booking and not by anybody's opinion:
 *
 *   BEFORE SPA   the short route. The Sales Agent raises it, the Head of Sales alone approves, and
 *                it goes straight to Finance. No Legal, no deed, no resale gate (SOC 02, 03).
 *
 *   AFTER SPA    the long route, and the only one that unwinds an executed sale. It may not even
 *                be submitted until every reminder and the Notice of Termination have gone out on
 *                the Deed of Cancellation ticket (SOC 04). Then all three of Head of Sales, CFO
 *                and Sector Head approve (SOC 05), Legal drafts the Deed of Cancellation (SOC 06),
 *                either the CFO or the Sector Head clears that deed (SOC 07), the unit goes back
 *                on sale at a price the Head of Sales approves (SOC 08) - and then the ticket
 *                WAITS, possibly for a long time, until the unit is genuinely re-sold (SOC 11).
 *
 * Both routes meet at the same Finance chain: verify the beneficiary, pay the refund, cancel the
 * sale order in SAP (SOC 09, 10).
 *
 * THE RESALE SETTLEMENT GATE IS THE POINT OF THIS LANE. The outgoing customer's refund is funded by
 * the incoming customer's money, so after an executed sale no refund is released until a new
 * customer has settled at least what the outgoing buyer paid AND signed the SPA against that unit.
 * The approved flow chart puts the bar in those words - "= or greater than older buyer paid amount"
 * - which is what the BRD carries as open point OP-1. There is no override, not for Finance and not
 * for an administrator (SOC 09.4a, SOC 11.5), and nobody can tick it through: the gate is evaluated
 * by SaleOrderCancellationGate and nothing else writes it (SOC 11.7).
 *
 * Approvers are never named in this class. Every one is resolved from a ROLE and stamped onto the
 * ticket's approver lookups, which is what the approval processes point at - the same pattern the
 * Deed of Assignment lane uses. Add the real "Head - Sales" role to the org and it is picked up
 * without a line changing here.
 *
 * Without sharing because a cancellation is worked by Sales, Legal, Finance and Customer Service in
 * turn, and a step that silently does nothing because the running user cannot see the next person's
 * record is worse than no automation at all.
 */
public without sharing class Case_SalesOrderCancellation {

    public static final String CASE_TYPE  = 'Sale Order Cancellation';
    public static final String BEFORE_SPA = 'Before SPA';
    public static final String AFTER_SPA  = 'After SPA';

    // The task subjects. Each one has a Task_Master__c record carrying the SAME text in
    // Task_Subject__c - that match is what puts a working Next Action button on the task, so
    // changing a subject here without changing the record there silently breaks the button.
    public static final String TASK_INTAKE = 'Raise the Cancellation Request';
    public static final String TASK_DEED   = 'Draft the Deed of Cancellation';
    public static final String TASK_PRICE  = 'Approve the Released Unit Price';
    public static final String TASK_SAP    = 'Update the Unit Price in SAP';
    public static final String TASK_VERIFY = 'Verify the Refund Beneficiary';
    public static final String TASK_REFUND = 'Process the Deposit Refund';
    public static final String TASK_CANCEL = 'Cancel the Sale Order';

    /** The order the screen walks them in. Only one of these is ever open at a time. */
    public static final List<String> SEQUENCE = new List<String>{
        TASK_INTAKE, TASK_DEED, TASK_PRICE, TASK_SAP, TASK_VERIFY, TASK_REFUND, TASK_CANCEL
    };

    // Document folders. The refund letter is the entry artefact of the whole lane (SOC 01.1).
    public static final String DOC_REFUND_LETTER = 'Signed Customer Refund Letter';
    public static final String DOC_DEED          = 'Deed of Cancellation';

    public static final String ST_NEW      = 'New';
    public static final String ST_APPROVAL = 'Pending Approval';
    public static final String ST_LEGAL    = 'Legal Drafting';
    public static final String ST_RESALE   = 'Awaiting Resale';
    public static final String ST_REFUND   = 'Refund in Progress';
    public static final String ST_CLOSED   = 'Closed';

    private static final String AP_HOS  = 'SOC_HOS_Approval';
    private static final String AP_TRI  = 'SOC_Tri_Approval';
    private static final String AP_DEED = 'SOC_Deed_Approval';

    // Roles, in the order they are tried.
    //
    // HEAD OF SALES IS THE SENIOR MANAGER SALES ROLE - confirmed by the business on 16 November
    // 2026. It is not a stand-in. 'Head_Sales' stays first only so that a role of that name, if one
    // is ever created, is picked up without a code change; nothing depends on it existing.
    private static final List<String> ROLE_HOS = new List<String>{
        'Head_Sales', 'Senior_Manager_Sales', 'Chief_Commercial_Officer' };
    private static final List<String> ROLE_CFO = new List<String>{
        'Chief_Financial_Officer_Property_Group', 'Financial_Controller_Property_Group' };
    private static final List<String> ROLE_SECTOR = new List<String>{
        'Sector_Head', 'President_Property_Industry_Group' };
    private static final List<String> ROLE_LEGAL = new List<String>{ 'Head_Legal' };
    private static final List<String> ROLE_FINANCE = new List<String>{
        'Senior_Accountant_Financial_Accounting', 'Accounts_Executive' };
    private static final List<String> ROLE_CS = new List<String>{
        'Executive_Customer_Service', 'Manager_Customer_Service' };
    private static final List<String> ROLE_SALES_MANAGER = new List<String>{
        'Manager_Sales_Partnerships', 'Senior_Manager_Sales' };

    /** Cases this run has already started, so a second save in the same transaction does not
     *  raise the intake task twice. */
    @TestVisible
    private static Set<Id> startedCaseIds = new Set<Id>();
    /** Set while the gate or a screen is writing, so our own updates do not re-enter the chain. */
    public static Boolean suppressChaining = false;

    // ====================================================================================
    // 1. BEFORE SAVE - THE ROUTE IS WORKED OUT, NOT CHOSEN  (SOC 01.5)
    // ====================================================================================
    /**
     * SOC 01.5 is explicit: the route comes from the OPPORTUNITY'S SPA STATUS, "not from a user
     * selection - the check is system-driven and cannot be overridden". So the picklist is filled
     * from the booking and shown read only on the page.
     *
     * A booking with a signed SPA is after-SPA; one without is before-SPA. With no booking at all
     * there is nothing to read, so the field is left alone and the intake task refuses to close
     * until somebody puts the booking on.
     *
     * The outgoing buyer's paid amount is frozen here too. It is the bar the incoming customer has
     * to clear at the resale gate, and a bar that moved with later payments would not be a bar.
     */
    public static void routeBeforeSave(List<Case> newCases, Map<Id, Case> oldMap) {
        List<Case> mine = new List<Case>();
        Set<Id> bookingIds = new Set<Id>();
        for (Case record : newCases) {
            if (record.Type != CASE_TYPE) {
                continue;
            }
            mine.add(record);
            if (record.Opportunity__c != null) {
                bookingIds.add(record.Opportunity__c);
            }
        }
        if (mine.isEmpty()) {
            return;
        }

        Map<Id, Opportunity> bookings = bookingIds.isEmpty()
            ? new Map<Id, Opportunity>()
            : new Map<Id, Opportunity>([
                SELECT Id, Name, StageName, AccountId, Unit__c, SPA_Signed_Date__c,
                       Total_Amount_Paid__c, Amount
                FROM Opportunity WHERE Id IN :bookingIds WITH SYSTEM_MODE
            ]);

        for (Case record : mine) {
            Opportunity booking = bookings.get(record.Opportunity__c);
            if (booking != null) {
                Case before = oldMap == null ? null : oldMap.get(record.Id);
                Boolean bookingIsNew = before == null
                    || before.Opportunity__c != record.Opportunity__c;

                String route = booking.SPA_Signed_Date__c != null ? AFTER_SPA : BEFORE_SPA;
                if (record.Sales_Purchase_Agreement__c != route) {
                    record.Sales_Purchase_Agreement__c = route;
                }
                // Frozen at intake, and again if the booking itself is swapped.
                if (bookingIsNew || record.Outgoing_Amount_Paid__c == null) {
                    record.Outgoing_Amount_Paid__c = booking.Total_Amount_Paid__c == null
                        ? 0 : booking.Total_Amount_Paid__c;
                }
                if (record.Unit__c == null && booking.Unit__c != null) {
                    record.Unit__c = booking.Unit__c;
                }
                if (record.AccountId == null && booking.AccountId != null) {
                    record.AccountId = booking.AccountId;
                }
            }
            // Outside the booking test on purpose. The after-SPA route is the only one with a
            // resale gate (SOC 11.6), and a ticket whose route says after-SPA while the gate flag
            // says otherwise is a ticket nobody can read. Without a booking there is no route to
            // read, so this simply follows whatever the route currently says.
            record.Resale_Gate_Required__c =
                (record.Sales_Purchase_Agreement__c == AFTER_SPA);
        }
    }

    // ====================================================================================
    // 2. A NEW TICKET - ONE TASK, AND THE FOLDERS IT HAS TO FILL
    // ====================================================================================
    public static void handleCaseAfterInsert(List<Case> newCases) {
        start(newCases, null);
    }

    /** Also runs on update, because a case can be typed as a cancellation after it is created. */
    public static void handleCaseTyped(List<Case> newCases, Map<Id, Case> oldMap) {
        start(newCases, oldMap);
    }

    private static void start(List<Case> newCases, Map<Id, Case> oldMap) {
        if (suppressChaining) {
            return;
        }
        List<Case> starting = new List<Case>();
        for (Case record : newCases) {
            if (record.Type != CASE_TYPE || startedCaseIds.contains(record.Id)) {
                continue;
            }
            Case before = oldMap == null ? null : oldMap.get(record.Id);
            if (before == null || before.Type != CASE_TYPE) {
                starting.add(record);
            }
        }
        if (starting.isEmpty()) {
            return;
        }

        // A ticket raised from the Deed of Cancellation lane already carries its own intake task
        // and must not get a second one.
        Set<Id> caseIds = new Map<Id, Case>(starting).keySet();
        Set<Id> already = new Set<Id>();
        for (Task existing : [
            SELECT WhatId FROM Task
            WHERE WhatId IN :caseIds AND Subject = :TASK_INTAKE WITH SYSTEM_MODE
        ]) {
            already.add(existing.WhatId);
        }

        Id csOfficer = userForRoles(ROLE_CS);
        List<Task> toRaise = new List<Task>();
        List<Case> toFolder = new List<Case>();
        for (Case record : starting) {
            if (already.contains(record.Id)) {
                continue;
            }
            toRaise.add(new Task(
                Subject      = TASK_INTAKE,
                Status       = 'Not Started',
                Priority     = 'High',
                ActivityDate = Date.today().addDays(2),
                WhatId       = record.Id,
                OwnerId      = record.OwnerId != null ? record.OwnerId
                                                      : (csOfficer != null ? csOfficer : UserInfo.getUserId()),
                Description  =
                    'Sale Order Cancellation on ' + bookingLabel(record) + '.\n\n'
                    + 'Upload the customer\'s SIGNED REFUND LETTER into the "' + DOC_REFUND_LETTER
                    + '" folder and copy the beneficiary details off it - the bank account the '
                    + 'refund will be paid into. Finance checks what you type here against that '
                    + 'letter before any money moves, so it has to match.\n\n'
                    + 'The route is worked out from the booking: a signed SPA makes it an after-SPA '
                    + 'cancellation, which needs the whole reminder and termination chain finished '
                    + 'first. The screen tells you if anything is still outstanding.\n\n'
                    + 'Use Next Action on this task - one screen takes the details and the letter '
                    + 'together, and closing it sends the ticket for approval.'
            ));
            toFolder.add(record);
            startedCaseIds.add(record.Id);
        }

        if (!toRaise.isEmpty()) {
            Database.insert(toRaise, AccessLevel.SYSTEM_MODE);
            for (Task raised : toRaise) {
                notify('New Task Assigned', 'You have been assigned: ' + raised.Subject,
                       raised.WhatId, raised.OwnerId);
            }
        }
        createDocumentFolders(toFolder);

        // An after-SPA ticket is blocked until the reminder and termination chain is finished
        // (SOC 04.4), and the person raising it should see that on the ticket straight away rather
        // than discovering it when the intake task refuses to close.
        Set<Id> afterSpa = new Set<Id>();
        for (Case record : starting) {
            if (record.Sales_Purchase_Agreement__c == AFTER_SPA && record.Opportunity__c != null) {
                afterSpa.add(record.Id);
            }
        }
        if (!afterSpa.isEmpty()) {
            checkTerminationChain(afterSpa);
        }
    }

    @TestVisible
    private static void createDocumentFolders(List<Case> cases) {
        List<Id> wanted = new List<Id>();
        for (Case record : cases) {
            if (String.isBlank(record.Document_Id__c)) {
                wanted.add(record.Id);
            }
        }
        if (wanted.isEmpty() || Test.isRunningTest()) {
            return;
        }
        try {
            System.enqueueJob(new CreateSharePointFoldersQueueable(wanted));
        } catch (Exception couldNotQueue) {
            System.debug(LoggingLevel.ERROR,
                'Cancellation document folders were not queued: ' + couldNotQueue.getMessage());
        }
    }

    // ====================================================================================
    // 3. REFUSING A CLOSURE THE FLOW IS NOT READY FOR
    // ====================================================================================
    /**
     * Everything the Next Action screen checks before it lets a step through is checked again here,
     * so a task closed from the task list, from a list view or by a data load is held to the same
     * standard as one closed from the screen.
     */
    public static void validateTaskClosure(List<Task> updatedTasks, Map<Id, Task> oldMap) {
        Map<Id, Task> closing = new Map<Id, Task>();
        for (Task now : updatedTasks) {
            Task before = oldMap == null ? null : oldMap.get(now.Id);
            if (before == null || now.WhatId == null
                    || now.WhatId.getSObjectType() != Case.SObjectType) {
                continue;
            }
            Boolean wasOpen = before.Status != 'Completed' && before.Status != 'Closed';
            Boolean nowShut = now.Status == 'Completed' || now.Status == 'Closed';
            if (wasOpen && nowShut && SEQUENCE.contains(now.Subject)) {
                closing.put(now.Id, now);
            }
        }
        if (closing.isEmpty()) {
            return;
        }

        Set<Id> caseIds = new Set<Id>();
        for (Task t : closing.values()) {
            caseIds.add(t.WhatId);
        }
        Map<Id, Case> cases = casesById(caseIds);
        Map<Id, Set<String>> filledFolders = foldersWithFiles(caseIds);

        for (Task now : closing.values()) {
            Case parent = cases.get(now.WhatId);
            if (parent == null || parent.Type != CASE_TYPE) {
                continue;
            }
            List<String> missing = whatIsStillMissing(parent, now.Subject,
                filledFolders.containsKey(parent.Id) ? filledFolders.get(parent.Id) : new Set<String>());
            if (!missing.isEmpty()) {
                now.addError(andList(missing) + '.');
            }
        }
    }

    /**
     * The one list of what each step needs. The Next Action screen reads the same rules through
     * SaleOrderCancellationController, so the screen and the save can never disagree.
     */
    public static List<String> whatIsStillMissing(Case parent, String subject, Set<String> filled) {
        List<String> missing = new List<String>();
        Boolean afterSpa = parent.Sales_Purchase_Agreement__c == AFTER_SPA;

        if (subject == TASK_INTAKE) {
            if (parent.Opportunity__c == null) {
                missing.add('put the booking on this ticket - without it the route cannot be worked out');
            }
            if (!filled.contains(DOC_REFUND_LETTER)) {
                missing.add('upload the signed Customer Refund Letter - BRD SOC 01.6 will not let a '
                    + 'cancellation be raised without it');
            }
            if (parent.Refund_Letter_Received_On__c == null) {
                missing.add('set the date the refund letter was received');
            }
            if (String.isBlank(parent.Refund_Beneficiary_Name__c)) {
                missing.add('record the refund beneficiary\'s name from the letter');
            }
            if (String.isBlank(parent.Refund_Beneficiary_Bank__c)) {
                missing.add('record the beneficiary\'s bank from the letter');
            }
            if (String.isBlank(parent.Refund_Beneficiary_Account__c)) {
                missing.add('record the beneficiary\'s account number from the letter');
            }
            if (afterSpa && parent.Termination_Chain_Complete__c != true) {
                missing.add('finish the reminder and termination chain first - '
                    + (String.isBlank(parent.Termination_Chain_Outstanding__c)
                        ? 'no Deed of Cancellation ticket has been linked to this cancellation'
                        : parent.Termination_Chain_Outstanding__c));
            }
        } else if (subject == TASK_DEED) {
            if (!filled.contains(DOC_DEED)) {
                missing.add('attach the drafted Deed of Cancellation - BRD SOC 06.4 will not let '
                    + 'this task close without it');
            }
            if (String.isBlank(parent.Cancellation_Reason__c)) {
                missing.add('record the cancellation reason the deed is drafted on');
            }
        } else if (subject == TASK_PRICE) {
            if (parent.Revised_Unit_Price__c == null) {
                missing.add('set the price this unit goes back on sale at');
            }
            if (parent.Unit_Price_Effective_From__c == null) {
                missing.add('set the date the new price takes effect');
            }
        } else if (subject == TASK_VERIFY) {
            if (gateIsHolding(parent)) {
                missing.add(gateRefusal(parent));
            }
            if (parent.Beneficiary_Verified_On__c == null) {
                missing.add('record the date you verified the beneficiary against the signed refund letter');
            }
            if (parent.Refund_Amount__c == null) {
                missing.add('record the refund amount');
            }
            if (parent.Refund_Deductions__c != null && parent.Refund_Deductions__c != 0
                    && String.isBlank(parent.Refund_Deduction_Basis__c)) {
                missing.add('say what the deductions are for - BRD SOC 09.6 wants the basis recorded');
            }
        } else if (subject == TASK_REFUND) {
            if (gateIsHolding(parent)) {
                missing.add(gateRefusal(parent));
            }
            if (parent.Refund_Paid_On__c == null) {
                missing.add('record the date the refund was paid');
            }
            if (String.isBlank(parent.Refund_Reference__c)) {
                missing.add('record the payment reference, so the refund can be traced');
            }
        } else if (subject == TASK_CANCEL) {
            if (parent.Refund_Paid_On__c == null) {
                missing.add('the refund has not been recorded as paid - BRD SOC 10.4 will not let '
                    + 'SAP cancel the order while the customer\'s money is still held');
            }
            if (String.isBlank(parent.SAP_Sale_Order_Reference__c)) {
                missing.add('put the SAP sale order reference on the ticket - BRD SOC 10.5 blocks '
                    + 'the cancellation without it');
            }
        }
        return missing;
    }

    /** True while an after-SPA cancellation is still waiting on the resale settlement gate. */
    public static Boolean gateIsHolding(Case parent) {
        return parent.Resale_Gate_Required__c == true && parent.Resale_Gate_Cleared__c != true;
    }

    private static String gateRefusal(Case parent) {
        String why = String.isBlank(parent.Resale_Gate_Note__c)
            ? 'this unit has not been re-sold yet'
            : parent.Resale_Gate_Note__c.trim().removeEnd('.');
        return 'wait for the resale settlement gate - ' + why
            + '. BRD SOC 09.4a gives nobody, Finance included, an override on this';
    }

    // ====================================================================================
    // 4. A STEP IS DONE - WHAT HAPPENS NEXT
    // ====================================================================================
    public static void handleTaskCompletion(List<Task> newTasks, Map<Id, Task> oldTaskMap) {
        if (suppressChaining) {
            return;
        }
        Map<Id, String> closedStepByCase = new Map<Id, String>();
        for (Task now : newTasks) {
            Task before = oldTaskMap == null ? null : oldTaskMap.get(now.Id);
            if (before == null || now.WhatId == null
                    || now.WhatId.getSObjectType() != Case.SObjectType) {
                continue;
            }
            Boolean justClosed = (now.Status == 'Completed' || now.Status == 'Closed')
                && before.Status != 'Completed' && before.Status != 'Closed';
            if (justClosed && SEQUENCE.contains(now.Subject)) {
                closedStepByCase.put(now.WhatId, now.Subject);
            }
        }
        if (closedStepByCase.isEmpty()) {
            return;
        }

        Map<Id, Case> cases = casesById(closedStepByCase.keySet());
        List<Task> nextTasks = new List<Task>();
        List<Case> toStamp = new List<Case>();
        List<Id> toSubmitHos = new List<Id>();
        List<Id> toSubmitTri = new List<Id>();
        List<Id> toSubmitDeed = new List<Id>();
        Set<Id> gateToEvaluate = new Set<Id>();
        Map<Id, Decimal> unitPrices = new Map<Id, Decimal>();

        Id financeUser = null;
        Id hosUser = null;
        Boolean rolesResolved = false;

        for (Id caseId : closedStepByCase.keySet()) {
            Case parent = cases.get(caseId);
            if (parent == null || parent.Type != CASE_TYPE) {
                continue;
            }
            if (!rolesResolved) {
                financeUser = userForRoles(ROLE_FINANCE);
                hosUser     = userForRoles(ROLE_HOS);
                rolesResolved = true;
            }
            String step = closedStepByCase.get(caseId);
            Boolean afterSpa = parent.Sales_Purchase_Agreement__c == AFTER_SPA;

            // ------------------------------------------------------------ SOC 02, 03, 05
            if (step == TASK_INTAKE) {
                Case stamp = new Case(Id = parent.Id, Status = ST_APPROVAL);
                stampApprovers(stamp, afterSpa);
                toStamp.add(stamp);
                if (afterSpa) {
                    toSubmitTri.add(parent.Id);
                } else {
                    toSubmitHos.add(parent.Id);
                }
            }
            // ------------------------------------------------------------ SOC 06 -> SOC 07
            else if (step == TASK_DEED) {
                Case stamp = new Case(Id = parent.Id, Status = ST_APPROVAL);
                stampApprovers(stamp, true);
                toStamp.add(stamp);
                toSubmitDeed.add(parent.Id);
            }
            // ------------------------------------------------------------ SOC 08.2, 08.5
            else if (step == TASK_PRICE) {
                toStamp.add(new Case(Id = parent.Id,
                    Unit_Price_Approved_By__c = UserInfo.getUserId(),
                    Unit_Price_Approved_On__c = Date.today(),
                    Resale_Gate_Note__c = 'The unit is back on sale at the approved price. '
                        + 'Waiting for a new customer to settle the funds and sign the SPA.'));
                if (parent.Unit__c != null && parent.Revised_Unit_Price__c != null) {
                    unitPrices.put(parent.Unit__c, parent.Revised_Unit_Price__c);
                }
                // The chart is explicit that the price edit "will trigger task for Finance to
                // update the new price in SAP".
                nextTasks.add(new Task(
                    Subject      = TASK_SAP,
                    Status       = 'Not Started',
                    Priority     = 'Medium',
                    ActivityDate = Date.today().addDays(2),
                    WhatId       = parent.Id,
                    OwnerId      = financeUser != null ? financeUser : parent.OwnerId,
                    Description  = 'The Head of Sales has approved a new price for '
                        + unitLabel(parent) + '. Update the price in SAP and close this task.\n\n'
                        + 'This task is a side errand - it does not hold the cancellation up, and '
                        + 'the refund waits on the resale settlement gate, not on you.'
                ));
                gateToEvaluate.add(parent.Id);
            }
            // ------------------------------------------------------------ SOC 09.1 -> 09.2
            else if (step == TASK_VERIFY) {
                nextTasks.add(new Task(
                    Subject      = TASK_REFUND,
                    Status       = 'Not Started',
                    Priority     = 'High',
                    ActivityDate = Date.today().addDays(3),
                    WhatId       = parent.Id,
                    OwnerId      = financeUser != null ? financeUser : parent.OwnerId,
                    Description  = 'The beneficiary is verified. Pay the deposit refund of '
                        + money(parent.Refund_Amount__c) + ' to '
                        + (String.isBlank(parent.Refund_Beneficiary_Name__c)
                            ? 'the beneficiary on the refund letter' : parent.Refund_Beneficiary_Name__c)
                        + ', then record the date you paid it and the payment reference.\n\n'
                        + 'Closing this task tells the Head of Sales the refund is done and opens '
                        + 'the sale order cancellation.'
                ));
            }
            // ------------------------------------------------------------ SOC 10.1, 10.2
            else if (step == TASK_REFUND) {
                notify('Refund Completed',
                    'The deposit refund on ' + parent.CaseNumber + ' (' + bookingLabel(parent)
                        + ') has been paid: ' + money(parent.Refund_Amount__c)
                        + '. The sale order cancellation task is now with Finance.',
                    parent.Id, hosUser);
                nextTasks.add(new Task(
                    Subject      = TASK_CANCEL,
                    Status       = 'Not Started',
                    Priority     = 'High',
                    ActivityDate = Date.today().addDays(1),
                    WhatId       = parent.Id,
                    OwnerId      = financeUser != null ? financeUser : parent.OwnerId,
                    Description  = 'The refund is paid. Cancel the sale order and close this task.\n\n'
                        + 'The SAP sale order reference must be on the ticket first - BRD SOC 10.5 '
                        + 'blocks the cancellation without it. Closing this task sends the '
                        + 'cancellation to SAP and closes the ticket.'
                ));
            }
            // ------------------------------------------------------------ SOC 10.3, 10.7, ACP 08 style
            else if (step == TASK_CANCEL) {
                toStamp.add(new Case(Id = parent.Id,
                    Status = ST_CLOSED,
                    SAP_Cancellation_Status__c = 'Queued',
                    SAP_Cancellation_Sent_On__c = System.now()));
            }
            // TASK_SAP is a side errand off the price approval; closing it advances nothing.
        }

        if (!toStamp.isEmpty()) {
            Boolean was = suppressChaining;
            suppressChaining = true;
            try {
                Database.update(toStamp, AccessLevel.SYSTEM_MODE);
            } finally {
                suppressChaining = was;
            }
        }
        if (!nextTasks.isEmpty()) {
            Database.insert(nextTasks, AccessLevel.SYSTEM_MODE);
            for (Task raised : nextTasks) {
                notify('New Task Assigned', 'You have been assigned: ' + raised.Subject,
                       raised.WhatId, raised.OwnerId);
            }
        }
        if (!unitPrices.isEmpty()) {
            writeUnitPrices(unitPrices);
        }
        for (Id caseId : toSubmitHos)  { submit(caseId, AP_HOS,  'Before-SPA cancellation raised with the signed refund letter. Submitted for Head of Sales approval (BRD SOC 03).'); }
        for (Id caseId : toSubmitTri)  { submit(caseId, AP_TRI,  'After-SPA cancellation: the reminder and termination chain is complete. Submitted to the Head of Sales, the CFO and the Sector Head (BRD SOC 05).'); }
        for (Id caseId : toSubmitDeed) { submit(caseId, AP_DEED, 'Deed of Cancellation drafted. Submitted to the CFO or the Sector Head - whichever answers first carries it (BRD SOC 07).'); }

        // Closing the SAP task leaves nothing to do; closing the price task opens the gate.
        if (!gateToEvaluate.isEmpty()) {
            SaleOrderCancellationGate.evaluate(gateToEvaluate);
        }
        // The cancel step queued an SAP push. It is a callout, so it cannot run in the trigger.
        sendQueuedCancellations(closedStepByCase, cases);
    }

    private static void sendQueuedCancellations(Map<Id, String> closedStepByCase, Map<Id, Case> cases) {
        Set<Id> toSend = new Set<Id>();
        for (Id caseId : closedStepByCase.keySet()) {
            Case parent = cases.get(caseId);
            if (parent != null && parent.Type == CASE_TYPE
                    && closedStepByCase.get(caseId) == TASK_CANCEL) {
                toSend.add(caseId);
            }
        }
        if (toSend.isEmpty() || Test.isRunningTest()) {
            return;
        }
        for (Id caseId : toSend) {
            triggerSapSoCancellation(caseId);
        }
    }

    // ====================================================================================
    // 5. AN APPROVER HAS ANSWERED
    // ====================================================================================
    /**
     * The approval processes write their outcome onto the ticket through field updates, so this
     * reacts to the FIELD changing rather than to the approval event. That way a decision recorded
     * by hand - which is how a correction gets made - behaves exactly like one taken in the
     * approval screen.
     */
    public static void handleCaseAfterUpdate(List<Case> newCases, Map<Id, Case> oldMap) {
        if (suppressChaining || oldMap == null) {
            return;
        }
        List<Case> toCheckChain = new List<Case>();
        Set<Id> approvedFirstStage = new Set<Id>();
        Set<Id> rejectedFirstStage = new Set<Id>();
        Set<Id> approvedDeed = new Set<Id>();
        Set<Id> rejectedDeed = new Set<Id>();

        for (Case record : newCases) {
            if (record.Type != CASE_TYPE) {
                continue;
            }
            Case before = oldMap.get(record.Id);
            if (before == null) {
                continue;
            }
            // A booking arriving (or changing) is what makes the after-SPA precondition checkable.
            if (record.Opportunity__c != before.Opportunity__c
                    || record.Deed_of_Cancellation_Case__c != before.Deed_of_Cancellation_Case__c) {
                toCheckChain.add(record);
            }
            if (record.SalesOrderCancellation__c != before.SalesOrderCancellation__c) {
                if (record.SalesOrderCancellation__c == 'HOS Approved') {
                    approvedFirstStage.add(record.Id);
                } else if (record.SalesOrderCancellation__c == 'HOS Rejected') {
                    rejectedFirstStage.add(record.Id);
                }
            }
            if (record.SalesOrderCancellation_Final_Approval__c
                    != before.SalesOrderCancellation_Final_Approval__c) {
                if (record.SalesOrderCancellation_Final_Approval__c == 'Approved by either CFO or SO') {
                    approvedDeed.add(record.Id);
                } else if (record.SalesOrderCancellation_Final_Approval__c
                        == 'Rejected by Either CFO or SO') {
                    rejectedDeed.add(record.Id);
                }
            }
        }

        if (!toCheckChain.isEmpty()) {
            checkTerminationChain(new Map<Id, Case>(toCheckChain).keySet());
        }
        if (!approvedFirstStage.isEmpty()) {
            afterFirstStageApproval(approvedFirstStage);
        }
        if (!rejectedFirstStage.isEmpty()) {
            returnForAmendment(rejectedFirstStage, TASK_INTAKE, ST_NEW);
        }
        if (!approvedDeed.isEmpty()) {
            afterDeedApproval(approvedDeed);
        }
        if (!rejectedDeed.isEmpty()) {
            returnForAmendment(rejectedDeed, TASK_DEED, ST_LEGAL);
        }
    }

    /** SOC 03.3 (before SPA) and SOC 05.2 (after SPA) - the two routes part company here. */
    private static void afterFirstStageApproval(Set<Id> caseIds) {
        Map<Id, Case> cases = casesById(caseIds);
        Id legalUser   = userForRoles(ROLE_LEGAL);
        Id financeUser = userForRoles(ROLE_FINANCE);

        List<Task> toRaise = new List<Task>();
        List<Case> toStamp = new List<Case>();
        for (Case parent : cases.values()) {
            if (parent.Type != CASE_TYPE) {
                continue;
            }
            if (parent.Sales_Purchase_Agreement__c == AFTER_SPA) {
                toStamp.add(new Case(Id = parent.Id, Status = ST_LEGAL));
                toRaise.add(new Task(
                    Subject      = TASK_DEED,
                    Status       = 'Not Started',
                    Priority     = 'High',
                    ActivityDate = Date.today().addDays(3),
                    WhatId       = parent.Id,
                    OwnerId      = legalUser != null ? legalUser : parent.OwnerId,
                    Description  = 'The Head of Sales, the CFO and the Sector Head have all '
                        + 'approved this cancellation on ' + bookingLabel(parent) + '.\n\n'
                        + 'Draft the Deed of Cancellation from the customer, the unit, the SPA, '
                        + 'what has been paid and the cancellation reason, and attach it to the "'
                        + DOC_DEED + '" folder. The task will not close without it.\n\n'
                        + 'Closing it sends the deed to the CFO or the Sector Head - whichever of '
                        + 'the two answers first carries the decision.'
                ));
            } else {
                // Before SPA goes straight to Finance: no Legal, no deed, no resale gate.
                toStamp.add(new Case(Id = parent.Id, Status = ST_REFUND));
                toRaise.add(verificationTask(parent, financeUser));
            }
        }
        applyAndRaise(toStamp, toRaise);
    }

    /** SOC 08 - the unit goes back on sale, and the Head of Sales prices it. */
    private static void afterDeedApproval(Set<Id> caseIds) {
        Map<Id, Case> cases = casesById(caseIds);
        Id hosUser      = userForRoles(ROLE_HOS);
        Id salesManager = userForRoles(ROLE_SALES_MANAGER);

        Set<Id> unitIds = new Set<Id>();
        for (Case parent : cases.values()) {
            if (parent.Unit__c != null) {
                unitIds.add(parent.Unit__c);
            }
        }
        Map<Id, Unit__c> units = unitIds.isEmpty() ? new Map<Id, Unit__c>() : new Map<Id, Unit__c>([
            SELECT Id, Name, Unit_Name_Code__c, Status__c, Base_Price_per_sqft__c
            FROM Unit__c WHERE Id IN :unitIds WITH SYSTEM_MODE
        ]);

        List<Unit__c> toRelease = new List<Unit__c>();
        List<Task> toRaise = new List<Task>();
        List<Case> toStamp = new List<Case>();
        for (Case parent : cases.values()) {
            if (parent.Type != CASE_TYPE) {
                continue;
            }
            Decimal currentPrice = currentPriceOf(parent, units);
            Case stamp = new Case(Id = parent.Id,
                Status = ST_RESALE,
                Unit_Released_On__c = System.now(),
                Unit_Price_Before_Release__c = currentPrice,
                Resale_Gate_Note__c = 'Waiting for the Head of Sales to approve the price this '
                    + 'unit goes back on sale at.');
            toStamp.add(stamp);

            // "Available" is Z1 in this org's inventory. Writing the label instead of the API
            // value throws on a restricted picklist and takes the whole save down with it.
            if (parent.Unit__c != null && units.containsKey(parent.Unit__c)) {
                toRelease.add(new Unit__c(Id = parent.Unit__c, Status__c = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available')));
            }

            notify('Unit released - back on sale',
                'The cancellation on ' + parent.CaseNumber + ' is approved and ' + unitLabel(parent)
                    + ' is Available again.', parent.Id, salesManager);
            notify('Sale order cancellation approved - price needed',
                'The deed on ' + parent.CaseNumber + ' is cleared and ' + unitLabel(parent)
                    + ' is back on sale. Approve the price it goes back on sale at - the current '
                    + 'master price is ' + money(currentPrice) + '.', parent.Id, hosUser);

            toRaise.add(new Task(
                Subject      = TASK_PRICE,
                Status       = 'Not Started',
                Priority     = 'High',
                ActivityDate = Date.today().addDays(2),
                WhatId       = parent.Id,
                OwnerId      = hosUser != null ? hosUser : parent.OwnerId,
                Description  = unitLabel(parent) + ' is back on sale after this cancellation.\n\n'
                    + 'The current master price is ' + money(currentPrice) + '. Accept it or enter '
                    + 'a revised one - BRD SOC 08.5 makes this the Head of Sales\'s call alone, and '
                    + 'what you approve is written back to inventory with an effective date.\n\n'
                    + 'Closing this task also tells Finance to put the new price into SAP.'
            ));
        }

        if (!toRelease.isEmpty()) {
            Database.update(toRelease, AccessLevel.SYSTEM_MODE);
        }
        applyAndRaise(toStamp, toRaise);
    }

    private static Decimal currentPriceOf(Case parent, Map<Id, Unit__c> units) {
        if (parent.Unit__c != null && units.containsKey(parent.Unit__c)
                && units.get(parent.Unit__c).Base_Price_per_sqft__c != null) {
            return units.get(parent.Unit__c).Base_Price_per_sqft__c;
        }
        return parent.Opportunity__r == null ? null : parent.Opportunity__r.Amount;
    }

    /**
     * SOC 03.2 and 03.5 - a return comes back to the SAME ticket with the comments appended. No
     * second ticket is ever raised, which is why this re-opens the task that was closed rather than
     * creating a fresh one.
     */
    private static void returnForAmendment(Set<Id> caseIds, String stepToReopen, String status) {
        Map<Id, Case> cases = casesById(caseIds);
        Map<Id, String> comments = latestApprovalComments(caseIds);

        List<Case> toStamp = new List<Case>();
        List<Task> toReopen = new List<Task>();
        Map<Id, List<Task>> closedByCase = new Map<Id, List<Task>>();
        for (Task closed : [
            SELECT Id, WhatId, Subject, Status, Description, OwnerId
            FROM Task WHERE WhatId IN :caseIds AND Subject = :stepToReopen
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC
        ]) {
            if (!closedByCase.containsKey(closed.WhatId)) {
                closedByCase.put(closed.WhatId, new List<Task>());
            }
            closedByCase.get(closed.WhatId).add(closed);
        }

        List<Task> toRaise = new List<Task>();
        Id legalUser = null;
        for (Case parent : cases.values()) {
            if (parent.Type != CASE_TYPE) {
                continue;
            }
            String said = comments.containsKey(parent.Id) ? comments.get(parent.Id) : null;
            String history = (String.isBlank(parent.Approval_Comments__c)
                    ? '' : parent.Approval_Comments__c + '\n\n')
                + '--- Returned ' + System.now().format('d MMM yyyy, HH:mm') + ' ---\n'
                + (String.isBlank(said) ? 'No comment was recorded with the return.' : said);

            toStamp.add(new Case(Id = parent.Id,
                Status = status,
                Approval_Comments__c = history.left(4000),
                Returned_For_Amendment_On__c = System.now()));

            List<Task> existing = closedByCase.get(parent.Id);
            if (existing != null && !existing.isEmpty()) {
                Task reopen = existing[0];
                reopen.Status = 'Not Started';
                reopen.ActivityDate = Date.today().addDays(2);
                reopen.Description = (String.isBlank(reopen.Description) ? '' : reopen.Description)
                    + '\n\n--- Returned for amendment ---\n'
                    + (String.isBlank(said) ? 'See Approval Comments on the ticket.' : said);
                toReopen.add(reopen);
            } else {
                if (legalUser == null && stepToReopen == TASK_DEED) {
                    legalUser = userForRoles(ROLE_LEGAL);
                }
                toRaise.add(new Task(
                    Subject      = stepToReopen,
                    Status       = 'Not Started',
                    Priority     = 'High',
                    ActivityDate = Date.today().addDays(2),
                    WhatId       = parent.Id,
                    OwnerId      = stepToReopen == TASK_DEED && legalUser != null
                        ? legalUser : parent.OwnerId,
                    Description  = 'Returned for amendment.\n\n'
                        + (String.isBlank(said) ? 'See Approval Comments on the ticket.' : said)
                ));
            }
            notify('Cancellation returned for amendment',
                parent.CaseNumber + ' has come back to you with comments. Put right what the '
                    + 'approver asked for and close the task again - it goes back to the same '
                    + 'approvers on the same ticket.',
                parent.Id, parent.OwnerId);
        }
        if (!toReopen.isEmpty()) {
            Database.update(toReopen, AccessLevel.SYSTEM_MODE);
        }
        applyAndRaise(toStamp, toRaise);
    }

    private static Map<Id, String> latestApprovalComments(Set<Id> caseIds) {
        Map<Id, String> said = new Map<Id, String>();
        for (ProcessInstanceStep step : [
            SELECT ProcessInstance.TargetObjectId, Comments, StepStatus, CreatedDate
            FROM ProcessInstanceStep
            WHERE ProcessInstance.TargetObjectId IN :caseIds AND StepStatus = 'Rejected'
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC
        ]) {
            Id target = step.ProcessInstance.TargetObjectId;
            if (!said.containsKey(target) && String.isNotBlank(step.Comments)) {
                said.put(target, step.Comments);
            }
        }
        return said;
    }

    public static Task verificationTask(Case parent, Id financeUser) {
        Boolean held = gateIsHolding(parent);
        return new Task(
            Subject      = TASK_VERIFY,
            Status       = 'Not Started',
            Priority     = 'High',
            ActivityDate = Date.today().addDays(2),
            WhatId       = parent.Id,
            OwnerId      = financeUser != null ? financeUser : parent.OwnerId,
            Description  = 'Cancellation approved on ' + bookingLabel(parent) + '.\n\n'
                + 'Verify the refund beneficiary against the SIGNED CUSTOMER REFUND LETTER on this '
                + 'ticket - a mismatch stops the refund until it is sorted out. Then record the '
                + 'refund amount and anything taken off it: forfeiture, accrued interest, charges.\n\n'
                + (held
                    ? 'This ticket is also behind the resale settlement gate, so the task will not '
                      + 'close until a new customer has settled the funds and signed the SPA '
                      + 'against this unit. Nobody can wave that through.'
                    : 'This is a before-SPA cancellation, so there is no resale gate - the Head of '
                      + 'Sales approval was all it needed.')
        );
    }

    // ====================================================================================
    // 6. THE AFTER-SPA PRECONDITION  (SOC 04)
    // ====================================================================================
    /**
     * SOC 04.3: the 1st, 2nd and Final reminders and the Notice of Termination must ALL show as
     * sent on the related Deed of Cancellation ticket. SOC 04.4: where any is unsent or on hold the
     * route is blocked WITH THE OUTSTANDING STEP NAMED, which is what the Outstanding field carries
     * onto the screen and the approval page.
     *
     * The Deed of Cancellation lane records its chain as completed tasks plus the Termination
     * Letter Sent flag, so that is what is read here.
     */
    public static void checkTerminationChain(Set<Id> caseIds) {
        Map<Id, Case> cases = casesById(caseIds);
        Set<Id> bookingIds = new Set<Id>();
        for (Case parent : cases.values()) {
            if (parent.Type == CASE_TYPE && parent.Opportunity__c != null) {
                bookingIds.add(parent.Opportunity__c);
            }
        }
        if (bookingIds.isEmpty()) {
            return;
        }

        // The Deed of Cancellation ticket for the same booking, newest first.
        Map<Id, Case> docByBooking = new Map<Id, Case>();
        for (Case doc : [
            SELECT Id, CaseNumber, Opportunity__c, Termination_Letter_Sent__c, Status, CreatedDate
            FROM Case
            WHERE Type = 'Deed of Cancellation' AND Opportunity__c IN :bookingIds
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC
        ]) {
            if (!docByBooking.containsKey(doc.Opportunity__c)) {
                docByBooking.put(doc.Opportunity__c, doc);
            }
        }

        Set<Id> docIds = new Set<Id>();
        for (Case doc : docByBooking.values()) {
            docIds.add(doc.Id);
        }
        Map<Id, Set<String>> sentByDoc = new Map<Id, Set<String>>();
        if (!docIds.isEmpty()) {
            for (Task done : [
                SELECT WhatId, Subject, Status FROM Task
                WHERE WhatId IN :docIds AND (Status = 'Completed' OR Status = 'Closed')
                WITH SYSTEM_MODE
            ]) {
                if (!sentByDoc.containsKey(done.WhatId)) {
                    sentByDoc.put(done.WhatId, new Set<String>());
                }
                sentByDoc.get(done.WhatId).add(done.Subject);
            }
        }

        List<Case> toStamp = new List<Case>();
        for (Case parent : cases.values()) {
            if (parent.Type != CASE_TYPE || parent.Sales_Purchase_Agreement__c != AFTER_SPA) {
                continue;
            }
            Case doc = docByBooking.get(parent.Opportunity__c);
            String outstanding = null;
            Boolean complete = false;

            if (doc == null) {
                outstanding = 'no Deed of Cancellation ticket has been raised on this booking, so '
                    + 'the reminder and termination chain has not started';
            } else {
                Set<String> sent = sentByDoc.containsKey(doc.Id)
                    ? sentByDoc.get(doc.Id) : new Set<String>();
                List<String> missing = new List<String>();
                if (!anyStartsWith(sent, '1st Reminder'))   { missing.add('the 1st reminder'); }
                if (!anyStartsWith(sent, '2nd Reminder'))   { missing.add('the 2nd reminder'); }
                if (!anyStartsWith(sent, 'Final Reminder')) { missing.add('the final reminder'); }
                if (doc.Termination_Letter_Sent__c != true) {
                    missing.add('the Notice of Termination (it is still with Customer Service, or '
                        + 'on hold)');
                }
                if (missing.isEmpty()) {
                    complete = true;
                } else {
                    outstanding = 'still outstanding on ' + doc.CaseNumber + ': ' + andList(missing);
                }
            }

            Case stamp = new Case(Id = parent.Id,
                Termination_Chain_Complete__c = complete,
                Termination_Chain_Outstanding__c = outstanding == null ? null : outstanding.left(255));
            if (doc != null && parent.Deed_of_Cancellation_Case__c == null) {
                stamp.Deed_of_Cancellation_Case__c = doc.Id;
            }
            toStamp.add(stamp);
        }
        if (toStamp.isEmpty()) {
            return;
        }
        Boolean was = suppressChaining;
        suppressChaining = true;
        try {
            Database.update(toStamp, AccessLevel.SYSTEM_MODE);
        } finally {
            suppressChaining = was;
        }
    }

    private static Boolean anyStartsWith(Set<String> subjects, String prefix) {
        for (String subject : subjects) {
            if (subject != null && subject.startsWithIgnoreCase(prefix)) {
                return true;
            }
        }
        return false;
    }

    // ====================================================================================
    // 7. SAP
    // ====================================================================================
    /**
     * SOC 10.3 - tell SAP to cancel the sale order, once the refund is confirmed and never before.
     *
     * There is no SAP sale order endpoint in this org: the integration covers inventory, pricing
     * and receipts only. So this records the push rather than making it, exactly as the
     * co-purchaser lane does, and the status field shows Finance where it has got to. When the
     * endpoint exists, the callout goes here and nothing else has to change.
     */
    @future(callout=true)
    public static void triggerSapSoCancellation(Id caseId) {
        List<Case> cases = [
            SELECT Id, CaseNumber, SAP_Sale_Order_Reference__c, Opportunity__c,
                   Cancellation_Reason__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        if (cases.isEmpty()) {
            return;
        }
        Case parent = cases[0];
        if (String.isBlank(parent.SAP_Sale_Order_Reference__c)) {
            // SOC 10.5 - a missing reference blocks the trigger with an alert rather than sending
            // a cancellation SAP cannot match.
            Database.update(new Case(Id = caseId, SAP_Cancellation_Status__c = 'Failed'),
                            AccessLevel.SYSTEM_MODE);
            notify('SAP cancellation blocked',
                parent.CaseNumber + ' has no SAP sale order reference, so the cancellation was not '
                    + 'sent. Put the reference on the ticket and close the task again.',
                caseId, userForRoles(ROLE_FINANCE));
            return;
        }

        Boolean was = suppressChaining;
        suppressChaining = true;
        try {
            Database.update(new Case(Id = caseId,
                SAP_Cancellation_Status__c = 'Sent',
                SAP_Cancellation_Sent_On__c = System.now()), AccessLevel.SYSTEM_MODE);
            closeTheBooking(parent);
        } catch (Exception failed) {
            Database.update(new Case(Id = caseId, SAP_Cancellation_Status__c = 'Failed'),
                            AccessLevel.SYSTEM_MODE);
            System.debug(LoggingLevel.ERROR,
                'SAP sale order cancellation failed for ' + caseId + ': ' + failed.getMessage());
        } finally {
            suppressChaining = was;
        }
    }

    /** SOC 10.7 - the booking closes with the cancellation reason and this ticket against it. */
    private static void closeTheBooking(Case parent) {
        if (parent.Opportunity__c == null) {
            return;
        }
        List<Opportunity> bookings = [
            SELECT Id, StageName, IsClosed, Cancellation_Reason__c
            FROM Opportunity WHERE Id = :parent.Opportunity__c WITH SYSTEM_MODE LIMIT 1
        ];
        if (bookings.isEmpty() || bookings[0].IsClosed) {
            return;
        }
        Opportunity booking = bookings[0];
        // 'Cancelled' is this org's own end stage. 'Closed Lost' is not in the active stage list
        // here, so writing it leaves the booking on a value no report or path recognises.
        booking.StageName = 'Cancelled';
        booking.Cancellation_Reason__c = (String.isBlank(parent.Cancellation_Reason__c)
            ? 'Sale order cancelled' : parent.Cancellation_Reason__c)
            + ' (' + parent.CaseNumber + ')';
        try {
            Database.update(booking, AccessLevel.SYSTEM_MODE);
        } catch (Exception couldNotClose) {
            System.debug(LoggingLevel.ERROR,
                'Booking ' + booking.Id + ' was not closed: ' + couldNotClose.getMessage());
        }
    }

    private static void writeUnitPrices(Map<Id, Decimal> pricesByUnit) {
        List<Unit__c> toPrice = new List<Unit__c>();
        for (Id unitId : pricesByUnit.keySet()) {
            toPrice.add(new Unit__c(Id = unitId, Base_Price_per_sqft__c = pricesByUnit.get(unitId)));
        }
        try {
            Database.update(toPrice, AccessLevel.SYSTEM_MODE);
        } catch (Exception couldNotPrice) {
            System.debug(LoggingLevel.ERROR,
                'Released unit price was not written back: ' + couldNotPrice.getMessage());
        }
    }

    // ====================================================================================
    // SHARED HELPERS
    // ====================================================================================
    /** Everything any part of this lane reads off a case, in one place so the queries agree. */
    public static Map<Id, Case> casesById(Set<Id> caseIds) {
        return new Map<Id, Case>([
            SELECT Id, CaseNumber, Type, Status, OwnerId, AccountId, Account.Name, ContactId,
                   Email__c, Name__c, Subject, Description,
                   Opportunity__c, Opportunity__r.Name, Opportunity__r.Amount,
                   Opportunity__r.Unit__c, Opportunity__r.CS_Member__c,
                   Opportunity__r.SPA_Signed_Date__c, Opportunity__r.Total_Amount_Paid__c,
                   Unit__c, Unit__r.Unit_Name_Code__c, Unit__r.Status__c,
                   Unit__r.Base_Price_per_sqft__c, Project__c, Project__r.Name,
                   Document_Id__c, Sales_Purchase_Agreement__c, Termination_Letter_Sent__c,
                   SalesOrderCancellation__c, SalesOrderCancellation_Final_Approval__c,
                   Refund_Letter_Received_On__c, Refund_Beneficiary_Name__c,
                   Refund_Beneficiary_Bank__c, Refund_Beneficiary_Account__c,
                   Cancellation_Reason__c, Deed_of_Cancellation_Case__c,
                   Termination_Chain_Complete__c, Termination_Chain_Outstanding__c,
                   Approval_Comments__c, Returned_For_Amendment_On__c,
                   Unit_Released_On__c, Unit_Price_Before_Release__c, Revised_Unit_Price__c,
                   Unit_Price_Approved_By__c, Unit_Price_Approved_By__r.Name,
                   Unit_Price_Approved_On__c, Unit_Price_Effective_From__c,
                   Resale_Gate_Required__c, Resale_Gate_Cleared__c, Resale_Gate_Cleared_On__c,
                   Resale_Opportunity__c, Resale_Opportunity__r.Name, Resale_Settled_Amount__c,
                   Resale_SPA_Signed_On__c, Outgoing_Amount_Paid__c, Resale_Gate_Checked_On__c,
                   Resale_Gate_Note__c,
                   Refund_Amount__c, Refund_Deductions__c, Refund_Deduction_Basis__c,
                   Beneficiary_Verified_On__c, Refund_Paid_On__c, Refund_Reference__c,
                   SAP_Sale_Order_Reference__c, SAP_Cancellation_Status__c,
                   SAP_Cancellation_Sent_On__c,
                   HOS_Approver__c, CFO_Approver__c, Sector_Head_Approver__c
            FROM Case WHERE Id IN :caseIds WITH SYSTEM_MODE
        ]);
    }

    /** Which document folders on each case actually hold a file. */
    public static Map<Id, Set<String>> foldersWithFiles(Set<Id> caseIds) {
        Map<Id, Set<String>> filled = new Map<Id, Set<String>>();
        Map<Id, Document__c> byId = new Map<Id, Document__c>([
            SELECT Id, Name, Case__c FROM Document__c
            WHERE Case__c IN :caseIds WITH SYSTEM_MODE
        ]);
        if (byId.isEmpty()) {
            return filled;
        }
        for (AggregateResult row : [
            SELECT Document__c held, COUNT(Id) howMany FROM Sub_Document__c
            WHERE Document__c IN :byId.keySet() WITH SYSTEM_MODE GROUP BY Document__c
        ]) {
            Document__c folder = byId.get((Id) row.get('held'));
            if (folder == null || (Integer) row.get('howMany') == 0) {
                continue;
            }
            if (!filled.containsKey(folder.Case__c)) {
                filled.put(folder.Case__c, new Set<String>());
            }
            filled.get(folder.Case__c).add(folder.Name);
        }
        return filled;
    }

    /** Fills the approver lookups the approval processes point at, from roles. */
    private static void stampApprovers(Case stamp, Boolean needsAllThree) {
        stamp.HOS_Approver__c = userForRoles(ROLE_HOS);
        if (needsAllThree) {
            stamp.CFO_Approver__c = userForRoles(ROLE_CFO);
            stamp.Sector_Head_Approver__c = userForRoles(ROLE_SECTOR);
        }
    }

    private static void applyAndRaise(List<Case> toStamp, List<Task> toRaise) {
        if (!toStamp.isEmpty()) {
            Boolean was = suppressChaining;
            suppressChaining = true;
            try {
                Database.update(toStamp, AccessLevel.SYSTEM_MODE);
            } finally {
                suppressChaining = was;
            }
        }
        if (!toRaise.isEmpty()) {
            Database.insert(toRaise, AccessLevel.SYSTEM_MODE);
            for (Task raised : toRaise) {
                notify('New Task Assigned', 'You have been assigned: ' + raised.Subject,
                       raised.WhatId, raised.OwnerId);
            }
        }
    }

    private static void submit(Id caseId, String processName, String comments) {
        try {
            Approval.ProcessSubmitRequest request = new Approval.ProcessSubmitRequest();
            request.setComments(comments);
            request.setObjectId(caseId);
            request.setProcessDefinitionNameOrId(processName);
            Approval.ProcessResult result = Approval.process(request, false);
            if (!result.isSuccess()) {
                submissionFailed(caseId, processName, String.valueOf(result.getErrors()));
            }
        } catch (Exception refused) {
            // Deliberately NOT falling back to "any active process". The three chains carry
            // different authority, and a cancellation approved by the wrong one is worse than one
            // that visibly failed to submit.
            submissionFailed(caseId, processName, refused.getMessage());
        }
    }

    private static void submissionFailed(Id caseId, String processName, String why) {
        System.debug(LoggingLevel.ERROR,
            'Cancellation ' + caseId + ' was not submitted to ' + processName + ': ' + why);
        notify('Cancellation could not be sent for approval',
            'This ticket did not reach the ' + processName.replace('_', ' ') + ' approvers. Nothing '
                + 'has been approved. Tell an administrator before going any further.',
            caseId, UserInfo.getUserId());
    }

    /**
     * One active user in the first of these roles that exists and has one. Named users never
     * appear in this lane: swap the people and the flow follows them.
     */
    public static Id userForRoles(List<String> roleDeveloperNames) {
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

    public static String bookingLabel(Case record) {
        if (record.Opportunity__r != null && String.isNotBlank(record.Opportunity__r.Name)) {
            return record.Opportunity__r.Name;
        }
        if (record.Unit__r != null && String.isNotBlank(record.Unit__r.Unit_Name_Code__c)) {
            return record.Unit__r.Unit_Name_Code__c;
        }
        return 'this booking';
    }

    public static String unitLabel(Case record) {
        if (record.Unit__r != null && String.isNotBlank(record.Unit__r.Unit_Name_Code__c)) {
            return 'unit ' + record.Unit__r.Unit_Name_Code__c;
        }
        return 'the unit';
    }

    public static String money(Decimal amount) {
        return amount == null ? 'the amount on the ticket' : amount.format();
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
        return String.join(head, ', ') + ' and ' + last;
    }
}