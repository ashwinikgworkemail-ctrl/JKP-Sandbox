/* Author          : Nazir_Patel
   Description     : Dedicated handler for Deed of Assignment workflow:
                     - Step 1: Verify & Upload Documents (Created ON INSERT ONLY)
                     - Step 2: Payment Proof OR Confirm Payment (Finance Approval)
                     - Step 3: Approval / Rejection handling (Legal DOA Amend)
                     - Step 4: Signing -> Auto-creates New Buyer Account/Contact & links Opportunity
                     - Step 5: Upload Signed DOA -> Case Auto-Close
                     Owner assigned to Opportunity.CS_Member__c (fallback: Executive Customer Service).
                     Also tags every case, of any type, before it is saved: the customer from the
                     contact who raised it, the booking from the unit and customer, and the owner
                     from the booking's CS Member. See tagBeforeSave.
*/
public without sharing class Case_DeedOfAssignment {

    public static final String TASK_VERIFY_DOCS         = 'Verify & Upload Documents';
    public static final String TASK_PAYMENT_PROOF       = 'Upload Customer Proof of Communication for Payment';
    public static final String TASK_CONFIRM_PAYMENT_PRE = 'Confirm Payment';
    public static final String TASK_LEGAL_AMEND         = 'Confirm / amend DOA';
    public static final String TASK_SIGNING             = 'Signing';
    public static final String TASK_UPLOAD_SIGNED_DOA   = 'Upload Signed DOA';
    // The document folder the customer's promise to pay on the DOA date is filed in, named exactly
    // as the Document Master's category is named.
    @TestVisible
    private static final String DOC_PAYMENT_PROOF       = 'Payment Proof';
    // The deed Legal confirms, and the executed copy that closes the case.
    @TestVisible
    private static final String DOC_CONFIRMED_DOA       = 'Confirmed DOA';
    @TestVisible
    private static final String DOC_SIGNED_DOA          = 'Signed DOA';
    // The business profile that counts as Finance when closing the payment confirmation.
    private static final String FINANCE_PROFILE         = 'JKP - Finance';
    // The stage a booking moves to when the unit is assigned away from it.
    private static final String OPPORTUNITY_CANCELLED   = 'Cancelled';

    private static Set<Id> processedVerifyCaseIds = new Set<Id>();
    private static Set<Id> processedRejectionIds  = new Set<Id>();

    // Helper: Check if Case is Deed of Assignment
    public static Boolean isDOACase(String caseType) {
        return String.isNotBlank(caseType) && caseType.equalsIgnoreCase('Deed of Assignment');
    }

    /**
     * True when the money falls due on the day of the deed rather than beforehand.
     *
     * The picklist value is "On Date DOA"; the longer wording is the one the flowchart uses and was
     * being compared against in places, so both are accepted. This decides the branch twice - once
     * before the approval (DOA 04) and once after the deed is issued (DOA 10) - so it lives in one
     * place rather than being spelled out at each.
     */
    @TestVisible
    private static Boolean settlesOnTheDay(Case record) {
        String settlement = record == null ? null : record.Amount_Settlement_Type__c;
        return settlement != null
            && (settlement.equalsIgnoreCase('On Date DOA')
                || settlement.equalsIgnoreCase('On the date of DOA'));
    }

    // =========================================================================
    // BEFORE SAVE: TAG THE CUSTOMER, THE BOOKING AND THE OWNER
    // =========================================================================
    /**
     * The three things every case is tagged with before it is saved, whatever its type. One entry
     * point, because they are a chain and the order is the whole point:
     *
     *   1. the customer  - a case from the mobile app or the Customer Portal names only the
     *                      contact who raised it. Salesforce does fill Case.AccountId in from that
     *                      contact, but during the save, after the before triggers have run - so
     *                      without this step everything below sees a case with no customer.
     *   2. the booking   - a unit and a customer together name one Opportunity, which is what the
     *                      rest of the build reads: the tasks below, the document folders, and
     *                      step 3.
     *   3. the owner     - the booking names the Customer Service officer looking after that sale,
     *                      and the case belongs to them.
     * Each step only ever fills a blank. Anything a person set by hand survives, so a case raised
     * from an Opportunity keeps it, an account named deliberately beats the contact's, and the
     * owner follows the booking only when the booking is new to the case.
     */
    public static void tagBeforeSave(List<Case> newCases, Map<Id, Case> oldMap) {
        // Held only for the length of this one pass: a booking read on an earlier save in the same
        // transaction may have been edited since.
        bookingsSeen.clear();

        theCustomerFromTheContact(newCases);
        theCustomerFromTheBooking(newCases);
        theContactFromTheCustomer(newCases);
        theBookingFromTheUnitAndCustomer(newCases, oldMap);
        theOwnerFromTheBooking(newCases, oldMap);
    }

    // Bookings read by step 2, so step 3 does not fetch the same rows again. Cleared at the start
    // of every pass - see tagBeforeSave.
    private static Map<Id, Opportunity> bookingsSeen = new Map<Id, Opportunity>();
    // The fallback owner does not change mid-save, so it is resolved once per transaction.
    private static Id fallbackCsOwnerId;
    private static Boolean fallbackCsOwnerResolved = false;

    @TestVisible
    private static void theCustomerFromTheContact(List<Case> cases) {
        Set<Id> contactIds = new Set<Id>();
        for (Case record : cases) {
            if (record.AccountId == null && record.ContactId != null) {
                contactIds.add(record.ContactId);
            }
        }
        if (contactIds.isEmpty()) {
            return;
        }

        Map<Id, Contact> raisedBy = new Map<Id, Contact>([
            SELECT Id, AccountId FROM Contact WHERE Id IN :contactIds WITH SYSTEM_MODE
        ]);

        for (Case record : cases) {
            if (record.AccountId != null || record.ContactId == null) {
                continue;
            }
            Contact caller = raisedBy.get(record.ContactId);
            if (caller != null && caller.AccountId != null) {
                record.AccountId = caller.AccountId;
            }
        }
    }

    /**
     * A unit can carry more than one booking for the same customer. A live booking wins over one
     * the business cancelled or closed as lost, and the most recent wins among equals.
     *
     * This looks again on every save until a booking is found, not only on insert. A case raised
     * through the mobile app arrives with the unit alone: Salesforce stamps the customer on it
     * from the portal user's contact, but during the save, after the before-insert pass has
     * already been and gone. The next save is the first chance anything has to see the pair
     * whole, and for app cases that is the SharePoint folder job a second later.
     *
     * The one save left alone is the save that clears the Opportunity, so taking it off a case by
     * hand is not undone by the very same save.
     */
    @TestVisible
    /**
     * A case raised from the booking's own Cases list arrives with the Opportunity filled in and
     * nothing else - no contact, so theCustomerFromTheContact has nothing to work from and the
     * Existing Buyer section stays empty. The customer is not a guess here: it is whoever holds
     * the booking. Filling it before CaseBuyerDetails runs is what lets that section populate
     * exactly as it does for a case raised from the app.
     */
    private static void theCustomerFromTheBooking(List<Case> cases) {
        Set<Id> bookingIds = new Set<Id>();
        for (Case record : cases) {
            if (record.Opportunity__c != null && (record.AccountId == null || record.ContactId == null)) {
                bookingIds.add(record.Opportunity__c);
            }
        }
        if (bookingIds.isEmpty()) {
            return;
        }

        Map<Id, Opportunity> bookings = new Map<Id, Opportunity>([
            SELECT Id, AccountId, ContactId FROM Opportunity WHERE Id IN :bookingIds WITH SYSTEM_MODE
        ]);

        for (Case record : cases) {
            if (record.Opportunity__c == null) {
                continue;
            }
            Opportunity booking = bookings.get(record.Opportunity__c);
            if (booking == null) {
                continue;
            }
            if (record.AccountId == null) {
                record.AccountId = booking.AccountId;
            }
            if (record.ContactId == null) {
                record.ContactId = booking.ContactId;
            }
        }
    }

    /**
     * The Existing Buyer's contact. The booking's own contact is used first (theCustomerFromTheBooking);
     * where the booking has none, the customer's own contact is taken instead - but ONLY when they
     * have exactly one. With several there is no defensible way to choose, and the wrong contact on
     * a Deed of Assignment is worse than an empty field, so it is left for someone to set.
     */
    private static void theContactFromTheCustomer(List<Case> cases) {
        Set<Id> accountIds = new Set<Id>();
        for (Case record : cases) {
            if (record.ContactId == null && record.AccountId != null
                    && (isDOACase(record.Type)
                        || Case_AddingCoPurchaser.isCoPurchaserAddendum(record))) {
                accountIds.add(record.AccountId);
            }
        }
        if (accountIds.isEmpty()) {
            return;
        }

        Map<Id, Id> soleContact = new Map<Id, Id>();
        Set<Id> hasSeveral = new Set<Id>();
        for (Contact person : [
            SELECT Id, AccountId FROM Contact WHERE AccountId IN :accountIds WITH SYSTEM_MODE
        ]) {
            if (soleContact.containsKey(person.AccountId)) {
                hasSeveral.add(person.AccountId);
            } else {
                soleContact.put(person.AccountId, person.Id);
            }
        }

        for (Case record : cases) {
            if (record.ContactId != null || record.AccountId == null
                    || hasSeveral.contains(record.AccountId)) {
                continue;
            }
            Id only = soleContact.get(record.AccountId);
            if (only != null) {
                record.ContactId = only;
            }
        }
    }

    private static void theBookingFromTheUnitAndCustomer(List<Case> newCases, Map<Id, Case> oldMap) {
        Set<Id> accountIds = new Set<Id>();
        Set<Id> unitIds    = new Set<Id>();
        List<Case> waiting = new List<Case>();

        for (Case c : newCases) {
            if (c.Opportunity__c != null || c.AccountId == null || c.Unit__c == null) continue;

            Case oldCase = (oldMap != null) ? oldMap.get(c.Id) : null;
            if (oldCase != null && oldCase.Opportunity__c != null) continue;

            waiting.add(c);
            accountIds.add(c.AccountId);
            unitIds.add(c.Unit__c);
        }

        if (waiting.isEmpty()) return;

        // Newest first, so the first booking seen for a pair is already the most recent one.
        Map<String, Opportunity> bookingByPair = new Map<String, Opportunity>();
        for (Opportunity o : [
            SELECT Id, AccountId, Unit__c, StageName, IsClosed, IsWon, CS_Member__c
            FROM Opportunity
            WHERE AccountId IN :accountIds AND Unit__c IN :unitIds
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC, Id DESC
        ]) {
            bookingsSeen.put(o.Id, o);
            String pair = pairKey(o.AccountId, o.Unit__c);
            Opportunity held = bookingByPair.get(pair);
            if (held == null || (isLiveBooking(o) && !isLiveBooking(held))) {
                bookingByPair.put(pair, o);
            }
        }

        for (Case c : waiting) {
            Opportunity booking = bookingByPair.get(pairKey(c.AccountId, c.Unit__c));
            if (booking != null) {
                c.Opportunity__c = booking.Id;
            }
        }
    }

    private static String pairKey(Id accountId, Id unitId) {
        return String.valueOf(accountId) + '|' + String.valueOf(unitId);
    }

    // A booking still worth tagging. This org runs no Closed Lost stage - Cancelled is how a
    // booking dies here - but the lost test is kept so a later stage change cannot slip past.
    private static Boolean isLiveBooking(Opportunity o) {
        if (o.StageName == OPPORTUNITY_CANCELLED) return false;
        return !(o.IsClosed && !o.IsWon);
    }

    /**
     * Runs whenever the booking on the case is new to it - whether a person chose it, the case was
     * raised from it, or step 2 above just found it. Where the booking names no Customer Service
     * officer the first holder of the Executive Customer Service role takes it, and failing that
     * the case keeps the owner it came in with.
     */
    @TestVisible
    private static void theOwnerFromTheBooking(List<Case> newCases, Map<Id, Case> oldMap) {
        Set<Id> wanted = new Set<Id>();
        for (Case c : newCases) {
            if (bookingIsNewToTheCase(c, oldMap)) {
                wanted.add(c.Opportunity__c);
            }
        }
        if (wanted.isEmpty()) return;

        loadBookings(wanted);

        if (!fallbackCsOwnerResolved) {
            fallbackCsOwnerId = getUserByRole('Executive Customer Service');
            fallbackCsOwnerResolved = true;
        }

        for (Case c : newCases) {
            if (!bookingIsNewToTheCase(c, oldMap)) continue;

            Opportunity booking = bookingsSeen.get(c.Opportunity__c);
            if (booking == null) continue;

            Id newOwnerId = booking.CS_Member__c != null
                ? booking.CS_Member__c
                : (fallbackCsOwnerId != null ? fallbackCsOwnerId : c.OwnerId);
            if (newOwnerId != null) {
                c.OwnerId = newOwnerId;
            }
        }
    }

    private static Boolean bookingIsNewToTheCase(Case c, Map<Id, Case> oldMap) {
        if (c.Opportunity__c == null) return false;
        Case oldCase = (oldMap != null) ? oldMap.get(c.Id) : null;
        return oldCase == null || c.Opportunity__c != oldCase.Opportunity__c;
    }

    // Reads any of these bookings this pass has not already read. Step 2 has usually been through
    // the same rows, which is why they are held rather than fetched twice.
    private static void loadBookings(Set<Id> bookingIds) {
        Set<Id> toFetch = new Set<Id>(bookingIds);
        toFetch.removeAll(bookingsSeen.keySet());
        if (toFetch.isEmpty()) return;

        for (Opportunity o : [
            SELECT Id, CS_Member__c
            FROM Opportunity WHERE Id IN :toFetch WITH SYSTEM_MODE
        ]) {
            bookingsSeen.put(o.Id, o);
        }
    }

    // =========================================================================
    // 0. TASK CLOSURE VALIDATION (Called by TaskTrigger)
    // =========================================================================
    /**
     * Refuses a task closure the flow is not ready for.
     *
     * A task closed straight from the Status picklist goes around any form, so every rule the BRD
     * puts on finishing a step is enforced here, on the save itself:
     *   DOA 02.7  the verification task needs the settlement type and every mandatory document
     *   DOA 04.5  the proof task needs the customer's written promise to pay
     *   DOA 04.6  only Finance closes the Finance payment confirmation
     *   DOA 08.5  Legal cannot close without the confirmed deed attached
     *   DOA 14.3  the signed deed, a signing date and an upload date are all needed to close
     *   DOA 14.4  the signing date cannot follow the upload date, nor either be in the future
     */
    public static void validateManualTaskClosure(List<Task> newTasks, Map<Id, Task> oldMap) {
        if (oldMap == null) {
            return;
        }
        Map<Id, List<Task>> closingByCase = new Map<Id, List<Task>>();
        for (Task t : newTasks) {
            Task before = oldMap.get(t.Id);
            if (before == null || !closing(t, before) || t.WhatId == null || t.Subject == null) {
                continue;
            }
            if (!String.valueOf(t.WhatId).startsWith('500')) {
                continue;
            }
            if (!closingByCase.containsKey(t.WhatId)) {
                closingByCase.put(t.WhatId, new List<Task>());
            }
            closingByCase.get(t.WhatId).add(t);
        }
        if (closingByCase.isEmpty()) {
            return;
        }
        Set<Id> caseIds = closingByCase.keySet();

        Map<Id, Case> cases = new Map<Id, Case>([
            SELECT Id, Type, Amount_Settlement_Type__c, New_Buyer_Type__c,
                   New_Buyer_Name__c, New_Buyer_Email__c, New_Buyer_Phone__c,
                   Payment_Receipt__c, Payment_Receipt_Log__c,
                   Is_Dual_Citizen__c, Has_Power_of_Attorney__c, Passport_Expired__c,
                   Shareholder_Over_10_Percent__c, Newly_Incorporated__c, Form_13_20_40_Applicable__c,
                   Signing_Date__c, Upload_Date__c
            FROM Case WHERE Id IN :caseIds WITH SYSTEM_MODE
        ]);

        // Which document folders on each case actually hold a file.
        Map<Id, Set<String>> filled = new Map<Id, Set<String>>();
        for (Id caseId : caseIds) {
            filled.put(caseId, new Set<String>());
        }
        for (Sub_Document__c file : [
            SELECT Document__r.Case__c, Document__r.Name FROM Sub_Document__c
            WHERE Document__r.Case__c IN :caseIds WITH SYSTEM_MODE
        ]) {
            filled.get(file.Document__r.Case__c).add(file.Document__r.Name);
        }

        // Which of them the case is obliged to collect.
        Map<Id, List<Document_Category__c>> checklists =
            DocumentCreationHandler.checklistsFor(cases.values());

        // Which of them already hold the receipt the money came in on. A Before DOA case settles
        // before the deed, so Customer Service records that receipt on the Next Action screen and
        // the first task cannot close without it (BRD DOA 04).
        Set<Id> casesWithAReceipt = new Set<Id>();
        for (Receipt_Log__c receipt : [
            SELECT Case__c FROM Receipt_Log__c WHERE Case__c IN :caseIds WITH SYSTEM_MODE
        ]) {
            casesWithAReceipt.add(receipt.Case__c);
        }

        Boolean closerIsFinance = runningUserIsFinance();

        for (Id caseId : caseIds) {
            Case parent = cases.get(caseId);
            if (parent == null || !isDOACase(parent.Type)) {
                continue;
            }
            Set<String> hasFile = filled.get(caseId);
            for (Task t : closingByCase.get(caseId)) {

                if (t.Subject.contains(TASK_VERIFY_DOCS)) {
                    // Everything the Next Action screen insists on, so the task cannot be closed
                    // around it by setting the status straight to Completed. Both the blank details
                    // and the missing documents are reported at once, rather than one per attempt.
                    List<String> blanks = new List<String>();
                    if (String.isBlank(parent.New_Buyer_Name__c))  { blanks.add('the New Buyer Name'); }
                    if (String.isBlank(parent.New_Buyer_Email__c)) { blanks.add('the New Buyer Email'); }
                    if (String.isBlank(parent.New_Buyer_Phone__c)) { blanks.add('the New Buyer Phone'); }
                    if (String.isBlank(parent.Amount_Settlement_Type__c)) {
                        blanks.add('the Amount Settlement Type');
                    }
                    List<String> missing = new List<String>();
                    for (Document_Category__c category : orEmpty(checklists.get(caseId))) {
                        if (category.Mandatory__c == true && !hasFile.contains(category.Name)) {
                            missing.add(category.Name);
                        }
                    }
                    List<String> todo = new List<String>();
                    if (!blanks.isEmpty()) {
                        todo.add('fill in ' + andList(blanks) + ' on the case');
                    }
                    if (!missing.isEmpty()) {
                        todo.add('upload every required document. Still missing: '
                            + String.join(missing, ', '));
                    }
                    if (String.isNotBlank(parent.Amount_Settlement_Type__c)
                            && !settlesOnTheDay(parent)
                            && !casesWithAReceipt.contains(caseId)) {
                        todo.add('record the receipt the settlement was paid on. Use Next Action: '
                            + 'a Before DOA case captures it on the last step');
                    }
                    if (!todo.isEmpty()) {
                        String message = 'Before closing this task, ' + String.join(todo, '; and ') + '.';
                        if (String.isBlank(parent.Amount_Settlement_Type__c)) {
                            message += ' The Amount Settlement Type decides whether the payment is '
                                + 'confirmed before the DOA or on the day.';
                        }
                        t.addError(message);
                    }

                } else if (t.Subject.contains(TASK_PAYMENT_PROOF)) {
                    if (!hasFile.contains(DOC_PAYMENT_PROOF)) {
                        t.addError('Upload the customer\'s written confirmation that payment will be '
                            + 'made on the DOA date into the ' + DOC_PAYMENT_PROOF + ' folder on this '
                            + 'case before closing this task.');
                    }

                } else if (t.Subject.contains(TASK_CONFIRM_PAYMENT_PRE)) {
                    // DOA 04.6: this one is Finance's to close, and only against a verified receipt.
                    // Who may act is asked first - what is missing is not their concern if closing
                    // the task was never theirs to do.
                    if (!systemIsClosingTasks && !closerIsFinance && t.OwnerId != UserInfo.getUserId()) {
                        t.addError('Only Finance can close the payment confirmation. If you are '
                            + 'standing in for Finance, have the task reassigned to you first.');
                    } else if (!systemIsClosingTasks && parent.Payment_Receipt__c == null
                            && parent.Payment_Receipt_Log__c == null) {
                        t.addError('Record the receipt the payment came in on before closing this '
                            + 'task. Use Next Action to pick it from the receipts on this case.');
                    }

                } else if (t.Subject.contains(TASK_LEGAL_AMEND)) {
                    if (!hasFile.contains(DOC_CONFIRMED_DOA)) {
                        t.addError('Attach the confirmed deed to the ' + DOC_CONFIRMED_DOA + ' folder '
                            + 'on this case before closing this task. The version you close here is '
                            + 'the version sent to the customer.');
                    }

                } else if (t.Subject == TASK_UPLOAD_SIGNED_DOA) {
                    List<String> problems = new List<String>();
                    if (!hasFile.contains(DOC_SIGNED_DOA)) {
                        problems.add('upload the signed deed into the ' + DOC_SIGNED_DOA + ' folder');
                    }
                    if (parent.Signing_Date__c == null) {
                        problems.add('set the Signing Date');
                    }
                    if (parent.Upload_Date__c == null) {
                        problems.add('set the Upload Date');
                    }
                    if (parent.Signing_Date__c != null && parent.Upload_Date__c != null
                            && parent.Signing_Date__c > parent.Upload_Date__c) {
                        problems.add('the Signing Date cannot be later than the Upload Date');
                    }
                    Date today = Date.today();
                    if (parent.Signing_Date__c != null && parent.Signing_Date__c > today) {
                        problems.add('the Signing Date cannot be in the future');
                    }
                    if (parent.Upload_Date__c != null && parent.Upload_Date__c > today) {
                        problems.add('the Upload Date cannot be in the future');
                    }
                    if (!problems.isEmpty()) {
                        t.addError('Before closing this task, ' + String.join(problems, '; ') + '.');
                    }
                }
            }
        }
    }

    // "a, b and c" - so a list of several blanks does not read like a machine wrote it
    private static String andList(List<String> items) {
        if (items.size() < 2) {
            return items.isEmpty() ? '' : items[0];
        }
        List<String> head = new List<String>(items);
        String last = head.remove(head.size() - 1);
        return String.join(head, ', ') + ' and ' + last;
    }

    private static List<Document_Category__c> orEmpty(List<Document_Category__c> given) {
        return given == null ? new List<Document_Category__c>() : given;
    }

    /**
     * Moves the unit from the outgoing customer's booking to the new buyer's (BRD DOA 11).
     *
     * The outgoing booking is CANCELLED with a reason naming the deed and the ticket, and a new
     * booking is created for the new buyer carrying the unit and the outstanding position forward.
     * The two point at each other, so the transfer reads from either side, and the old booking is
     * left exactly as it was otherwise - its history, receipts and documents all stay put.
     *
     * The unit itself is never touched: a Deed of Assignment never releases it (DOA 11.5).
     */
    @TestVisible
    private static Set<String> transferBooking(Case parentCase, Id newAccountId, Id newContactId) {
        Set<String> dropped = new Set<String>();
        Id sourceOppId = parentCase.Opportunity__c;
        if (sourceOppId == null) {
            return dropped;
        }
        // Every writable field, so the new booking is a true copy of the old one rather than the
        // handful somebody remembered to list (DOA 11.6).
        List<String> fields = writableOpportunityFields();
        List<Opportunity> existing = Database.query(
            'SELECT ' + String.join(fields, ', ') + ' FROM Opportunity'
            + ' WHERE Id = :sourceOppId WITH SYSTEM_MODE LIMIT 1');
        if (existing.isEmpty()) {
            return dropped;
        }
        Opportunity outgoing = existing[0];

        Opportunity incoming = new Opportunity();
        for (String field : fields) {
            if (OPP_COPY_SKIP.contains(field.toLowerCase())) {
                continue;
            }
            try {
                incoming.put(field, outgoing.get(field));
            } catch (SObjectException platformOwnsIt) {
                // A standard field the platform maintains and refuses on write (ExpectedRevenue is
                // one, and the describe does not always admit it is read-only). Skipping it is
                // right: the alternative is the whole transfer failing over a derived value.
                System.debug(LoggingLevel.INFO, 'DOA transfer skipped ' + field + ': '
                    + platformOwnsIt.getMessage());
            }
        }
        // The stage the booking was at before it was cancelled - read here, cancelled below.
        incoming.Name      = outgoing.Name + ' - ' + parentCase.New_Buyer_Name__c;
        incoming.AccountId = newAccountId;
        if (newContactId != null) {
            incoming.ContactId = newContactId;
        }
        incoming.Replaces_Opportunity__c = outgoing.Id;
        // A value the outgoing booking has held since before its lookup filter - or since the
        // holder's role changed - would otherwise fail this insert outright. See
        // DoaBookingClone.saveClearingRejectedLookups.
        dropped.addAll(DoaBookingClone.saveClearingRejectedLookups(
            new List<SObject>{ incoming }, true));

        // The same stale value also fails THIS update, because an update re-validates every
        // filtered lookup on the record and not just the fields being written. Clearing it on the
        // outgoing booking is what lets the cancellation through at all.
        Opportunity cancelled = new Opportunity(
            Id = outgoing.Id,
            StageName = OPPORTUNITY_CANCELLED,
            Cancellation_Reason__c = 'Deed of Assignment: the unit was assigned to '
                + parentCase.New_Buyer_Name__c + ' under case ' + parentCase.CaseNumber
                + '. Replaced by the booking created for the new buyer.',
            Replaced_By_Opportunity__c = incoming.Id
        );
        dropped.addAll(DoaBookingClone.saveClearingRejectedLookups(
            new List<SObject>{ cancelled }, false));

        // The case follows the new booking, so everything downstream reads the live one.
        Database.update(new Case(Id = parentCase.Id, Opportunity__c = incoming.Id),
                        AccessLevel.SYSTEM_MODE);

        // The cost sheets, schedules, receipts, applicants, visits and documents follow
        // asynchronously - there can be a lot of them, and this transaction is already busy.
        if (!System.isBatch() && !System.isFuture() && Limits.getQueueableJobs() < Limits.getLimitQueueableJobs()) {
            System.enqueueJob(new DoaBookingClone(outgoing.Id, incoming.Id));
        }
        return dropped;
    }

    // Stage follows the outgoing booking (its stage before cancellation), so it is NOT skipped.
    private static final Set<String> OPP_COPY_SKIP = new Set<String>{
        'id', 'cancellation_reason__c', 'replaced_by_opportunity__c', 'replaces_opportunity__c'
    };

    // The Opportunity copy has the same trap as the child clone: isCreateable() answers for the
    // running user, and the person closing the Signing task is not an administrator. The rule is
    // shared so the two cannot drift apart.

    private static List<String> writableOpportunityFields() {
        List<String> writable = new List<String>();
        for (Schema.SObjectField f : Opportunity.SObjectType.getDescribe().fields.getMap().values()) {
            if (DoaBookingClone.copyable(f.getDescribe())) {
                writable.add(f.getDescribe().getName());
            }
        }
        return writable;
    }

    /**
     * Whether whoever is saving counts as Finance for the purpose of DOA 04.6.
     *
     * A business profile of Finance, or an administrator - an admin has to be able to unstick a
     * case, and locking them out would make the flow unsupportable.
     */
    @TestVisible
    private static Boolean financeOverrideForTest = null;

    /** Set while the flow closes tasks itself, so a rule meant for people does not block it. */
    @TestVisible
    private static Boolean systemIsClosingTasks = false;

    private static Boolean runningUserIsFinance() {
        if (financeOverrideForTest != null) {
            return financeOverrideForTest;
        }
        List<User> me = [
            SELECT Profile.Name, Profile.PermissionsModifyAllData
            FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1
        ];
        if (me.isEmpty()) {
            return false;
        }
        // An administrator has to be able to unstick a case; locking them out would make the flow
        // unsupportable the first time a task landed on somebody who had left.
        return me[0].Profile.PermissionsModifyAllData == true
            || (me[0].Profile.Name != null && me[0].Profile.Name.equalsIgnoreCase(FINANCE_PROFILE));
    }

    /** True when this save is the one that closes the task. */
    private static Boolean closing(Task now, Task before) {
        Boolean wasOpen = before.Status != 'Closed' && before.Status != 'Completed';
        Boolean isShut = now.Status == 'Closed' || now.Status == 'Completed';
        return wasOpen && isShut;
    }

    public static void validateManualTaskClosure(List<Task> newTasks) {
        validateManualTaskClosure(newTasks, null);
    }

    // =========================================================================
    // 1. ON CASE INSERT: Create Step 1 Task (Verify & Upload Documents)
    // =========================================================================
    public static void handleCaseAfterInsert(List<Case> newCases) {
        handleCaseTyped(newCases, null);
    }

    /**
     * The case's first task and its SharePoint folders.
     *
     * Runs on insert AND on the update that first makes a case a Deed of Assignment. Type is not on the New Case
     * screen, so a case raised inside Salesforce is always created blank and typed afterwards; an insert-only hook
     * left every one of those with no task at all.
     */
    public static void handleCaseTyped(List<Case> newCases, Map<Id, Case> oldMap) {
        List<Case> starting = new List<Case>();
        for (Case c : newCases) {
            if (!isDOACase(c.Type) || c.Id == null) {
                continue;
            }
            Case before = oldMap == null ? null : oldMap.get(c.Id);
            if (before == null || !isDOACase(before.Type)) {
                starting.add(c);
            }
        }
        if (starting.isEmpty()) {
            return;
        }
        newCases = starting;

        Set<Id> oppIds = new Set<Id>();
        for (Case c : newCases) {
            if (c.Opportunity__c != null) {
                oppIds.add(c.Opportunity__c);
            }
        }

        Map<Id, Opportunity> oppMap = new Map<Id, Opportunity>();
        if (!oppIds.isEmpty()) {
            oppMap = new Map<Id, Opportunity>([
                SELECT Id, CS_Member__c 
                FROM Opportunity 
                WHERE Id IN :oppIds WITH SYSTEM_MODE
            ]);
        }

        List<Task> tasksToInsert = new List<Task>();
        Id defaultCsUserId = getUserByRole('Executive Customer Service');

        for (Case c : newCases) {
            if (!isDOACase(c.Type) || c.Id == null) continue;
            if (processedVerifyCaseIds.contains(c.Id)) continue;

            // Target CS Owner: Opportunity.CS_Member__c -> Executive Customer Service -> UserInfo
            Id csOwnerId = null;
            if (c.Opportunity__c != null && oppMap.containsKey(c.Opportunity__c) && oppMap.get(c.Opportunity__c).CS_Member__c != null) {
                csOwnerId = oppMap.get(c.Opportunity__c).CS_Member__c;
            } else if (defaultCsUserId != null) {
                csOwnerId = defaultCsUserId;
            } else if (c.OwnerId != null && !String.valueOf(c.OwnerId).startsWith('00G')) {
                csOwnerId = c.OwnerId;
            } else {
                csOwnerId = UserInfo.getUserId();
            }

            Task t = new Task();
            t.Subject      = TASK_VERIFY_DOCS;
            t.Status       = 'Not Started';
            t.Description  = 'Upload clear scanned copies of CDD, NIC/Passport, Risk Profile, AML, and check document expiry dates.';
            t.Priority     = 'Medium';
            t.ActivityDate = Date.today().addDays(3);
            t.WhatId       = c.Id;
            t.OwnerId      = csOwnerId;
            tasksToInsert.add(t);

            processedVerifyCaseIds.add(c.Id);
        }

        if (!tasksToInsert.isEmpty()) {
            insert as system tasksToInsert;
            for (Task t : tasksToInsert) {
                sendBellNotification('New Task Assigned', 'You have been assigned: ' + t.Subject, t.WhatId, t.OwnerId);
            }
        }
        createDocumentFolders(newCases);
    }

    /**
     * The case's own folder in SharePoint, with one folder inside it for every document this case type collects
     * (the Document Master named after the case Type). Queued, because folders are made with callouts and a
     * trigger cannot call out. A case that already has a folder is left alone, so re-typing a case never makes
     * a second one.
     */
    @TestVisible
    private static void createDocumentFolders(List<Case> cases) {
        List<Id> wanted = new List<Id>();
        for (Case c : cases) {
            if (String.isBlank(c.Document_Id__c)) {
                wanted.add(c.Id);
            }
        }
        if (wanted.isEmpty() || Test.isRunningTest()) {
            return;
        }
        try {
            System.enqueueJob(new CreateSharePointFoldersQueueable(wanted));
        } catch (Exception e) {
            // The case and its task still stand; the folders can be made again by re-saving the case
            System.debug(LoggingLevel.ERROR, 'Case document folders were not queued: ' + e.getMessage());
        }
    }

    // =========================================================================
    // 1a. A REJECTION NEEDS A COMMENT (Called by CaseTrigger, before update)
    // =========================================================================
    /**
     * BRD DOA 06.4 and D-4: "COMMENTS ARE MANDATORY on rejection - a rejection cannot be saved without
     * them". The standard approval screen lets an approver reject with the comment box empty, so the
     * check is made on the save the rejection causes: the approval's final rejection action sets DOA
     * Approval Status to Rejected, and by then the approver's own step is on record. If that step has
     * no comment the save is refused, the error shows on the approval screen and the request stays
     * with the approver. A dual approval can carry a second step at the same moment (the other
     * approver's request withdrawn, "No Response"), so only the step whose status is Rejected counts.
     * Status changed by hand, with no approval behind it, is left alone.
     */
    public static void requireRejectionComment(List<Case> newCases, Map<Id, Case> oldMap) {
        if (oldMap == null) {
            return;
        }
        Map<Id, Case> rejected = new Map<Id, Case>();
        for (Case c : newCases) {
            Case before = oldMap.get(c.Id);
            if (before != null && isDOACase(c.Type) && c.DOA_Approval_Status__c == 'Rejected'
                    && before.DOA_Approval_Status__c != 'Rejected') {
                rejected.put(c.Id, c);
            }
        }
        if (rejected.isEmpty()) {
            return;
        }
        // The latest approval of each case only; an older round's comment says nothing about this one
        Set<Id> seen = new Set<Id>();
        for (ProcessInstance approval : [
            SELECT TargetObjectId,
                   (SELECT Comments FROM Steps WHERE StepStatus = 'Rejected' ORDER BY CreatedDate DESC LIMIT 1)
            FROM ProcessInstance
            WHERE TargetObjectId IN :rejected.keySet()
              AND ProcessDefinition.DeveloperName = 'DOA_Financial_Dual_Approval'
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
        ]) {
            if (!seen.add(approval.TargetObjectId) || approval.Steps.isEmpty()) {
                continue;
            }
            if (String.isBlank(approval.Steps[0].Comments)) {
                rejected.get(approval.TargetObjectId).addError('Please enter a comment before rejecting. '
                    + 'It goes back to Customer Service with the case and should say what must be corrected.');
            }
        }
    }

    // =========================================================================
    // 2. AFTER APPROVAL / REJECTION: handleAfterApproval
    // =========================================================================
    public static void handleAfterApproval(List<Case> newCases, Map<Id, Case> oldMap) {
        List<Task> taskToInsert = new List<Task>();
        Set<Id> rejectedCaseIds = new Set<Id>();
        List<Case> complianceToOpen = new List<Case>();

        Id legalUserId      = getUserByRole('Head - Legal');       // Husni Hussain
        Id complianceUserId = getUserByRole('Head - Compliance');  // Vikash Prajapat

        for (Case c : newCases) {
            Case oldCase = oldMap != null ? oldMap.get(c.Id) : null;
            if (oldCase == null || !isDOACase(c.Type)) continue;

            Boolean statusChanged = (c.DOA_Approval_Status__c != oldCase.DOA_Approval_Status__c);

            // A. ON APPROVAL -> Legal Task (Husni Hussain)
            if (statusChanged && c.DOA_Approval_Status__c == 'Approved') {
                Task tLegal = new Task();
                tLegal.Subject      = TASK_LEGAL_AMEND;
                tLegal.Status       = 'Not Started';
                tLegal.Priority     = 'High';
                tLegal.ActivityDate = Date.today().addDays(2);
                tLegal.WhatId       = c.Id;
                tLegal.OwnerId      = legalUserId != null ? legalUserId : c.OwnerId;
                tLegal.Description  = 'Financial approval granted by Finance & CFO. Please review, amend, and confirm the DOA document.';
                taskToInsert.add(tLegal);

                if (complianceUserId != null) {
                    sendBellNotification(
                        'DOA approved - please review the new buyer\'s file',
                        'Case ' + c.CaseNumber + ' is approved. Review the new buyer\'s documents '
                            + 'against the checklist and record what you find in Compliance Outcome. '
                            + 'Legal is working in parallel and does not wait for you.',
                        c.Id,
                        complianceUserId
                    );
                }
                // BRD DOA 07.5: Compliance's finding is recorded against the ticket and visible to
                // CS, so the review opens in a state somebody has to move off rather than nothing.
                complianceToOpen.add(new Case(Id = c.Id, Compliance_Outcome__c = 'Pending Review'));
            }
            // B. ON REJECTION -> Re-open Verify task with approver comments
            else if (statusChanged && c.DOA_Approval_Status__c == 'Rejected') {
                if (!processedRejectionIds.contains(c.Id)) {
                    rejectedCaseIds.add(c.Id);
                    processedRejectionIds.add(c.Id);
                }
            }
        }

        if (!taskToInsert.isEmpty()) {
            insert as system taskToInsert;
            for (Task t : taskToInsert) {
                sendBellNotification('DOA Approved - Action Required', 'Task update: ' + t.Subject, t.WhatId, t.OwnerId);
            }
        }

        if (!complianceToOpen.isEmpty()) {
            Database.update(complianceToOpen, false, AccessLevel.SYSTEM_MODE);
        }

        if (!rejectedCaseIds.isEmpty() && !System.isFuture() && !System.isBatch()) {
            handleRejectionAsync(rejectedCaseIds);
        }
    }

    // =========================================================================
    // 3. ASYNC REJECTION HANDLER
    // =========================================================================
    @future
    public static void handleRejectionAsync(Set<Id> rejectedCaseIds) {
        Id defaultCsUserId = getUserByRole('Executive Customer Service');
        List<Task> tasksToInsert = new List<Task>();
        List<Case> casesToStamp = new List<Case>();

        Map<Id, String> rejectionCommentsMap = new Map<Id, String>();
        for (ProcessInstanceStep step : [
            SELECT Comments, ProcessInstance.TargetObjectId 
            FROM ProcessInstanceStep 
            WHERE ProcessInstance.TargetObjectId IN :rejectedCaseIds 
              AND StepStatus = 'Rejected' 
            ORDER BY CreatedDate DESC
        ]) {
            if (!rejectionCommentsMap.containsKey(step.ProcessInstance.TargetObjectId)) {
                rejectionCommentsMap.put(step.ProcessInstance.TargetObjectId, step.Comments);
            }
        }

        Map<Id, Case> caseMap = new Map<Id, Case>([
            SELECT Id, OwnerId, Opportunity__r.CS_Member__c 
            FROM Case 
            WHERE Id IN :rejectedCaseIds WITH SYSTEM_MODE
        ]);

        List<Task> openStaleTasks = [
            SELECT Id, Status FROM Task
            WHERE WhatId IN :rejectedCaseIds
              AND (Subject LIKE '%Confirm Payment%' OR Subject LIKE '%Upload Customer Proof%')
              AND Status != 'Closed' AND Status != 'Completed' WITH SYSTEM_MODE
        ];
        for (Task t : openStaleTasks) {
            t.Status = 'Completed';
            // These belong to other people (Finance, CS); the stamp is what lets the system close
            // them past the "only your own task" validation rule.
            t.Automation_Stamp__c = System.now();
        }
        if (!openStaleTasks.isEmpty()) {
            systemIsClosingTasks = true;
            try {
                // System mode: the stamp is read-only to everyone, and these tasks are not ours.
                Database.update(openStaleTasks, false, AccessLevel.SYSTEM_MODE);
            } finally {
                systemIsClosingTasks = false;
            }
        }

        // The verification task each case started with, newest first, so a rejection reopens the
        // one CS already worked on instead of leaving a trail of duplicates behind it.
        Map<Id, Task> originalVerifyTasks = new Map<Id, Task>();
        for (Task t : [
            SELECT Id, WhatId, Description, Status, OwnerId FROM Task
            WHERE WhatId IN :rejectedCaseIds AND Subject = :TASK_VERIFY_DOCS
            WITH SYSTEM_MODE ORDER BY CreatedDate ASC
        ]) {
            if (!originalVerifyTasks.containsKey(t.WhatId)) {
                originalVerifyTasks.put(t.WhatId, t);
            }
        }
        List<Task> tasksToReopen = new List<Task>();

        for (Id caseId : rejectedCaseIds) {
            String comment = rejectionCommentsMap.get(caseId);
            String commentText = String.isNotBlank(comment) ? comment : 'No comments entered by approver.';

            Case c = caseMap.get(caseId);
            Id csOwnerId = (c != null && c.Opportunity__r?.CS_Member__c != null)
                           ? c.Opportunity__r.CS_Member__c
                           : (defaultCsUserId != null ? defaultCsUserId : (c != null ? c.OwnerId : UserInfo.getUserId()));

            // BRD DOA 06.5: the SAME task returns to Open with the comment history appended, so a
            // case rejected three times has one task carrying all three reasons, not three tasks.
            Task original = originalVerifyTasks.get(caseId);
            String stamp = '\n\n--- Rejected ' + Date.today().format() + ' ---\n' + commentText;
            if (original != null) {
                original.Status = 'Not Started';
                original.Priority = 'High';
                original.ActivityDate = Date.today().addDays(2);
                original.OwnerId = csOwnerId;
                original.Description = (String.isBlank(original.Description)
                    ? 'Rejected with comments.' : original.Description) + stamp;
                // This runs as the APPROVER, not the task's owner: without the stamp the
                // "only your own task" validation rule refused the reopen, silently, and CS was
                // never told the case had been rejected.
                original.Automation_Stamp__c = System.now();
                tasksToReopen.add(original);
            } else {
                Task tReopen = new Task();
                tReopen.Subject      = TASK_VERIFY_DOCS;
                tReopen.Status       = 'Not Started';
                tReopen.Priority     = 'High';
                tReopen.ActivityDate = Date.today().addDays(2);
                tReopen.WhatId       = caseId;
                tReopen.OwnerId      = csOwnerId;
                tReopen.Description  = 'Rejected with comments.' + stamp;
                tasksToInsert.add(tReopen);
            }
            // The reason belongs on the case, not only inside a task description: it is what the CS reads on the
            // record, and what anybody reviewing the case afterwards looks for
            casesToStamp.add(new Case(Id = caseId, Rejection_Comments__c = commentText.left(32000)));
        }

        if (!casesToStamp.isEmpty()) {
            Integer at = 0;
            for (Database.SaveResult r : Database.update(casesToStamp, false, AccessLevel.SYSTEM_MODE)) {
                if (!r.isSuccess()) {
                    System.debug(LoggingLevel.ERROR, 'Rejection comment not saved on case '
                        + casesToStamp[at].Id + ': ' + r.getErrors()[0].getMessage());
                }
                at++;
            }
        }

        if (!tasksToReopen.isEmpty()) {
            Integer at = 0;
            for (Database.SaveResult r : Database.update(tasksToReopen, false, AccessLevel.SYSTEM_MODE)) {
                if (!r.isSuccess()) {
                    System.debug(LoggingLevel.ERROR, 'Rejected case ' + tasksToReopen[at].WhatId
                        + ': Verify task not re-opened: ' + r.getErrors()[0].getMessage());
                }
                at++;
            }
            for (Task t : tasksToReopen) {
                sendBellNotification('DOA rejected - your task is open again',
                    'The approvers rejected this case. Your ' + TASK_VERIFY_DOCS
                        + ' task is open again with their comments on it.', t.WhatId, t.OwnerId);
            }
        }
        if (!tasksToInsert.isEmpty()) {
            insert as system tasksToInsert;
            for (Task t : tasksToInsert) {
                sendBellNotification('DOA Rejected - Task Re-opened', 'Task update: ' + t.Subject, t.WhatId, t.OwnerId);
            }
        }
    }

    // =========================================================================
    // 4. TASK COMPLETION PIPELINE (From TaskTrigger)
    // =========================================================================
    public static void handleTaskCompletion(List<Task> updatedTasks, Map<Id, Task> oldMap) {
        List<Task> nextTasksToInsert = new List<Task>();
        // Signing tasks whose transfer failed: closed with nothing to show for it is a dead end,
        // so they go back to the owner to retry once the data is fixed.
        List<Task> signingToReopen = new List<Task>();
        Set<Id> casesToFireApproval  = new Set<Id>();
        Set<Id> parentCaseIds        = new Set<Id>();

        Id defaultCsUserId = getUserByRole('Executive Customer Service');
        Id financeUserId   = getUserByRole('Accounts Executive');

        for (Task t : updatedTasks) {
            Task oldT = oldMap != null ? oldMap.get(t.Id) : null;
            Boolean isJustClosed = (t.Status == 'Closed' || t.Status == 'Completed' || t.IsClosed) &&
                                   (oldT != null && oldT.Status != 'Closed' && oldT.Status != 'Completed' && !oldT.IsClosed);

            if (isJustClosed && t.WhatId != null && t.WhatId.getSObjectType() == Case.sObjectType) {
                parentCaseIds.add(t.WhatId);
            }
        }

        if (parentCaseIds.isEmpty()) return;

        // Query Cases with New Buyer fields
        Map<Id, Case> caseMap = new Map<Id, Case>([
            SELECT Id, CaseNumber, Type, Amount_Settlement_Type__c, Status, ContactEmail, OwnerId,
                   DOA_Approval_Status__c,
                   Opportunity__c, Opportunity__r.CS_Member__c,
                   Opportunity__r.Unit__r.Unit_Name_Code__c, Opportunity__r.Project__r.Name,
                   New_Buyer_Name__c, New_Buyer_Email__c, New_Buyer_Phone__c, New_Buyer_Address__c
            FROM Case
            WHERE Id IN :parentCaseIds WITH SYSTEM_MODE
        ]);

        List<Case> casesToClose = new List<Case>();

        // Cases whose signing has already been processed - see the guard in the Signing branch.
        Set<Id> alreadySigned = new Set<Id>();
        for (Task existing : [
            SELECT WhatId FROM Task
            WHERE WhatId IN :parentCaseIds AND Subject = :TASK_UPLOAD_SIGNED_DOA WITH SYSTEM_MODE
        ]) {
            alreadySigned.add(existing.WhatId);
        }

        for (Task t : updatedTasks) {
            Task oldT = oldMap != null ? oldMap.get(t.Id) : null;
            Boolean isJustClosed = (t.Status == 'Closed' || t.Status == 'Completed' || t.IsClosed) &&
                                   (oldT != null && oldT.Status != 'Closed' && oldT.Status != 'Completed' && !oldT.IsClosed);

            if (!isJustClosed || !caseMap.containsKey(t.WhatId)) continue;

            Case parentCase = caseMap.get(t.WhatId);
            if (!isDOACase(parentCase.Type)) continue;

            Id csOwnerId = (parentCase.Opportunity__r != null && parentCase.Opportunity__r.CS_Member__c != null)
                           ? parentCase.Opportunity__r.CS_Member__c
                           : (defaultCsUserId != null ? defaultCsUserId : parentCase.OwnerId);

            // -----------------------------------------------------------------
            // PATH 1: "Verify & Upload Documents" Completed -> Payment Step
            // -----------------------------------------------------------------
            if (t.Subject != null && t.Subject.contains(TASK_VERIFY_DOCS)) {
                if (settlesOnTheDay(parentCase)) {
                    Task proofTask = new Task();
                    proofTask.Subject      = TASK_PAYMENT_PROOF;
                    proofTask.Status       = 'Not Started';
                    proofTask.Priority     = 'Medium';
                    proofTask.ActivityDate = Date.today().addDays(2);
                    proofTask.WhatId       = parentCase.Id;
                    proofTask.OwnerId      = csOwnerId;
                    proofTask.Description  = 'Upload customer confirmation proof of communication for payment.';
                    nextTasksToInsert.add(proofTask);
                } else {
                    Task finTask = new Task();
                    finTask.Subject      = TASK_CONFIRM_PAYMENT_PRE;
                    finTask.Status       = 'Not Started';
                    finTask.Priority     = 'High';
                    finTask.ActivityDate = Date.today().addDays(2);
                    finTask.WhatId       = parentCase.Id;
                    finTask.OwnerId      = financeUserId != null ? financeUserId : parentCase.OwnerId;
                    finTask.Description  = 'Please verify and confirm settlement payment before DOA approval.';
                    nextTasksToInsert.add(finTask);
                    // The approval is NOT raised here. The chart has Finance confirm the payment first, and the
                    // approval go up afterwards - raising it now would put it in front of the CFO before anybody
                    // had checked the money.
                }
            }
            // -----------------------------------------------------------------
            // PATH 1a: the customer's written promise to pay on the day is in -> the approval goes up
            // -----------------------------------------------------------------
            else if (t.Subject != null && t.Subject.contains(TASK_PAYMENT_PROOF)) {
                casesToFireApproval.add(parentCase.Id);
            }
            // -----------------------------------------------------------------
            // PATH 1b: Finance has confirmed the payment.
            //
            // There are two Confirm Payment tasks in this flow and they are the same task to
            // Finance: one before the approval on a Before DOA case (DOA 04), and one after the
            // deed is issued on an On Date DOA case (DOA 10). What tells them apart is whether the
            // case has already been approved - before the approval it raises it, after the approval
            // it releases the signing.
            // -----------------------------------------------------------------
            else if (t.Subject != null && t.Subject.contains(TASK_CONFIRM_PAYMENT_PRE)) {
                if (parentCase.DOA_Approval_Status__c == 'Approved') {
                    // DOA 10.4: signing can never precede confirmed payment, so the signing task
                    // is only made once Finance has closed this one.
                    Task signNow = new Task();
                    signNow.Subject      = TASK_SIGNING;
                    signNow.Status       = 'Not Started';
                    signNow.Priority     = 'Medium';
                    signNow.ActivityDate = Date.today().addDays(3);
                    signNow.WhatId       = parentCase.Id;
                    signNow.OwnerId      = csOwnerId;
                    signNow.Description  = 'Payment confirmed on the date of the DOA. Please facilitate customer signing.';
                    nextTasksToInsert.add(signNow);
                } else {
                    casesToFireApproval.add(parentCase.Id);
                }
            }
            // -----------------------------------------------------------------
            // PATH 2: "Confirm / amend DOA" Completed -> Email Customer & Signing
            // -----------------------------------------------------------------
            else if (t.Subject != null && t.Subject.contains(TASK_LEGAL_AMEND)) {
                sendDOAEmailedToCustomer(parentCase);

                // DOA 10: the settlement is looked at again now the deed has been issued. Where the
                // money falls due on the day of the DOA, Finance confirms it arrived before anyone
                // signs; where it was settled beforehand, the flow goes straight to signing.
                if (settlesOnTheDay(parentCase)) {
                    Task finAgain = new Task();
                    finAgain.Subject      = TASK_CONFIRM_PAYMENT_PRE;
                    finAgain.Status       = 'Not Started';
                    finAgain.Priority     = 'High';
                    finAgain.ActivityDate = Date.today().addDays(2);
                    finAgain.WhatId       = parentCase.Id;
                    finAgain.OwnerId      = financeUserId != null ? financeUserId : parentCase.OwnerId;
                    finAgain.Description  = 'The deed has been issued and settlement falls due on the date of the DOA. '
                        + 'Confirm the payment has been received; signing is raised once you close this.';
                    nextTasksToInsert.add(finAgain);
                } else {
                    Task signTask = new Task();
                    signTask.Subject      = TASK_SIGNING;
                    signTask.Status       = 'Not Started';
                    signTask.Priority     = 'Medium';
                    signTask.ActivityDate = Date.today().addDays(3);
                    signTask.WhatId       = parentCase.Id;
                    signTask.OwnerId      = csOwnerId;
                    signTask.Description = 'DOA confirmed by Legal. Please facilitate customer signing.';
                    nextTasksToInsert.add(signTask);
                }
            }
            // -----------------------------------------------------------------
            // PATH 3: "Signing" Completed -> CREATE NEW BUYER ACCOUNT/CONTACT & LINK
            // -----------------------------------------------------------------
                     // -----------------------------------------------------------------
            // PATH 3: "Signing" Completed -> CREATE NEW BUYER ACCOUNT/CONTACT & LINK
            // -----------------------------------------------------------------
            else if (t.Subject != null && t.Subject == TASK_SIGNING) {
                // The unit changes hands here. BRD DOA 11 wants the outgoing customer's booking
                // CANCELLED with a reason and LINKED to the new buyer's, both ways, with the old one
                // left readable. What was here before simply repointed the old booking at the new
                // buyer, which destroyed the outgoing customer's record of their own purchase.
                List<String> failures = new List<String>();
                Id newAccountId;
                Id newContactId;
                Boolean transferred = false;

                // Closing Signing a second time used to run all of this again: another Account,
                // another Contact, another booking and another Upload Signed DOA task. The
                // follow-up task is raised exactly once per signing, so its presence is the
                // record that this already ran.
                if (alreadySigned.contains(parentCase.Id)) {
                    continue;
                }

                // The new buyer's Account, their Contact and the booking transfer are one step or
                // none. Without this, a transfer that failed left the Account and Contact behind,
                // and closing Signing again - which is exactly what the error message asks for -
                // made a second set. This case ended up with two "Anjali Singh" accounts that way.
                Savepoint beforeSigning = Database.setSavepoint();

                if (String.isNotBlank(parentCase.New_Buyer_Name__c)) {
                    Database.DMLOptions allowDuplicates = new Database.DMLOptions();
                    allowDuplicates.DuplicateRuleHeader.allowSave = true;
                    allowDuplicates.optAllOrNone = true;

                    try {
                        Account newAcc = new Account(
                            Name  = parentCase.New_Buyer_Name__c,
                            Phone = parentCase.New_Buyer_Phone__c
                        );
                        // A buyer is a Customer, never a Channel Partner - see customerRecordTypeId
                        Id buyerType = customerRecordTypeId();
                        if (buyerType != null) {
                            newAcc.RecordTypeId = buyerType;
                        }
                        if (parentCase.New_Buyer_Address__c != null) {
                            newAcc.BillingStreet = parentCase.New_Buyer_Address__c.getStreet();
                            newAcc.BillingCity = parentCase.New_Buyer_Address__c.getCity();
                            newAcc.BillingState = parentCase.New_Buyer_Address__c.getState();
                            newAcc.BillingPostalCode = parentCase.New_Buyer_Address__c.getPostalCode();
                            newAcc.BillingCountry = parentCase.New_Buyer_Address__c.getCountry();
                        }
                        Database.insert(newAcc, allowDuplicates,AccessLevel.SYSTEM_MODE);
                        newAccountId = newAcc.Id;
                    } catch (Exception e) {
                        failures.add('the new buyer\'s account could not be created (' + e.getMessage() + ')');
                    }

                    if (newAccountId != null) {
                        try {
                            String fullName = parentCase.New_Buyer_Name__c.trim();
                            Contact newCon = new Contact(
                                FirstName = fullName.contains(' ') ? fullName.substringBeforeLast(' ') : '',
                                LastName  = fullName.contains(' ') ? fullName.substringAfterLast(' ') : fullName,
                                AccountId = newAccountId,
                                Email     = parentCase.New_Buyer_Email__c,
                                Phone     = parentCase.New_Buyer_Phone__c
                            );
                            if (parentCase.New_Buyer_Address__c != null) {
                                newCon.MailingStreet = parentCase.New_Buyer_Address__c.getStreet();
                                newCon.MailingCity = parentCase.New_Buyer_Address__c.getCity();
                                newCon.MailingCountry = parentCase.New_Buyer_Address__c.getCountry();
                            }
                            Database.insert(newCon, allowDuplicates,AccessLevel.SYSTEM_MODE);
                            newContactId = newCon.Id;
                        } catch (Exception e) {
                            failures.add('the new buyer\'s contact could not be created (' + e.getMessage() + ')');
                        }
                    }

                    if (newAccountId == null) {
                        // nothing to transfer to - the account failure is already recorded
                    } else if (parentCase.Opportunity__c == null) {
                        // This used to skip silently, so a case with no booking looked transferred.
                        failures.add('the case has no booking linked, so the unit could not be '
                            + 'moved to the new buyer');
                    } else {
                        try {
                            Set<String> dropped =
                                transferBooking(parentCase, newAccountId, newContactId);
                            transferred = true;
                            if (!dropped.isEmpty()) {
                                sendBellNotification('Booking transferred - please re-pick a field',
                                    'Case ' + parentCase.CaseNumber + ': the unit moved to '
                                        + parentCase.New_Buyer_Name__c + ', but '
                                        + andList(new List<String>(dropped))
                                        + ' could not be carried over because the value no longer '
                                        + 'passes that field\'s lookup filter. It is blank on both '
                                        + 'bookings - please set it on the new one.',
                                    parentCase.Id, t.OwnerId);
                            }
                        } catch (Exception e) {
                            failures.add('the booking could not be transferred (' + e.getMessage() + ')');
                        }
                    }

                    // The case is NOT re-pointed at the new buyer. Its Existing Buyer section is
                    // the record of who held the unit when the deed was raised, and overwriting it
                    // would erase the one thing the ticket exists to evidence. The new buyer is on
                    // the case already - name, email, phone and address in the New Buyer section -
                    // and the new Account, Contact and booking hang off the new Opportunity.
                } else {
                    failures.add('the New Buyer Name is blank, so no customer record was created');
                }

                // A failure here used to leave only a debug line, so the case looked finished when
                // the new buyer did not exist. Whoever closed the task is told instead.
                if (!failures.isEmpty()) {
                    Database.rollback(beforeSigning);
                    signingToReopen.add(new Task(Id = t.Id, Status = 'Not Started', Automation_Stamp__c = System.now()));
                    sendBellNotification('Signing could not be completed',
                        'Case ' + parentCase.CaseNumber + ': ' + String.join(failures, '; ')
                            + '. The unit has NOT moved to the new buyer, so your Signing task is '
                            + 'open again. Fix the problem and close it once more.',
                        parentCase.Id, t.OwnerId);
                }

                // The deed only progresses if the unit actually changed hands. Raising the next
                // task regardless is what let this case reach Upload Signed DOA with the old
                // customer still holding the booking.
                if (!transferred) {
                    continue;
                }

                // 5. Auto-create Next Task: "Upload Signed DOA"
                Task uploadSignedTask = new Task();
                uploadSignedTask.Subject      = TASK_UPLOAD_SIGNED_DOA;
                uploadSignedTask.Status       = 'Not Started';
                uploadSignedTask.Priority     = 'High';
                uploadSignedTask.ActivityDate = Date.today().addDays(2);
                uploadSignedTask.WhatId       = parentCase.Id;
                uploadSignedTask.OwnerId      = csOwnerId;
                uploadSignedTask.Description  = 'New Buyer registered. Please upload the signed DOA document copy to conclude the case.';
                nextTasksToInsert.add(uploadSignedTask);
            }
            // -----------------------------------------------------------------
            // PATH 4: "Upload Signed DOA" Completed -> Auto-Close Case
            // -----------------------------------------------------------------
            else if (t.Subject != null && t.Subject == TASK_UPLOAD_SIGNED_DOA) {
                casesToClose.add(new Case(Id = parentCase.Id, Status = 'Closed'));
            }
        }

        if (!signingToReopen.isEmpty()) {
            Database.update(signingToReopen, false, AccessLevel.SYSTEM_MODE);
        }

        if (!nextTasksToInsert.isEmpty()) {
            insert as system nextTasksToInsert;
            for (Task nt : nextTasksToInsert) {
                sendBellNotification('New Task Created', 'You have been assigned: ' + nt.Subject, nt.WhatId, nt.OwnerId);
            }
        }

        if (!casesToClose.isEmpty()) update casesToClose;

        for (Id caseId : casesToFireApproval) {
            submitForApproval(caseId, 'Submitting Deed of Assignment for Financial & CFO Dual Approval.');
        }
    }

    // =========================================================================
    // HELPER METHODS
    // =========================================================================
    /**
     * Sends the case up for the Finance and CFO approval (BRD DOA 05).
     *
     * Who those two people are is read from the roles named in Case Settings and written onto the
     * case first, because the approval process routes to those fields. If either role has nobody in
     * it the case is NOT submitted: an approval nobody can act on would strand the case silently,
     * so Customer Service is told instead and the case stays where it is.
     */
    public static void submitForApproval(Id caseId, String comments) {
        Id ownerId = null;
        try {
            Case record = [
                SELECT Id, CaseNumber, OwnerId, Finance_Approver__c, CFO_Approver__c,
                       Pending_Amount__c, Interest_Amount__c, Figures_As_At__c,
                       Opportunity__r.Total_Amount_Due__c, Opportunity__r.Total_Interest_Accumulated__c
                FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
            ];
            // BRD DOA 05.1 and 05.3: the approvers decide on the pending amount and the interest
            // position, computed now and read-only. Stamped rather than left to a formula so the
            // figures are the ones they were shown, and recomputed on every re-trigger (05.6) so a
            // stale amount is never put back in front of them.
            if (record.Opportunity__r != null) {
                record.Pending_Amount__c = record.Opportunity__r.Total_Amount_Due__c;
                record.Interest_Amount__c = record.Opportunity__r.Total_Interest_Accumulated__c;
                record.Figures_As_At__c = Date.today();
            }
            ownerId = record.OwnerId;
            DoaApprovers.Pair approvers = DoaApprovers.stampOn(record);
            if (!approvers.complete) {
                String gap = 'Case ' + record.CaseNumber + ' could not go for approval: no active user '
                    + 'holds the role set for ' + approvers.missing + ' in Case Settings.';
                System.debug(LoggingLevel.ERROR, gap);
                sendBellNotification('Approval not raised', gap, record.Id, record.OwnerId);
                return;
            }
            Database.update(record, AccessLevel.SYSTEM_MODE);

            Approval.ProcessSubmitRequest req = new Approval.ProcessSubmitRequest();
            req.setComments(String.isNotBlank(comments) ? comments : 'Submitting for Dual Approval.');
            req.setObjectId(caseId);
            req.setProcessDefinitionNameOrId('DOA_Financial_Dual_Approval');
            // The approval process only lets the case OWNER submit, but whoever closes the task
            // that triggers it is Finance, not the owner, so submitting as the running user is
            // refused and the case never goes up. Submitting on the owner's behalf keeps the
            // restriction meaningful without stranding the case.
            if (ownerId != null && String.valueOf(ownerId).startsWith('005')) {
                req.setSubmitterId(ownerId);
            }
            Approval.process(req);
        } catch (Exception ex) {
            // This used to go to the debug log and nowhere else, which is exactly how a rejected
            // submission went unnoticed: the task closed, the case looked fine, and no approval
            // existed. Whoever owns the case is told instead.
            String gap = 'Case ' + caseId + ' could not be sent for approval: ' + ex.getMessage();
            System.debug(LoggingLevel.ERROR, gap);
            if (ownerId != null) {
                sendBellNotification('Approval not raised', gap, caseId, ownerId);
            }
        }
    }

    // Who holds a role does not change inside one save, and these lanes ask for the same handful of
    // roles several times over. Asking once per transaction is what keeps a task closure - which
    // runs every case lane's handler - clear of the 100 query limit.
    private static Map<String, Id> roleHolders = new Map<String, Id>();

    /**
     * The Customer record type, for an account these flows raise for a BUYER.
     *
     * It has to be said out loud. An Account saved without one takes the DEFAULT record type of
     * whoever is saving, and for the Customer Service profile that default is Channel Partner - so
     * a new buyer arrived filed as a partner, collected a partner's document folders, and had its
     * SharePoint folder created under "Channel Partner" instead of "Customer".
     *
     * Null where the org has no active Customer record type, in which case the account is left to
     * the default rather than failing the signing.
     */
    public static Id customerRecordTypeId() {
        if (customerTypeResolved) {
            return customerType;
        }
        Schema.RecordTypeInfo customer = Account.SObjectType.getDescribe()
            .getRecordTypeInfosByDeveloperName().get('Customer');
        customerType = customer != null && customer.isActive() && !customer.isMaster()
            ? customer.getRecordTypeId() : null;
        customerTypeResolved = true;
        return customerType;
    }

    private static Id customerType;
    private static Boolean customerTypeResolved = false;

    public static Id getUserByRole(String roleName) {
        if (String.isBlank(roleName)) {
            return null;
        }
        if (roleHolders.containsKey(roleName)) {
            return roleHolders.get(roleName);
        }
        List<User> users = [
            SELECT Id FROM User 
            WHERE (UserRole.Name = :roleName OR UserRole.DeveloperName = :roleName) 
              AND IsActive = true  WITH SYSTEM_MODE
            ORDER BY CreatedDate ASC 
            LIMIT 1
        ];
        Id holder = users.isEmpty() ? null : users[0].Id;
        roleHolders.put(roleName, holder);
        return holder;
    }

    // Same reasoning: one notification type, asked for once rather than once per bell.
    private static Id notificationTypeId;
    private static Boolean notificationTypeLookedUp = false;

    public static void sendBellNotification(String title, String body, Id targetId, Id recipientId) {
        if (recipientId == null) {
            return;
        }
        try {
            if (!notificationTypeLookedUp) {
                List<CustomNotificationType> types = [
                    SELECT Id FROM CustomNotificationType 
                    WHERE DeveloperName = 'CaseTransferbellnotification' WITH SYSTEM_MODE
                    LIMIT 1
                ];
                notificationTypeId = types.isEmpty() ? null : types[0].Id;
                notificationTypeLookedUp = true;
            }
            if (notificationTypeId == null) {
                return;
            }
            Messaging.CustomNotification notif = new Messaging.CustomNotification();
            notif.setTitle(title);
            notif.setBody(body);
            notif.setNotificationTypeId(notificationTypeId);
            notif.setTargetId(targetId);
            notif.send(new Set<String>{ String.valueOf(recipientId) });
        } catch (Exception ex) {
            System.debug(LoggingLevel.WARN, 'Bell notification not sent: ' + ex.getMessage());
        }
    }

    /**
     * DOA 09 - the confirmed deed to the customer as Legal closes "Confirm / amend DOA". When Legal
     * generated the deed on the Next Action screen (CaseClmDocuments), that PDF goes with the team's
     * document email and a refusal is reported back so the step stays open; a step closed without it
     * sends the plain notice as before.
     */
    private static void sendDOAEmailedToCustomer(Case c) {
        Messaging.EmailFileAttachment deed = CaseClmDocuments.attachmentFor(c.Id);
        try {
            String recipient = String.isNotBlank(c.ContactEmail) ? c.ContactEmail : c.New_Buyer_Email__c;
            if (String.isBlank(recipient)) {
                if (deed != null) {
                    CaseClmDocuments.noteRefusal(c.Id, 'there is no email address on the ticket');
                }
                return;
            }

            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
            mail.setToAddresses(new List<String>{ recipient });
            mail.setSaveAsActivity(false);
            if (deed == null) {
                mail.setSubject('Deed of Assignment Draft for Review - Case #' + c.CaseNumber);
                mail.setPlainTextBody('Dear Customer,\n\nYour Deed of Assignment draft has been reviewed and finalized by our Legal Department.\n\nWarm regards,\nJohn Keells Properties');
                Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ mail });
                return;
            }
            // The generated deed goes with the team's document email (DocGenDelivery), to the same
            // person; a refusal is noted so Legal's screen stays open.
            CaseClmDocuments.sendFiledDocument(c.Id, CaseClmDocuments.KEY_DOA, c.Opportunity__c,
                new List<CaseClmDocuments.Recipient>{ new CaseClmDocuments.Recipient(
                    String.isNotBlank(c.ContactEmail) ? null : c.New_Buyer_Name__c, recipient) });
        } catch (Exception ex) {
            if (deed != null) {
                CaseClmDocuments.noteRefusal(c.Id, ex.getMessage());
            }
            System.debug('Email notification note: ' + ex.getMessage());
        }
    }
}