/**
 * The deposit stage of a booking (BRD v2.0 SW 10 - SW 17): the collection account, the offer
 * letter that starts the deposit clock, the overdue path, the extension ladder, the revocation,
 * and the inventory status of the unit on the way.
 *
 *   SW 10  map ONE collection account per booking, by the booking's currency (OP-4: the currency
 *          basis is still open, so the Opportunity currency decides):
 *            special payment plan, or "Without Escrow"  -> the project's active VIRTUAL account
 *                                                          (Bank_Detail__c). Shared by many units.
 *            "With Escrow"                              -> a free ESCROW account drawn from the
 *                                                          project's pool. Single use.
 *          No account for the type and currency blocks the mapping, and the administrator is told.
 *          The pool running low (ESCROW_LOW_STOCK or fewer left) also alerts the administrator.
 *   SW 11  at Negotiation, Generate Offer Letter Doc produces as many offer letters as Sales needs,
 *          each for the cost sheet they pick: nothing is stamped. Once the cost sheet is finalised,
 *          Issue Offer Letter generates THE offer letter, once, for the finalised cost sheet: it
 *          stamps the issue date, copies the project's deposit window onto the booking with the due
 *          date, and marks the unit Booked. From then on the account mapping is locked.
 *   SW 12  every customer receipt records the account it was paid into; a deposit receipt that is
 *          not the amount still outstanding needs a Remark (or Variance Note) saying why. A deposit paid in full closes
 *          the open overdue task.
 *   SW 13  past the due date and not paid in full: the daily batch raises Deposit Amount Overdue to
 *          the advisor. Its Customer Response routes the booking:
 *            No Response / Not Paying       -> revoked
 *            Requesting Time Extension      -> the standard approval process for the count (SW 14)
 *   SW 14  Deposit_Extension_1 -> Head of Department, Deposit_Extension_2 -> Head of Sales,
 *          Deposit_Extension_3 -> CFO and FC together (the first response stands). The booking
 *          carries its approvers (Extension_Approver__c / _2__c, filled here on submission) and is
 *          locked by Salesforce while the request is pending. The decision lands on the
 *          Approval_Status_TE_* field of the level and this class acts on it in the Opportunity
 *          trigger: Approved moves the due date exactly 7 days, Rejected revokes. A 4th extension
 *          is a governed exception and cannot be requested.
 *   SW 15  revocation, all in one save: the booking is cancelled with its reason, the unit is
 *          Available, an escrow account is deactivated for good, a virtual account is released.
 *          The booking is stamped first; the Opportunity trigger then releases the rest, so a
 *          failure anywhere takes the whole save back.
 *   SW 16  Finance completing the deposit confirmation stamps the receipt as confirmed and emails
 *          the customer, always from the org-wide address named in the Sales_CS_From_Address label
 *          (a user's own address may not be allowed to send). No such address, or a failed send,
 *          raises a resend task to CS.
 *   SW 17  the SAP Sales Order number landing on the booking marks the unit Sold.
 *
 * The tasks themselves are raised, gated and routed by OpportunitySalesFlow; this class does what
 * their outcomes mean for the booking. Without sharing for the same reason as that engine: Sales,
 * Finance and the approvers act in turn on records they do not all own.
 */
public without sharing class OpportunityDepositStage {

    public class DepositException extends Exception {}

    public static final String ACCOUNT_VIRTUAL = 'Virtual Account';
    public static final String ACCOUNT_ESCROW  = 'Escrow Account';

    public static final String RESPONSE_NO_RESPONSE = 'No Response';
    public static final String RESPONSE_NOT_PAYING  = 'Not Paying';
    public static final String RESPONSE_EXTENSION   = 'Requesting Time Extension';

    public static final String REVOKED_NO_RESPONSE     = 'No Response';
    public static final String REVOKED_NOT_PAYING      = 'Not Paying';
    public static final String REVOKED_EXTENSION_NO    = 'Extension Rejected';
    public static final String REVOKED_UNPAID_EXTENDED = 'Unpaid After Extension';

    public static final Integer EXTENSION_DAYS   = 7;
    public static final Integer MAX_EXTENSIONS   = 3;
    public static final Integer ESCROW_LOW_STOCK = 2;

    /** DocGenController's key for the offer letter. */
    public static final String OFFER_LETTER_KEY = 'Call_For_Offers';

    /** The stage at which offer letters are generated for a cost sheet of Sales' choosing. */
    public static final String STAGE_NEGOTIATION = 'Negotiation';

    /** The standard approval process of the 1st, 2nd and 3rd extension, in that order (SW 14.1). */
    public static final List<String> EXTENSION_PROCESSES = new List<String>{
        'Deposit_Extension_1', 'Deposit_Extension_2', 'Deposit_Extension_3'
    };
    /** Where each level's decision lands (the processes' field updates), by level. */
    private static final Map<String, Integer> LEVEL_BY_STATUS_FIELD = new Map<String, Integer>{
        'Approval_Status_TE_HOD__c' => 1,
        'Approval_Status_TE_HeadSales__c' => 2,
        'Approval_Status_TE_CFO__c' => 3
    };
    private static final String APPROVED = 'Approved';
    private static final String REJECTED = 'Rejected';
    // Extension approvers (SW 14.1). The advisor's Head of Department is the Senior Manager Sales
    // and the Head of Sales the Chief Commercial Officer, as the role hierarchy has them.
    private static final String ROLE_HEAD_OF_DEPARTMENT = 'Senior_Manager_Sales';
    private static final String ROLE_HEAD_OF_SALES      = 'Chief_Commercial_Officer';
    private static final String ROLE_CFO                = 'Chief_Financial_Officer_Property_Group';
    private static final String ROLE_FC                 = 'Financial_Controller_Property_Group';

    /** True only while issueOfferLetter generates the letter: the one road to it (DocGenController checks). */
    public static Boolean issuing = false;

    // An approval's field update makes the Opportunity trigger run once more in the same save:
    // these keep a decision from being acted on twice.
    private static Set<Id> decidedThisSave = new Set<Id>();
    private static Set<Id> releasedThisSave = new Set<Id>();
    private static Set<Id> extendedNoticeSent = new Set<Id>();

    /** Document templates are not available to Apex tests: a test that is not about the PDF turns it off. */
    @TestVisible
    private static Boolean GENERATE_DOCUMENT = true;

    // ====================================================================================
    // SW 10 - MAPPING THE COLLECTION ACCOUNT (called when the cost sheet is finalised)
    // ====================================================================================
    /** Without Escrow, or a special payment plan: the project's active virtual account in the booking's currency. */
    public static Id mapVirtualAccount(Id oppId) {
        Opportunity opp = loadOpp(oppId);
        assertNotLocked(opp);
        assertHasProject(opp);
        List<Bank_Detail__c> accounts = [
            SELECT Id FROM Bank_Detail__c
            WHERE Project__c = :opp.Project__c AND Active__c = true AND CurrencyIsoCode = :opp.CurrencyIsoCode
            WITH SYSTEM_MODE LIMIT 2
        ];
        if (accounts.isEmpty()) {
            String msg = 'No active virtual account in ' + opp.CurrencyIsoCode + ' is set up for '
                + opp.Project__r.Name + ', so no offer letter can be issued for ' + opp.Name
                + '. An administrator needs to add one (SW 10.10).';
            alertAdmin('No virtual account', msg, opp.Id);
            throw new DepositException(msg);
        }
        if (accounts.size() > 1) {
            throw new DepositException('More than one active virtual account in ' + opp.CurrencyIsoCode
                + ' is set up for ' + opp.Project__r.Name + '. Keep one active per currency.');
        }
        // A booking that answered With Escrow before, and changed its mind before any letter was
        // issued, gives the escrow account back to the pool: it was never used in a letter.
        releaseUnusedEscrow(opp.Id);
        Database.update(new Opportunity(
            Id = opp.Id, Bank_Detail__c = accounts[0].Id, Collection_Account_Type__c = ACCOUNT_VIRTUAL
        ), AccessLevel.SYSTEM_MODE);
        return accounts[0].Id;
    }

    /** With Escrow: the booking keeps the escrow account it already holds, or draws a free one from the pool. */
    public static Id mapEscrowAccount(Id oppId, Id unitId) {
        Opportunity opp = loadOpp(oppId);
        assertNotLocked(opp);
        assertHasProject(opp);
        List<Escrow_Account__c> held = [
            SELECT Id FROM Escrow_Account__c
            WHERE Opportunity__c = :opp.Id AND Status__c = true WITH SYSTEM_MODE LIMIT 1
        ];
        Id escrowId = held.isEmpty() ? drawEscrow(opp, unitId != null ? unitId : opp.Unit__c) : held[0].Id;
        Database.update(new Opportunity(
            Id = opp.Id, Bank_Detail__c = null, Collection_Account_Type__c = ACCOUNT_ESCROW
        ), AccessLevel.SYSTEM_MODE);
        return escrowId;
    }

    /** Takes the first free escrow account of the project and currency, and maps it to the booking. */
    private static Id drawEscrow(Opportunity opp, Id unitId) {
        // Locked, so two bookings finalised at the same moment can never draw the same account.
        Integer enoughToCount = ESCROW_LOW_STOCK + 2;
        List<Escrow_Account__c> pool = [
            SELECT Id, Name FROM Escrow_Account__c
            WHERE Project__c = :opp.Project__c AND CurrencyIsoCode = :opp.CurrencyIsoCode
              AND Status__c = true AND Opportunity__c = null AND Deactivated_On__c = null
            WITH SYSTEM_MODE
            LIMIT :enoughToCount
            FOR UPDATE
        ];
        if (pool.isEmpty()) {
            String msg = 'No free escrow account in ' + opp.CurrencyIsoCode + ' is left for '
                + opp.Project__r.Name + ', so ' + opp.Name + ' cannot be mapped to one. An administrator '
                + 'needs to add escrow accounts to the pool (SW 10.10).';
            alertAdmin('Escrow pool empty', msg, opp.Id);
            throw new DepositException(msg);
        }
        Escrow_Account__c chosen = pool[0];
        Database.update(new Escrow_Account__c(Id = chosen.Id, Opportunity__c = opp.Id, Unit__c = unitId),
            AccessLevel.SYSTEM_MODE);
        Integer left = pool.size() - 1;
        if (left <= ESCROW_LOW_STOCK) {
            alertAdmin('Escrow accounts running low',
                (left == 0 ? 'No' : 'Only ' + left) + ' free escrow account' + (left == 1 ? '' : 's') + ' in '
                    + opp.CurrencyIsoCode + ' left for ' + opp.Project__r.Name + '. Add more before a booking '
                    + 'is blocked: every offer letter uses one (SW 10.12b).', opp.Id);
        }
        return chosen.Id;
    }

    private static void releaseUnusedEscrow(Id oppId) {
        List<Escrow_Account__c> held = [
            SELECT Id FROM Escrow_Account__c
            WHERE Opportunity__c = :oppId AND Status__c = true WITH SYSTEM_MODE
        ];
        for (Escrow_Account__c e : held) {
            e.Opportunity__c = null;
            e.Unit__c = null;
        }
        if (!held.isEmpty()) {
            Database.update(held, AccessLevel.SYSTEM_MODE);
        }
    }

    private static void assertNotLocked(Opportunity opp) {
        if (opp.Offer_Letter_Issued_Date__c != null) {
            throw new DepositException('The offer letter for ' + opp.Name + ' was issued on '
                + opp.Offer_Letter_Issued_Date__c.format() + ', so its collection account is locked (SW 10.12).');
        }
    }

    private static void assertHasProject(Opportunity opp) {
        if (opp.Project__c == null) {
            throw new DepositException('Tag the project on ' + opp.Name + ' first: its accounts come from the project.');
        }
    }

    // ====================================================================================
    // SW 11 - OFFER LETTERS: as many as needed at Negotiation, THE one once finalised
    // ====================================================================================
    public class LetterState {
        @AuraEnabled public Boolean issued;
        /** The letter went to the customer. Issued but not sent, it can be generated again. */
        @AuraEnabled public Boolean sent;
        @AuraEnabled public Date issuedOn;
        @AuraEnabled public Date depositDueDate;
        @AuraEnabled public String accountType;
        @AuraEnabled public String accountLabel;
        /** The finalised cost sheet the letter is (or will be) generated for. */
        @AuraEnabled public String costSheetName;
        /** Why no letter can be generated now. Empty when it can. */
        @AuraEnabled public List<String> blockers;
    }

    public static LetterState letterState(Id oppId) {
        Opportunity opp = loadOpp(oppId);
        Escrow_Account__c escrow = activeEscrow(opp.Id);
        Cost_Sheet__c sheet = finalisedCostSheet(opp.Id);
        LetterState s = new LetterState();
        s.issued = opp.Offer_Letter_Issued_Date__c != null;
        s.sent = opp.Offer_Letter_Sent__c == true;
        s.issuedOn = opp.Offer_Letter_Issued_Date__c;
        s.depositDueDate = opp.Deposit_Due_Date__c;
        s.accountType = opp.Collection_Account_Type__c;
        s.accountLabel = accountLabel(opp, escrow);
        s.costSheetName = sheet == null ? null : sheet.Name;
        s.blockers = s.issued && s.sent ? new List<String>() : blockers(opp, escrow, sheet);
        return s;
    }

    /**
     * Generates THE offer letter, for the finalised cost sheet: it starts the deposit clock and
     * books the unit. Once only, unless it never reached the customer (the generation failed or the screen was
     * closed before Send): then it is generated again and the deposit window starts from the new letter.
     * If the letter cannot be started, nothing of this is kept.
     */
    public static DocGenController.GenerateResult issueOfferLetter(Id oppId) {
        Opportunity opp = loadOpp(oppId);
        if (opp.Offer_Letter_Issued_Date__c != null && opp.Offer_Letter_Sent__c == true) {
            throw new DepositException('The offer letter was already issued on '
                + opp.Offer_Letter_Issued_Date__c.format() + ' and is in this booking\'s files.');
        }
        List<String> gaps = blockers(opp, activeEscrow(opp.Id), finalisedCostSheet(opp.Id));
        if (!gaps.isEmpty()) {
            if (opp.Project__c == null || opp.Project__r.Deposit_Collection_Threshold__c == null) {
                alertAdmin('Deposit window missing', 'The offer letter for ' + opp.Name + ' cannot be issued: '
                    + 'no deposit collection window is set on ' + (opp.Project__c == null ? 'its project'
                    : opp.Project__r.Name) + ' (SW 12.4d).', opp.Id);
            }
            throw new DepositException('The offer letter cannot be generated yet: '
                + OpportunitySalesFlow.andList(gaps) + '.');
        }

        // The letter carries the project logo, fetched by a callout: that has to happen before this
        // transaction writes anything, so it is fetched (and cached for the letter) now.
        if (GENERATE_DOCUMENT) {
            DocGenController.prefetchLogo(opp.Id, OFFER_LETTER_KEY);
        }
        Savepoint sp = Database.setSavepoint();
        try {
            Integer window = opp.Project__r.Deposit_Collection_Threshold__c.intValue();
            Database.update(new Opportunity(
                Id = opp.Id,
                Offer_Letter_Issued_Date__c = Date.today(),
                Deposit_Window_Days__c = window,
                Deposit_Due_Date__c = Date.today().addDays(window)
            ), AccessLevel.SYSTEM_MODE);
            setUnitStatus(new Set<Id>{ opp.Unit__c }, unitStatus('Booked'),
                new Set<String>{ unitStatus('Available'), unitStatus('On Hold') });
            issuing = true;
            DocGenController.GenerateResult result;
            if (GENERATE_DOCUMENT) {
                result = DocGenController.generateDocument(opp.Id, OFFER_LETTER_KEY, null, null);
            } else {
                result = new DocGenController.GenerateResult();
                result.isSuccess = true;
            }
            issuing = false;
            if (result == null || result.isSuccess != true) {
                Database.rollback(sp);
            }
            return result;
        } catch (Exception e) {
            issuing = false;
            Database.rollback(sp);
            throw e;
        }
    }

    private static List<String> blockers(Opportunity opp, Escrow_Account__c escrow, Cost_Sheet__c sheet) {
        List<String> gaps = new List<String>();
        if (opp.StageName != OpportunitySalesFlow.STAGE_OFFER) {
            gaps.add('the booking is not at ' + OpportunitySalesFlow.STAGE_OFFER);
        }
        if (sheet == null) {
            gaps.add('no cost sheet has been finalised - the offer letter is issued for the finalised one');
        }
        if (opp.Project__c == null || opp.Project__r.Deposit_Collection_Threshold__c == null) {
            gaps.add('the project has no deposit collection window - an administrator has been told (SW 12.4d)');
        }
        if (String.isBlank(opp.Collection_Account_Type__c)) {
            gaps.add('With or Without Escrow has not been answered - finalise the cost sheet (SW 10.8)');
        } else if (opp.Collection_Account_Type__c == ACCOUNT_VIRTUAL && opp.Bank_Detail__c == null) {
            gaps.add('no virtual account is mapped to the booking (SW 10.10)');
        } else if (opp.Collection_Account_Type__c == ACCOUNT_ESCROW && escrow == null) {
            gaps.add('no escrow account is mapped to the booking (SW 10.10)');
        }
        return gaps;
    }

    /** The booking's finalised cost sheet (the latest, should there be more than one). */
    public static Cost_Sheet__c finalisedCostSheet(Id oppId) {
        List<Cost_Sheet__c> found = [
            SELECT Id, Name FROM Cost_Sheet__c
            WHERE Opportunity__c = :oppId AND finalize_CostSheet__c = true WITH SYSTEM_MODE
            ORDER BY LastModifiedDate DESC LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    /** One cost sheet Sales can generate a Negotiation offer letter for, and why not if they cannot. */
    public class DraftChoice {
        @AuraEnabled public Id costSheetId;
        @AuraEnabled public String name;
        @AuraEnabled public String paymentScheme;
        @AuraEnabled public Decimal totalInclusiveOfTax;
        @AuraEnabled public String currencyCode;
        @AuraEnabled public Datetime createdDate;
        /** Null when a letter can be generated for it. */
        @AuraEnabled public String unavailableReason;
    }

    /** The booking's cost sheets, newest first, each with whether a letter can be generated for it. */
    public static List<DraftChoice> draftChoices(Id oppId) {
        List<Cost_Sheet__c> sheets = [
            SELECT Id, Name, CreatedDate, CurrencyIsoCode, Total_Pricing_Value__c,
                   Payment_Scheme__r.Name, Discount_Amount__c, Discount_Approval_Status__c,
                   Senior_Manager_Sales_Approval_Status__c, Chief_Commercial_Approval_Status__c,
                   Sector_Head_GMC_Approval_Status__c
            FROM Cost_Sheet__c WHERE Opportunity__c = :oppId WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
        ];
        Set<Id> pending = new Set<Id>();
        if (!sheets.isEmpty()) {
            Set<Id> sheetIds = new Map<Id, Cost_Sheet__c>(sheets).keySet();
            for (ProcessInstance p : [
                SELECT TargetObjectId FROM ProcessInstance
                WHERE TargetObjectId IN :sheetIds AND Status = 'Pending'
                WITH SYSTEM_MODE
            ]) {
                pending.add(p.TargetObjectId);
            }
        }
        List<DraftChoice> result = new List<DraftChoice>();
        for (Cost_Sheet__c cs : sheets) {
            DraftChoice c = new DraftChoice();
            c.costSheetId = cs.Id;
            c.name = cs.Name;
            c.paymentScheme = cs.Payment_Scheme__r == null ? null : cs.Payment_Scheme__r.Name;
            c.totalInclusiveOfTax = cs.Total_Pricing_Value__c;
            c.currencyCode = cs.CurrencyIsoCode;
            c.createdDate = cs.CreatedDate;
            // Only an approved price goes to the customer (SW 06 / SW 09): see CostSheetDiscount.isApproved
            if (pending.contains(cs.Id)) {
                c.unavailableReason = 'Its price is still awaiting approval.';
            } else {
                c.unavailableReason = CostSheetDiscount.notApprovedReason(cs);
            }
            result.add(c);
        }
        return result;
    }

    /**
     * Generate Offer Letter Doc: an offer letter for the cost sheet Sales picked, at Negotiation.
     * As many as needed; none of them stamps anything, books the unit or maps an account.
     */
    public static DocGenController.GenerateResult generateNegotiationLetter(Id oppId, Id costSheetId) {
        Opportunity opp = loadOpp(oppId);
        if (opp.StageName != STAGE_NEGOTIATION) {
            throw new DepositException('Offer letters for a chosen cost sheet are generated at ' + STAGE_NEGOTIATION
                + '. Once the cost sheet is finalised, the offer letter is generated from the Issue Offer Letter step.');
        }
        DraftChoice chosen;
        for (DraftChoice c : draftChoices(opp.Id)) {
            if (c.costSheetId == costSheetId) {
                chosen = c;
            }
        }
        if (chosen == null) {
            throw new DepositException('Choose one of this booking\'s cost sheets.');
        }
        if (chosen.unavailableReason != null) {
            throw new DepositException('No offer letter can be generated for ' + chosen.name + ': ' + chosen.unavailableReason);
        }
        if (!GENERATE_DOCUMENT) {
            DocGenController.GenerateResult fake = new DocGenController.GenerateResult();
            fake.isSuccess = true;
            return fake;
        }
        return DocGenController.generateOfferLetterForCostSheet(opp.Id, costSheetId);
    }

    private static String accountLabel(Opportunity opp, Escrow_Account__c escrow) {
        if (opp.Collection_Account_Type__c == ACCOUNT_VIRTUAL && opp.Bank_Detail__r != null) {
            return 'Virtual account ' + opp.Bank_Detail__r.Name
                + (String.isNotBlank(opp.Bank_Detail__r.Account_Number__c) ? ' (' + opp.Bank_Detail__r.Account_Number__c + ')' : '');
        }
        if (opp.Collection_Account_Type__c == ACCOUNT_ESCROW && escrow != null) {
            return 'Escrow account ' + escrow.Name
                + (escrow.Account_Number__c != null ? ' (' + escrow.Account_Number__c.toPlainString() + ')' : '');
        }
        return null;
    }

    private static Escrow_Account__c activeEscrow(Id oppId) {
        List<Escrow_Account__c> found = [
            SELECT Id, Name, Account_Number__c FROM Escrow_Account__c
            WHERE Opportunity__c = :oppId AND Status__c = true WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    // ====================================================================================
    // SW 12 - RECEIPTS: the account paid into, the variance note, a deposit paid in full
    // ====================================================================================
    /**
     * SW 12.5 / 25.5: every receipt names the unit it is for - the booking's unit, whose SAP Material Code the
     * receipt form shows. A unit given explicitly is kept.
     */
    public static void tagReceiptUnits(List<Receipt_Log__c> receipts) {
        Set<Id> oppIds = new Set<Id>();
        for (Receipt_Log__c r : receipts) {
            if (r.Unit__c == null && r.Opportunity__c != null) {
                oppIds.add(r.Opportunity__c);
            }
        }
        if (oppIds.isEmpty()) {
            return;
        }
        Map<Id, Opportunity> opps = new Map<Id, Opportunity>([
            SELECT Id, Unit__c FROM Opportunity WHERE Id IN :oppIds WITH SYSTEM_MODE
        ]);
        for (Receipt_Log__c r : receipts) {
            Opportunity opp = r.Unit__c == null && r.Opportunity__c != null ? opps.get(r.Opportunity__c) : null;
            if (opp != null) {
                r.Unit__c = opp.Unit__c;
            }
        }
    }

    public static void beforeReceiptsInserted(List<Receipt_Log__c> receipts) {
        Set<Id> oppIds = new Set<Id>();
        for (Receipt_Log__c r : receipts) {
            if (OpportunitySalesFlow.isCustomerPayment(r)) {
                oppIds.add(r.Opportunity__c);
            }
        }
        if (oppIds.isEmpty()) {
            return;
        }
        Map<Id, Opportunity> opps = new Map<Id, Opportunity>([
            SELECT Id, StageName, Bank_Detail__c, Collection_Account_Type__c
            FROM Opportunity WHERE Id IN :oppIds WITH SYSTEM_MODE
        ]);
        Map<Id, Id> escrowByOpp = new Map<Id, Id>();
        for (Escrow_Account__c e : [
            SELECT Id, Opportunity__c FROM Escrow_Account__c
            WHERE Opportunity__c IN :oppIds AND Status__c = true WITH SYSTEM_MODE
        ]) {
            escrowByOpp.put(e.Opportunity__c, e.Id);
        }
        Map<Id, Decimal> outstanding = depositOutstanding(oppIds, true);   // no booking amount on file: nothing to compare against

        for (Receipt_Log__c r : receipts) {
            Opportunity opp = OpportunitySalesFlow.isCustomerPayment(r) ? opps.get(r.Opportunity__c) : null;
            if (opp == null) {
                continue;
            }
            if (r.Receipt_Date__c == null) {
                r.Receipt_Date__c = Date.today();
            }
            if (r.Bank_Detail__c == null && r.Escrow_Account__c == null) {
                if (opp.Collection_Account_Type__c == ACCOUNT_ESCROW) {
                    r.Escrow_Account__c = escrowByOpp.get(opp.Id);
                } else {
                    r.Bank_Detail__c = opp.Bank_Detail__c;
                }
            }
            if (opp.StageName != OpportunitySalesFlow.STAGE_OFFER || !outstanding.containsKey(opp.Id)) {
                continue;
            }
            Decimal due = outstanding.get(opp.Id);
            Decimal amount = r.Amount__c == null ? 0 : r.Amount__c;
            if (due != null && amount != due && String.isBlank(r.Variance_Note__c) && String.isBlank(r.Remarks__c)) {
                r.addError('This receipt is ' + OpportunitySalesFlow.money(amount) + ' but the deposit still '
                    + 'outstanding is ' + OpportunitySalesFlow.money(due) + '. Add a Remark saying why (SW 12.7).');
            }
            // Several receipts in one save: each one is checked against what the earlier ones left.
            if (due != null) {
                outstanding.put(opp.Id, Math.max(due - amount, 0));
            }
        }
    }

    /** A deposit paid in full needs no overdue follow-up. */
    public static void afterReceiptsInserted(List<Receipt_Log__c> receipts) {
        Set<Id> oppIds = new Set<Id>();
        for (Receipt_Log__c r : receipts) {
            if (OpportunitySalesFlow.isCustomerPayment(r)) {
                oppIds.add(r.Opportunity__c);
            }
        }
        if (oppIds.isEmpty()) {
            return;
        }
        Set<Id> paid = new Set<Id>();
        Map<Id, Decimal> outstanding = depositOutstanding(oppIds);
        for (Opportunity opp : [
            SELECT Id FROM Opportunity
            WHERE Id IN :oppIds AND StageName = :OpportunitySalesFlow.STAGE_OFFER WITH SYSTEM_MODE
        ]) {
            Decimal due = outstanding.get(opp.Id);
            if (due != null && due <= 0) {
                paid.add(opp.Id);
            }
        }
        if (paid.isEmpty()) {
            return;
        }
        OpportunitySalesFlow.closeBySystem([
            SELECT Id, Description FROM Task
            WHERE WhatId IN :paid AND Subject = :OpportunitySalesFlow.TASK_OVERDUE AND Status != 'Completed'
            WITH SYSTEM_MODE
        ], 'Closed automatically: the deposit has been received in full.');
    }

    /**
     * The deposit still to pay: the booking amount (the first payment schedule row by sequence,
     * else the Token Amount) less the customer receipts. Not in the map when no booking amount is
     * known and nothing has been paid; 0 when nothing is known but something has been paid.
     */
    public static Map<Id, Decimal> depositOutstanding(Set<Id> oppIds) {
        return depositOutstanding(oppIds, false);
    }

    /** knownOnly: leave out bookings with no booking amount on file at all. */
    private static Map<Id, Decimal> depositOutstanding(Set<Id> oppIds, Boolean knownOnly) {
        Map<Id, Decimal> bookingAmount = new Map<Id, Decimal>();
        for (Payment_Schedule__c row : [
            SELECT Opportunity__c, Total_Amount_Inclusive_Of_Tax__c FROM Payment_Schedule__c
            WHERE Opportunity__c IN :oppIds AND Schedule_Type__c != 'Customization'
            WITH SYSTEM_MODE
            ORDER BY Opportunity__c, Installment_Sequence__c ASC NULLS LAST, CreatedDate ASC
        ]) {
            if (!bookingAmount.containsKey(row.Opportunity__c) && row.Total_Amount_Inclusive_Of_Tax__c != null) {
                bookingAmount.put(row.Opportunity__c, row.Total_Amount_Inclusive_Of_Tax__c);
            }
        }
        for (Opportunity opp : [SELECT Id, Token_Amount__c FROM Opportunity WHERE Id IN :oppIds WITH SYSTEM_MODE]) {
            if (!bookingAmount.containsKey(opp.Id) && opp.Token_Amount__c != null && opp.Token_Amount__c > 0) {
                bookingAmount.put(opp.Id, opp.Token_Amount__c);
            }
        }
        Map<Id, Decimal> paid = new Map<Id, Decimal>();
        for (Receipt_Log__c r : [
            SELECT Opportunity__c, Case__c, Type__c, Amount__c FROM Receipt_Log__c
            WHERE Opportunity__c IN :oppIds WITH SYSTEM_MODE
        ]) {
            if (OpportunitySalesFlow.isCustomerPayment(r)) {
                Decimal sofar = paid.containsKey(r.Opportunity__c) ? paid.get(r.Opportunity__c) : 0;
                paid.put(r.Opportunity__c, sofar + (r.Amount__c == null ? 0 : r.Amount__c));
            }
        }
        Map<Id, Decimal> result = new Map<Id, Decimal>();
        for (Id oppId : oppIds) {
            Decimal received = paid.containsKey(oppId) ? paid.get(oppId) : 0;
            if (bookingAmount.containsKey(oppId)) {
                result.put(oppId, Math.max(bookingAmount.get(oppId) - received, 0));
            } else if (received > 0 && !knownOnly) {
                result.put(oppId, 0);
            }
        }
        return result;
    }

    // ====================================================================================
    // SW 13 - THE DAILY OVERDUE CHECK (BatchForDepositCollectionReminder)
    // ====================================================================================
    public static void raiseOverdue(Set<Id> oppIds) {
        List<Opportunity> late = [
            SELECT Id, Deposit_Due_Date__c, Number_Of_Extension__c FROM Opportunity
            WHERE Id IN :oppIds AND StageName = :OpportunitySalesFlow.STAGE_OFFER
              AND Deposit_Due_Date__c < TODAY
            WITH SYSTEM_MODE
        ];
        if (late.isEmpty()) {
            return;
        }
        Set<Id> lateIds = new Map<Id, Opportunity>(late).keySet();
        Map<Id, Decimal> outstanding = depositOutstanding(lateIds);
        // While an extension is being decided, the booking is not overdue yet.
        Set<Id> awaitingDecision = extensionAwaitingDecision(lateIds);

        List<OpportunitySalesFlow.Raise> toRaise = new List<OpportunitySalesFlow.Raise>();
        for (Opportunity opp : late) {
            Decimal due = outstanding.get(opp.Id);
            if ((due != null && due <= 0) || awaitingDecision.contains(opp.Id)) {
                continue;
            }
            Integer granted = granted(opp);
            String next = granted >= MAX_EXTENSIONS
                ? 'All ' + MAX_EXTENSIONS + ' extensions have been used, so a further one is a governed exception.'
                : 'Requesting Time Extension sends it for approval (extension ' + (granted + 1) + ' of '
                    + MAX_EXTENSIONS + ').';
            toRaise.add(new OpportunitySalesFlow.Raise(opp.Id, OpportunitySalesFlow.TASK_OVERDUE,
                'The deposit was due on ' + opp.Deposit_Due_Date__c.format() + ' and '
                    + (due == null ? 'no payment has been received' : OpportunitySalesFlow.money(due) + ' is still outstanding')
                    + '. Follow up with the customer and record their response: No Response or Not Paying '
                    + 'revokes the offer letter. ' + next + ' If the customer pays, record the receipt and '
                    + 'this task closes by itself (SW 13).'));
        }
        OpportunitySalesFlow.raise(toRaise);
    }

    // ====================================================================================
    // SW 13 / 14 / 15 - WHAT A CUSTOMER RESPONSE AND AN EXTENSION DECISION LEAD TO
    // ====================================================================================
    /** Deposit Amount Overdue completed with the customer's response. */
    public static void routeOverdueResponses(List<Task> closedOverdue) {
        Set<Id> oppIds = new Set<Id>();
        for (Task t : closedOverdue) {
            oppIds.add(t.WhatId);
        }
        Map<Id, Opportunity> opps = new Map<Id, Opportunity>([
            SELECT Id, Name, Number_Of_Extension__c, Deposit_Due_Date__c FROM Opportunity
            WHERE Id IN :oppIds WITH SYSTEM_MODE
        ]);
        Map<Id, String> revokeFor = new Map<Id, String>();
        Map<Id, Task> extensionFor = new Map<Id, Task>();
        for (Task t : closedOverdue) {
            Opportunity opp = opps.get(t.WhatId);
            if (opp == null) {
                continue;
            }
            Integer granted = granted(opp);
            if (t.Customer_Response__c == RESPONSE_EXTENSION) {
                // The gate stops a 4th request before it gets here.
                if (granted < MAX_EXTENSIONS) {
                    extensionFor.put(opp.Id, t);
                }
            } else if (t.Customer_Response__c == RESPONSE_NO_RESPONSE || t.Customer_Response__c == RESPONSE_NOT_PAYING) {
                revokeFor.put(opp.Id, granted > 0 ? REVOKED_UNPAID_EXTENDED
                    : (t.Customer_Response__c == RESPONSE_NO_RESPONSE ? REVOKED_NO_RESPONSE : REVOKED_NOT_PAYING));
            }
        }
        submitExtensions(opps, extensionFor);
        revoke(revokeFor);
    }

    /**
     * Sends each booking into the standard approval process for its next extension: the booking
     * gets its approvers, then is submitted (and locked by Salesforce until the decision).
     */
    private static void submitExtensions(Map<Id, Opportunity> opps, Map<Id, Task> requestedOn) {
        if (requestedOn.isEmpty()) {
            return;
        }
        List<Opportunity> approvers = new List<Opportunity>();
        List<Approval.ProcessSubmitRequest> requests = new List<Approval.ProcessSubmitRequest>();
        for (Id oppId : requestedOn.keySet()) {
            Opportunity opp = opps.get(oppId);
            Integer level = granted(opp) + 1;
            List<Id> who = extensionApprovers(level);
            approvers.add(new Opportunity(
                Id = opp.Id,
                Extension_Approver__c = who[0],
                Extension_Approver_2__c = who.size() > 1 ? who[1] : null
            ));
            Date due = opp.Deposit_Due_Date__c == null ? Date.today() : opp.Deposit_Due_Date__c;
            Task t = requestedOn.get(oppId);
            Approval.ProcessSubmitRequest req = new Approval.ProcessSubmitRequest();
            req.setObjectId(opp.Id);
            req.setProcessDefinitionNameOrId(EXTENSION_PROCESSES[level - 1]);
            req.setComments(('The customer is asking for more time to pay the deposit due on ' + due.format()
                + '. Extension ' + level + ' of ' + MAX_EXTENSIONS + ': approving moves the due date to '
                + due.addDays(EXTENSION_DAYS).format() + ', rejecting revokes the offer letter and releases the unit '
                + '(SW 14, SW 15).' + (String.isBlank(t.Description) ? '' : '\nFrom the overdue task:\n' + t.Description)).left(3900));
            requests.add(req);
        }
        Database.update(approvers, AccessLevel.SYSTEM_MODE);
        try {
            Approval.process(requests, true);
        } catch (Exception e) {
            throw new DepositException('The extension could not be sent for approval: ' + e.getMessage());
        }
    }

    /** Who decides the extension of that level: one person, or the CFO and the FC for the 3rd. */
    private static List<Id> extensionApprovers(Integer level) {
        List<Id> who = new List<Id>();
        List<String> roles = level == 1 ? new List<String>{ ROLE_HEAD_OF_DEPARTMENT }
            : level == 2 ? new List<String>{ ROLE_HEAD_OF_SALES }
            : new List<String>{ ROLE_CFO, ROLE_FC };
        for (String role : roles) {
            Id holder = OpportunitySalesFlow.userForRoles(new List<String>{ role });
            if (holder != null && !who.contains(holder)) {
                who.add(holder);
            }
        }
        if (who.isEmpty()) {
            throw new DepositException('No active user holds the ' + String.join(roles, ' or ').replace('_', ' ')
                + ' role, so extension ' + level + ' cannot be sent for approval. Ask an administrator.');
        }
        return who;
    }

    /** Bookings with an extension request waiting for its decision. */
    public static Set<Id> extensionAwaitingDecision(Set<Id> oppIds) {
        Set<Id> result = new Set<Id>();
        for (ProcessInstance p : [
            SELECT TargetObjectId FROM ProcessInstance
            WHERE TargetObjectId IN :oppIds AND Status = 'Pending'
              AND ProcessDefinition.DeveloperName IN :EXTENSION_PROCESSES
            WITH SYSTEM_MODE
        ]) {
            result.add(p.TargetObjectId);
        }
        return result;
    }

    /**
     * Before update: an extension decision has landed on the booking (the approval process's field
     * update on its level's Approval_Status_TE_* field). Approved moves the due date 7 days and counts
     * the extension; Rejected stamps the revocation (released after the save, see afterOpportunityUpdate),
     * unless the deposit was paid in full meanwhile.
     */
    public static void beforeOpportunityUpdate(List<Opportunity> opps, Map<Id, Opportunity> oldMap) {
        if (oldMap == null) {
            return;
        }
        Map<Id, Integer> approvedLevel = new Map<Id, Integer>();
        List<Opportunity> rejectedOpps = new List<Opportunity>();
        for (Opportunity opp : opps) {
            Opportunity before = oldMap.get(opp.Id);
            if (before == null || decidedThisSave.contains(opp.Id) || opp.StageName != OpportunitySalesFlow.STAGE_OFFER) {
                continue;
            }
            for (String field : LEVEL_BY_STATUS_FIELD.keySet()) {
                String now = (String) opp.get(field);
                if (now == (String) before.get(field)) {
                    continue;
                }
                if (now == APPROVED) {
                    approvedLevel.put(opp.Id, LEVEL_BY_STATUS_FIELD.get(field));
                } else if (now == REJECTED) {
                    rejectedOpps.add(opp);
                }
            }
        }
        for (Opportunity opp : opps) {
            if (!approvedLevel.containsKey(opp.Id)) {
                continue;
            }
            decidedThisSave.add(opp.Id);
            Date newDue = (opp.Deposit_Due_Date__c == null ? Date.today() : opp.Deposit_Due_Date__c).addDays(EXTENSION_DAYS);
            opp.Number_Of_Extension__c = Math.max(approvedLevel.get(opp.Id), granted(opp) + 1);
            opp.Deposit_Due_Date__c = newDue;
            opp.Extended_Deposit_Date__c = newDue;
        }
        if (rejectedOpps.isEmpty()) {
            return;
        }
        Map<Id, Decimal> outstanding = depositOutstanding(new Map<Id, Opportunity>(rejectedOpps).keySet());
        Datetime stamp = Datetime.now();
        for (Opportunity opp : rejectedOpps) {
            decidedThisSave.add(opp.Id);
            Decimal due = outstanding.get(opp.Id);
            if (due != null && due <= 0) {
                continue;   // paid in full while the request was pending: nothing to revoke
            }
            stampRevocation(opp, REVOKED_EXTENSION_NO, stamp);
        }
    }

    /** After update: release what a revoked booking held, and tell the advisor about an approved extension. */
    public static void afterOpportunityUpdate(List<Opportunity> opps, Map<Id, Opportunity> oldMap) {
        if (oldMap == null) {
            return;
        }
        Map<Id, Opportunity> revoked = new Map<Id, Opportunity>();
        for (Opportunity opp : opps) {
            Opportunity before = oldMap.get(opp.Id);
            if (before == null) {
                continue;
            }
            if (opp.Offer_Letter_Revoked_On__c != null && before.Offer_Letter_Revoked_On__c == null
                    && !releasedThisSave.contains(opp.Id)) {
                releasedThisSave.add(opp.Id);
                revoked.put(opp.Id, opp);
            }
            if (granted(opp) > granted(before) && opp.StageName == OpportunitySalesFlow.STAGE_OFFER
                    && opp.Deposit_Due_Date__c != null && !extendedNoticeSent.contains(opp.Id)) {
                extendedNoticeSent.add(opp.Id);
                OpportunitySalesFlow.notify('Deposit extension approved',
                    'Extension ' + granted(opp) + ' of ' + MAX_EXTENSIONS + ' for ' + opp.Name + ' was approved. '
                        + 'The deposit is now due on ' + opp.Deposit_Due_Date__c.format() + '.', opp.Id, advisorOf(opp));
            }
        }
        releaseRevoked(revoked);
        releaseUnitsOfCancelled(opps, oldMap);
    }

    /**
     * Any booking that is Cancelled (revoked, sale order cancelled, or closed by hand) gives its unit
     * back: an On Hold, Booked or Sold unit is Available again, and its car parks follow it
     * (CarParkAllocation). A unit another live booking already holds is left alone, as is a unit in
     * any other status (Blocked, Rental, Under Discussion).
     */
    @TestVisible
    private static void releaseUnitsOfCancelled(List<Opportunity> opps, Map<Id, Opportunity> oldMap) {
        Map<Id, Id> unitByOpp = new Map<Id, Id>();
        for (Opportunity opp : opps) {
            Opportunity before = oldMap.get(opp.Id);
            if (before != null && opp.Unit__c != null && opp.StageName == OpportunitySalesFlow.STAGE_CANCELLED
                    && before.StageName != OpportunitySalesFlow.STAGE_CANCELLED) {
                unitByOpp.put(opp.Id, opp.Unit__c);
            }
        }
        if (unitByOpp.isEmpty()) {
            return;
        }
        Set<Id> unitIds = new Set<Id>(unitByOpp.values());
        for (Opportunity other : [
            SELECT Unit__c FROM Opportunity
            WHERE Unit__c IN :unitIds AND Id NOT IN :unitByOpp.keySet()
              AND StageName != :OpportunitySalesFlow.STAGE_CANCELLED AND IsClosed = false
              AND Cost_Sheet_Finalised__c = true
            WITH SYSTEM_MODE
        ]) {
            unitIds.remove(other.Unit__c);
        }
        setUnitStatus(unitIds, unitStatus('Available'),
            new Set<String>{ unitStatus('On Hold'), unitStatus('Booked'), unitStatus('Sold') });
    }

    /** Unit__c.Status__c's value for a label, read from the picklist (Utility), so a changed SAP code needs no deploy. */
    private static String unitStatus(String label) {
        return Utility.getPicklistValueByLabel(Unit__c.Status__c, label);
    }

    // ====================================================================================
    // SW 15 - REVOCATION, all or nothing
    // ====================================================================================
    /**
     * Revokes each booking's offer letter (a customer response): the booking is stamped cancelled
     * with its reason, and the Opportunity trigger releases the unit and the account in the same
     * save (afterOpportunityUpdate). If any part fails, all of it goes back with whatever started it.
     */
    public static void revoke(Map<Id, String> reasonByOpp) {
        if (reasonByOpp == null || reasonByOpp.isEmpty()) {
            return;
        }
        Datetime stamp = Datetime.now();
        List<Opportunity> opps = new List<Opportunity>();
        for (Opportunity opp : [
            SELECT Id, StageName FROM Opportunity WHERE Id IN :reasonByOpp.keySet() WITH SYSTEM_MODE
        ]) {
            if (opp.StageName == OpportunitySalesFlow.STAGE_CANCELLED) {
                continue;
            }
            Opportunity change = new Opportunity(Id = opp.Id);
            stampRevocation(change, reasonByOpp.get(opp.Id), stamp);
            opps.add(change);
        }
        if (!opps.isEmpty()) {
            Database.update(opps, AccessLevel.SYSTEM_MODE);
        }
    }

    private static void stampRevocation(Opportunity opp, String reason, Datetime stamp) {
        opp.StageName = OpportunitySalesFlow.STAGE_CANCELLED;
        opp.CloseDate = Date.today();
        opp.Revocation_Reason__c = reason;
        opp.Offer_Letter_Revoked_On__c = stamp;
        opp.Bank_Detail__c = null;
        opp.Cancellation_Reason__c = 'Offer letter revoked on ' + Date.today().format() + ': ' + reason + ' (SW 15).';
    }

    /** The unit back to Available, the escrow account dead, the leftover tasks closed, the advisor told. */
    private static void releaseRevoked(Map<Id, Opportunity> revoked) {
        if (revoked.isEmpty()) {
            return;
        }
        Set<Id> unitIds = new Set<Id>();
        for (Opportunity opp : revoked.values()) {
            unitIds.add(opp.Unit__c);
        }
        setUnitStatus(unitIds, unitStatus('Available'), new Set<String>{ unitStatus('Booked'), unitStatus('On Hold') });
        deactivateEscrow(revoked.keySet(), Datetime.now());

        // Nothing is left for anyone to do on a revoked booking, except Finance: a receipt already
        // recorded still has to be verified (and refunded).
        List<Task> leftover = [
            SELECT Id, Description, Subject FROM Task
            WHERE WhatId IN :revoked.keySet() AND Subject IN :OpportunitySalesFlow.LANE
              AND Subject NOT IN :OpportunitySalesFlow.FINANCE_CONFIRMATIONS AND Status != 'Completed'
            WITH SYSTEM_MODE
        ];
        OpportunitySalesFlow.closeBySystem(leftover, 'Closed automatically: the offer letter was revoked.');

        for (Opportunity opp : revoked.values()) {
            String body = 'The offer letter for ' + opp.Name + ' was revoked (' + opp.Revocation_Reason__c
                + '). The unit is available again and the collection account has been released.';
            Id advisor = advisorOf(opp);
            OpportunitySalesFlow.notify('Offer letter revoked', body, opp.Id, advisor);
            if (opp.OwnerId != advisor) {
                OpportunitySalesFlow.notify('Offer letter revoked', body, opp.Id, opp.OwnerId);
            }
        }
    }

    private static void deactivateEscrow(Set<Id> oppIds, Datetime stamp) {
        List<Escrow_Account__c> active = [
            SELECT Id FROM Escrow_Account__c
            WHERE Opportunity__c IN :oppIds AND Status__c = true WITH SYSTEM_MODE
        ];
        for (Escrow_Account__c e : active) {
            e.Status__c = false;
            e.Deactivated_On__c = stamp;
        }
        if (!active.isEmpty()) {
            Database.update(active, AccessLevel.SYSTEM_MODE);
        }
    }

    // ====================================================================================
    // SW 16 - FINANCE CONFIRMED THE RECEIPT
    // ====================================================================================
    /** Stamps the receipts as confirmed. Deposit receipts also email the customer from the org-wide address. */
    public static void receiptsConfirmed(Set<Id> receiptIds, Set<Id> depositReceiptIds) {
        if (receiptIds.isEmpty()) {
            return;
        }
        List<Receipt_Log__c> stamps = new List<Receipt_Log__c>();
        for (Id receiptId : receiptIds) {
            stamps.add(new Receipt_Log__c(Id = receiptId, Confirmed_By__c = UserInfo.getUserId(), Confirmed_On__c = Datetime.now()));
        }
        Database.update(stamps, AccessLevel.SYSTEM_MODE);
        sendPaymentConfirmation(depositReceiptIds);
    }

    /**
     * SW 16.3: the payment confirmation email to the customer, from the org-wide address, logged on the
     * booking. A receipt that cannot be emailed raises a resend task to CS (16.3a): completing it
     * tries again.
     */
    public static void sendPaymentConfirmation(Set<Id> receiptIds) {
        if (receiptIds == null || receiptIds.isEmpty()) {
            return;
        }
        List<Receipt_Log__c> receipts = [
            SELECT Id, Name, Amount__c, CurrencyIsoCode, Receipt_Date__c, Mode_of_Payment__c, Reference_Number__c,
                   Opportunity__c, Opportunity__r.Name, Opportunity__r.AccountId, Opportunity__r.Account.Name,
                   Opportunity__r.Account.Email__c,
                   Opportunity__r.Project__r.Name, Opportunity__r.Unit__r.Unit_Name_Code__c
            FROM Receipt_Log__c WHERE Id IN :receiptIds WITH SYSTEM_MODE
        ];
        Map<Id, Id> contactByOpp = customerContacts(receipts);
        Id fromAddress = csFromAddress();
        String noSender = null;
        if (fromAddress == null) {
            noSender = 'the org-wide email address "' + System.Label.Sales_CS_From_Address + '" (label Sales_CS_From_Address) '
                + 'is not set up or not verified, and customer emails are only sent from it';
            alertAdmin('Customer email sender missing', 'A payment confirmation email was not sent: ' + noSender
                + '. Set up the address, then CS can resend it from the task raised.',
                receipts.isEmpty() ? null : receipts[0].Opportunity__c);
        }

        List<Messaging.SingleEmailMessage> messages = new List<Messaging.SingleEmailMessage>();
        List<Receipt_Log__c> sent = new List<Receipt_Log__c>();
        List<Receipt_Log__c> failed = new List<Receipt_Log__c>();
        for (Receipt_Log__c r : receipts) {
            Id contactId = contactByOpp.get(r.Opportunity__c);
            String accountEmail = r.Opportunity__r.Account == null ? null : r.Opportunity__r.Account.Email__c;
            if (noSender != null || (contactId == null && String.isBlank(accountEmail))) {
                failed.add(r);
                continue;
            }
            Messaging.SingleEmailMessage m = new Messaging.SingleEmailMessage();
            if (contactId != null) {
                // Sent to the contact, so Salesforce logs the sent copy on the booking itself.
                m.setTargetObjectId(contactId);
                m.setWhatId(r.Opportunity__c);
                m.setSaveAsActivity(true);
            } else {
                m.setToAddresses(new List<String>{ accountEmail });
                m.setSaveAsActivity(false);
            }
            m.setOrgWideEmailAddressId(fromAddress);
            m.setSubject('Payment received - ' + r.Opportunity__r.Name);
            m.setPlainTextBody(confirmationBody(r));
            messages.add(m);
            sent.add(r);
        }
        List<EmailMessage> copies = new List<EmailMessage>();
        if (!messages.isEmpty()) {
            try {
                List<Messaging.SendEmailResult> results = Messaging.sendEmail(messages, false);
                for (Integer i = 0; i < results.size(); i++) {
                    if (!results[i].isSuccess()) {
                        failed.add(sent[i]);
                    } else if (contactByOpp.get(sent[i].Opportunity__c) == null) {
                        // Sent to an address only: the copy is logged on the booking by hand (SW 16.3a).
                        copies.add(new EmailMessage(
                            RelatedToId = sent[i].Opportunity__c, Subject = messages[i].getSubject(),
                            TextBody = messages[i].getPlainTextBody(), ToAddress = messages[i].getToAddresses()[0],
                            Status = '3', Incoming = false, MessageDate = Datetime.now()
                        ));
                    }
                }
            } catch (Exception e) {
                // Deliverability off, limits: every one of them is retried by CS.
                failed.addAll(sent);
            }
        }
        if (!copies.isEmpty()) {
            Database.insert(copies, false, AccessLevel.SYSTEM_MODE);
        }
        if (!failed.isEmpty()) {
            List<OpportunitySalesFlow.Raise> resend = new List<OpportunitySalesFlow.Raise>();
            for (Receipt_Log__c r : failed) {
                OpportunitySalesFlow.Raise raise = new OpportunitySalesFlow.Raise(r.Opportunity__c,
                    OpportunitySalesFlow.TASK_RESEND_EMAIL,
                    'The payment confirmation email for this receipt could not be sent'
                        + (noSender != null ? ': ' + noSender + '.' : contactByOpp.get(r.Opportunity__c) == null
                            && (r.Opportunity__r.Account == null || String.isBlank(r.Opportunity__r.Account.Email__c))
                            ? ': the customer has no email address on the booking or the account.' : '.')
                        + ' Check the customer\'s email address, then complete this task to send it again (SW 16.3a).');
                raise.receiptId = r.Id;
                resend.add(raise);
            }
            OpportunitySalesFlow.raise(resend);
        }
    }

    private static String confirmationBody(Receipt_Log__c r) {
        String unit = r.Opportunity__r.Unit__r == null ? null : r.Opportunity__r.Unit__r.Unit_Name_Code__c;
        String project = r.Opportunity__r.Project__r == null ? null : r.Opportunity__r.Project__r.Name;
        List<String> lines = new List<String>{
            'Dear ' + r.Opportunity__r.Account.Name + ',',
            '',
            'We confirm that we have received your payment of ' + (r.CurrencyIsoCode == null ? '' : r.CurrencyIsoCode + ' ')
                + OpportunitySalesFlow.money(r.Amount__c)
                + (r.Receipt_Date__c != null ? ' on ' + r.Receipt_Date__c.format() : '')
                + (String.isNotBlank(r.Mode_of_Payment__c) ? ' by ' + r.Mode_of_Payment__c : '')
                + (String.isNotBlank(r.Reference_Number__c) ? ' (reference ' + r.Reference_Number__c + ')' : '')
                + (unit != null ? ' towards unit ' + unit : '')
                + (project != null ? ' at ' + project : '') + '.',
            'Receipt number: ' + r.Name,
            '',
            'Thank you. Our Customer Service team will be in touch with the next steps.',
            '',
            'Customer Service',
            'John Keells Properties'
        };
        return String.join(lines, '\n');
    }

    /** The booking's primary contact role (else any), else a contact with an email on the account. */
    private static Map<Id, Id> customerContacts(List<Receipt_Log__c> receipts) {
        Set<Id> oppIds = new Set<Id>();
        Map<Id, Id> accountByOpp = new Map<Id, Id>();
        for (Receipt_Log__c r : receipts) {
            oppIds.add(r.Opportunity__c);
            if (r.Opportunity__r.AccountId != null) {
                accountByOpp.put(r.Opportunity__c, r.Opportunity__r.AccountId);
            }
        }
        return customerContacts(oppIds, accountByOpp);
    }

    /** As above, for bookings given with their accounts: the contact a customer email goes to. */
    public static Map<Id, Id> customerContacts(Set<Id> oppIds, Map<Id, Id> accountByOpp) {
        Map<Id, Id> result = new Map<Id, Id>();
        for (OpportunityContactRole role : [
            SELECT OpportunityId, ContactId FROM OpportunityContactRole
            WHERE OpportunityId IN :oppIds AND Contact.Email != null WITH SYSTEM_MODE
            ORDER BY IsPrimary DESC, CreatedDate ASC
        ]) {
            if (!result.containsKey(role.OpportunityId)) {
                result.put(role.OpportunityId, role.ContactId);
            }
        }
        Map<Id, Id> contactByAccount = new Map<Id, Id>();
        for (Contact c : [
            SELECT Id, AccountId FROM Contact
            WHERE AccountId IN :accountByOpp.values() AND Email != null WITH SYSTEM_MODE
            ORDER BY CreatedDate ASC
        ]) {
            if (!contactByAccount.containsKey(c.AccountId)) {
                contactByAccount.put(c.AccountId, c.Id);
            }
        }
        for (Id oppId : accountByOpp.keySet()) {
            if (!result.containsKey(oppId) && contactByAccount.containsKey(accountByOpp.get(oppId))) {
                result.put(oppId, contactByAccount.get(accountByOpp.get(oppId)));
            }
        }
        return result;
    }

    /**
     * The verified org-wide address every customer email goes from: the one whose display name or
     * address is in the Sales_CS_From_Address label ("JKP Support", as the Case emails use). Null
     * when there is none: then nothing is sent, rather than going out as the user.
     */
    public static Id csFromAddress() {
        String sender = System.Label.Sales_CS_From_Address;
        if (String.isBlank(sender)) {
            return null;
        }
        sender = sender.trim();
        List<OrgWideEmailAddress> found = [
            SELECT Id FROM OrgWideEmailAddress
            WHERE (DisplayName = :sender OR Address = :sender) AND IsVerified = true
            WITH SYSTEM_MODE ORDER BY CreatedDate ASC LIMIT 1
        ];
        return found.isEmpty() ? null : found[0].Id;
    }

    // ====================================================================================
    // SW 17 - SOLD
    // ====================================================================================
    /** The Sales Order is in SAP: the booked unit is Sold (only then is Collect Documents for SPA raised). */
    public static void markSold(Set<Id> oppIds) {
        Set<Id> unitIds = new Set<Id>();
        for (Opportunity opp : [SELECT Unit__c FROM Opportunity WHERE Id IN :oppIds AND Unit__c != null WITH SYSTEM_MODE]) {
            unitIds.add(opp.Unit__c);
        }
        setUnitStatus(unitIds, unitStatus('Sold'), null);
    }

    // ====================================================================================
    // Helpers
    // ====================================================================================
    /** Moves the units to the status, but only those now in one of the from statuses (null: any but that one). */
    private static void setUnitStatus(Set<Id> unitIds, String status, Set<String> fromStatuses) {
        unitIds.remove(null);
        if (unitIds.isEmpty()) {
            return;
        }
        List<Unit__c> changes = new List<Unit__c>();
        for (Unit__c u : [SELECT Id, Status__c FROM Unit__c WHERE Id IN :unitIds WITH SYSTEM_MODE]) {
            if (u.Status__c != status && (fromStatuses == null || fromStatuses.contains(u.Status__c))) {
                changes.add(new Unit__c(Id = u.Id, Status__c = status));
            }
        }
        if (!changes.isEmpty()) {
            Database.update(changes, AccessLevel.SYSTEM_MODE);
        }
    }

    private static Integer granted(Opportunity opp) {
        return opp.Number_Of_Extension__c == null ? 0 : opp.Number_Of_Extension__c.intValue();
    }

    private static Id advisorOf(Opportunity opp) {
        return opp.Sales_Member__c != null ? opp.Sales_Member__c : opp.OwnerId;
    }

    private static void alertAdmin(String title, String body, Id targetId) {
        Id admin = OpportunitySalesFlow.userForRoles(new List<String>{ 'Admin' });
        if (admin != null) {
            OpportunitySalesFlow.notify(title, body, targetId, admin);
        }
    }

    private static Opportunity loadOpp(Id oppId) {
        List<Opportunity> found = [
            SELECT Id, Name, StageName, CurrencyIsoCode, Project__c, Project__r.Name,
                   Project__r.Deposit_Collection_Threshold__c, Bank_Detail__c, Bank_Detail__r.Name,
                   Bank_Detail__r.Account_Number__c, Collection_Account_Type__c, Offer_Letter_Issued_Date__c,
                   Deposit_Due_Date__c, Number_Of_Extension__c, Unit__c, OwnerId, Sales_Member__c, Offer_Letter_Sent__c
            FROM Opportunity WHERE Id = :oppId WITH SYSTEM_MODE LIMIT 1
        ];
        if (found.isEmpty()) {
            throw new DepositException('The booking was not found.');
        }
        return found[0];
    }
}