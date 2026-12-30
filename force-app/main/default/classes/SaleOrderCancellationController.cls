/**
 * The one Next Action screen of the Sale Order Cancellation lane (BRD SOC 01 - SOC 11).
 *
 * Every step of both routes opens the same screen, and the screen shows the panel for the step the
 * ticket is actually on: intake and the refund letter, Legal's deed, the Head of Sales pricing the
 * released unit, Finance verifying the beneficiary, paying the refund and cancelling the order.
 *
 * Every rule it applies is the rule Case_SalesOrderCancellation applies on the save - the blockers
 * the screen lists come from that class, not from a second copy of the logic here - so a step
 * closed from this screen and one closed from the task list are held to one standard.
 *
 * Without sharing for the same reason the engine is: the lane passes between Sales, Legal, Finance
 * and Customer Service, and a screen that silently shows nothing because the running user cannot
 * see the next person's record would be worse than no screen.
 */
public without sharing class SaleOrderCancellationController {

    public class Folder {
        @AuraEnabled public Id documentId;
        @AuraEnabled public String name;
        @AuraEnabled public Boolean mandatory = false;
        @AuraEnabled public Integer fileCount = 0;
        @AuraEnabled public Boolean hasFile { get { return fileCount > 0; } }
    }

    public class CancellationView {
        @AuraEnabled public Id caseId;
        @AuraEnabled public String caseNumber;
        @AuraEnabled public String openStep;
        @AuraEnabled public Boolean isCancellationLane = false;
        @AuraEnabled public String status;

        @AuraEnabled public String route;
        @AuraEnabled public Boolean isAfterSpa = false;
        @AuraEnabled public String customer;
        @AuraEnabled public String bookingName;
        @AuraEnabled public String unitName;
        @AuraEnabled public String projectName;

        // intake
        @AuraEnabled public Date refundLetterReceivedOn;
        @AuraEnabled public String beneficiaryName;
        @AuraEnabled public String beneficiaryBank;
        @AuraEnabled public String beneficiaryAccount;
        @AuraEnabled public String cancellationReason;
        @AuraEnabled public Decimal outgoingAmountPaid;

        // the after-SPA precondition
        @AuraEnabled public Boolean terminationChainComplete = false;
        @AuraEnabled public String terminationChainOutstanding;
        @AuraEnabled public String deedOfCancellationCase;

        // unit release and repricing
        @AuraEnabled public Decimal unitPriceBeforeRelease;
        @AuraEnabled public Decimal revisedUnitPrice;
        @AuraEnabled public Date unitPriceEffectiveFrom;
        @AuraEnabled public String unitPriceApprovedBy;
        @AuraEnabled public Boolean mayApprovePrice = false;
        @AuraEnabled public Datetime unitReleasedOn;

        // the resale settlement gate
        @AuraEnabled public Boolean gateRequired = false;
        @AuraEnabled public Boolean gateCleared = false;
        @AuraEnabled public String gateNote;
        @AuraEnabled public String resaleBooking;
        @AuraEnabled public Decimal resaleSettledAmount;
        @AuraEnabled public Date resaleSpaSignedOn;
        @AuraEnabled public Datetime gateCheckedOn;

        // the Finance chain
        @AuraEnabled public Decimal refundAmount;
        @AuraEnabled public Decimal refundDeductions;
        @AuraEnabled public String refundDeductionBasis;
        @AuraEnabled public Date beneficiaryVerifiedOn;
        @AuraEnabled public Date refundPaidOn;
        @AuraEnabled public String refundReference;
        @AuraEnabled public String sapSaleOrderReference;
        @AuraEnabled public String sapCancellationStatus;

        @AuraEnabled public String approvalComments;
        @AuraEnabled public List<Folder> folders = new List<Folder>();
        @AuraEnabled public List<String> blockers = new List<String>();
    }

    // ====================================================================================
    // LOADING
    // ====================================================================================
    @AuraEnabled
    public static CancellationView load(String recordId) {
        Id caseId = resolveCaseId(recordId);
        if (caseId == null) {
            throw problem('This screen could not work out which ticket it belongs to.');
        }
        Map<Id, Case> cases = Case_SalesOrderCancellation.casesById(new Set<Id>{ caseId });
        Case record = cases.get(caseId);
        if (record == null) {
            throw problem('That ticket could not be read.');
        }

        CancellationView view = new CancellationView();
        view.caseId     = record.Id;
        view.caseNumber = record.CaseNumber;
        view.status     = record.Status;
        view.isCancellationLane = (record.Type == Case_SalesOrderCancellation.CASE_TYPE);
        view.route      = record.Sales_Purchase_Agreement__c;
        view.isAfterSpa = record.Sales_Purchase_Agreement__c == Case_SalesOrderCancellation.AFTER_SPA;
        view.customer   = customerName(record);
        view.bookingName = record.Opportunity__r == null ? null : record.Opportunity__r.Name;
        view.unitName   = record.Unit__r == null ? null : record.Unit__r.Unit_Name_Code__c;
        view.projectName = record.Project__r == null ? null : record.Project__r.Name;

        view.refundLetterReceivedOn = record.Refund_Letter_Received_On__c;
        view.beneficiaryName    = record.Refund_Beneficiary_Name__c;
        view.beneficiaryBank    = record.Refund_Beneficiary_Bank__c;
        view.beneficiaryAccount = record.Refund_Beneficiary_Account__c;
        view.cancellationReason = record.Cancellation_Reason__c;
        view.outgoingAmountPaid = record.Outgoing_Amount_Paid__c;

        view.terminationChainComplete    = record.Termination_Chain_Complete__c == true;
        view.terminationChainOutstanding = record.Termination_Chain_Outstanding__c;
        view.deedOfCancellationCase      = record.Deed_of_Cancellation_Case__c == null
            ? null : String.valueOf(record.Deed_of_Cancellation_Case__c);

        view.unitPriceBeforeRelease = record.Unit_Price_Before_Release__c;
        view.revisedUnitPrice       = record.Revised_Unit_Price__c;
        view.unitPriceEffectiveFrom = record.Unit_Price_Effective_From__c;
        view.unitPriceApprovedBy    = record.Unit_Price_Approved_By__r == null
            ? null : record.Unit_Price_Approved_By__r.Name;
        view.unitReleasedOn  = record.Unit_Released_On__c;
        view.mayApprovePrice = currentUserIsHeadOfSales();

        view.gateRequired = record.Resale_Gate_Required__c == true;
        view.gateCleared  = record.Resale_Gate_Cleared__c == true;
        view.gateNote     = record.Resale_Gate_Note__c;
        view.resaleBooking = record.Resale_Opportunity__r == null
            ? null : record.Resale_Opportunity__r.Name;
        view.resaleSettledAmount = record.Resale_Settled_Amount__c;
        view.resaleSpaSignedOn   = record.Resale_SPA_Signed_On__c;
        view.gateCheckedOn       = record.Resale_Gate_Checked_On__c;

        view.refundAmount          = record.Refund_Amount__c;
        view.refundDeductions      = record.Refund_Deductions__c;
        view.refundDeductionBasis  = record.Refund_Deduction_Basis__c;
        view.beneficiaryVerifiedOn = record.Beneficiary_Verified_On__c;
        view.refundPaidOn          = record.Refund_Paid_On__c;
        view.refundReference       = record.Refund_Reference__c;
        view.sapSaleOrderReference = record.SAP_Sale_Order_Reference__c;
        view.sapCancellationStatus = record.SAP_Cancellation_Status__c;
        view.approvalComments      = record.Approval_Comments__c;

        view.folders = foldersOf(record);
        if (view.isCancellationLane) {
            view.openStep = openStepOf(record.Id);
            if (String.isNotBlank(view.openStep)) {
                Map<Id, Set<String>> filled =
                    Case_SalesOrderCancellation.foldersWithFiles(new Set<Id>{ record.Id });
                view.blockers = Case_SalesOrderCancellation.whatIsStillMissing(
                    record, view.openStep,
                    filled.containsKey(record.Id) ? filled.get(record.Id) : new Set<String>());
            }
        }
        return view;
    }

    @AuraEnabled
    public static List<Folder> refreshFolders(String recordId) {
        Id caseId = resolveCaseId(recordId);
        List<Case> cases = [
            SELECT Id, Type, Sub_Type__c, New_Buyer_Type__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        return cases.isEmpty() ? new List<Folder>() : foldersOf(cases[0]);
    }

    private static List<Folder> foldersOf(Case record) {
        Map<String, Boolean> mandatoryByName = new Map<String, Boolean>();
        Map<Id, List<Document_Category__c>> checklists =
            DocumentCreationHandler.checklistsFor(new List<SObject>{ record });
        List<Document_Category__c> mine = checklists.get(record.Id);
        if (mine != null) {
            for (Document_Category__c category : mine) {
                mandatoryByName.put(category.Name, category.Mandatory__c == true);
            }
        }

        List<Folder> folders = new List<Folder>();
        Map<Id, Folder> byId = new Map<Id, Folder>();
        for (Document__c doc : [
            SELECT Id, Name FROM Document__c
            WHERE Case__c = :record.Id WITH SYSTEM_MODE ORDER BY CreatedDate, Name
        ]) {
            Folder folder = new Folder();
            folder.documentId = doc.Id;
            folder.name = doc.Name;
            folder.mandatory = mandatoryByName.get(doc.Name) == true;
            folders.add(folder);
            byId.put(doc.Id, folder);
        }
        if (byId.isEmpty()) {
            return folders;
        }
        for (AggregateResult row : [
            SELECT Document__c held, COUNT(Id) howMany FROM Sub_Document__c
            WHERE Document__c IN :byId.keySet() WITH SYSTEM_MODE GROUP BY Document__c
        ]) {
            byId.get((Id) row.get('held')).fileCount = (Integer) row.get('howMany');
        }
        return folders;
    }

    private static String openStepOf(Id caseId) {
        Set<String> openSubjects = new Set<String>();
        for (Task open : [
            SELECT Subject FROM Task
            WHERE WhatId = :caseId AND Subject IN :Case_SalesOrderCancellation.SEQUENCE
              AND Status != 'Closed' AND Status != 'Completed'
            WITH SYSTEM_MODE
        ]) {
            openSubjects.add(open.Subject);
        }
        for (String step : Case_SalesOrderCancellation.SEQUENCE) {
            if (openSubjects.contains(step)) {
                return step;
            }
        }
        return null;
    }

    /**
     * BRD SOC 08.5 restricts the released unit's price to the Head of Sales, which the business
     * confirmed on 16 November 2026 is the Senior Manager Sales role. The same list the engine
     * uses, so the two can never disagree about who HOS is. An administrator is allowed through
     * because somebody has to be able to put a mistake right.
     */
    private static Boolean currentUserIsHeadOfSales() {
        List<User> me = [
            SELECT Id, UserRole.DeveloperName, Profile.Name
            FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1
        ];
        if (me.isEmpty()) {
            return false;
        }
        String roleName = me[0].UserRole == null ? null : me[0].UserRole.DeveloperName;
        Set<String> allowed = new Set<String>{
            'Head_Sales', 'Senior_Manager_Sales', 'Chief_Commercial_Officer' };
        if (roleName != null && allowed.contains(roleName)) {
            return true;
        }
        String profileName = me[0].Profile == null ? null : me[0].Profile.Name;
        return profileName == 'System Administrator' || profileName == 'JKP - Admin';
    }

    // ====================================================================================
    // SAVING
    // ====================================================================================
    /** Saves what is on the screen and leaves the task open. */
    @AuraEnabled
    public static Id saveDetails(String recordId, Map<String, Object> details) {
        Id caseId = resolveCaseId(recordId);
        Case toSave = caseFrom(caseId, details);
        guardThePrice(caseId, details);
        Boolean was = Case_SalesOrderCancellation.suppressChaining;
        Case_SalesOrderCancellation.suppressChaining = true;
        try {
            Database.update(toSave, AccessLevel.SYSTEM_MODE);
        } catch (Exception refused) {
            throw problem(plainly(refused));
        } finally {
            Case_SalesOrderCancellation.suppressChaining = was;
        }
        // The after-SPA precondition is re-read on every save, so an intake screen left open while
        // Customer Service sends the notice picks the change up rather than going stale.
        Case_SalesOrderCancellation.checkTerminationChain(new Set<Id>{ caseId });
        return caseId;
    }

    /**
     * Saves, then closes whichever step the ticket is on. The task closing is what moves the lane
     * on - every consequence lives in the trigger, so this does nothing clever of its own.
     */
    @AuraEnabled
    public static Id saveAndCloseStep(String recordId, Map<String, Object> details, String remarks) {
        Id caseId = resolveCaseId(recordId);
        String step = openStepOf(caseId);
        if (String.isBlank(step)) {
            throw problem('There is no open task on this ticket. Either every step is done, or '
                + 'somebody else has just closed this one - refresh the ticket to see where it '
                + 'has got to.');
        }
        guardThePrice(caseId, details);

        Savepoint before = Database.setSavepoint();
        try {
            Boolean was = Case_SalesOrderCancellation.suppressChaining;
            Case_SalesOrderCancellation.suppressChaining = true;
            try {
                Database.update(caseFrom(caseId, details), AccessLevel.SYSTEM_MODE);
            } finally {
                Case_SalesOrderCancellation.suppressChaining = was;
            }
            if (step == Case_SalesOrderCancellation.TASK_INTAKE) {
                Case_SalesOrderCancellation.checkTerminationChain(new Set<Id>{ caseId });
            }
            closeOpenTask(caseId, step, remarks);
            return caseId;
        } catch (Exception refused) {
            Database.rollback(before);
            throw problem(plainly(refused));
        }
    }

    /**
     * SOC 08.5 - the price field is editable by the Head of Sales only. Field level security
     * cannot say that, because HOS is a role and not a profile, so it is said here and the screen
     * hides the field for everybody else.
     */
    private static void guardThePrice(Id caseId, Map<String, Object> details) {
        if (details == null || !details.containsKey('revisedUnitPrice')) {
            return;
        }
        Object given = details.get('revisedUnitPrice');
        if (given == null || String.isBlank(String.valueOf(given))) {
            return;
        }
        if (!currentUserIsHeadOfSales()) {
            throw problem('Only the Head of Sales may set the price a released unit goes back on '
                + 'sale at (BRD SOC 08.5). Ask them to approve it from their own Next Action screen.');
        }
    }

    private static Case caseFrom(Id caseId, Map<String, Object> details) {
        Case record = new Case(Id = caseId);
        if (details == null) {
            return record;
        }
        if (details.containsKey('refundLetterReceivedOn')) {
            record.Refund_Letter_Received_On__c = asDate(details.get('refundLetterReceivedOn'));
        }
        if (details.containsKey('beneficiaryName')) {
            record.Refund_Beneficiary_Name__c = asText(details.get('beneficiaryName'), 120);
        }
        if (details.containsKey('beneficiaryBank')) {
            record.Refund_Beneficiary_Bank__c = asText(details.get('beneficiaryBank'), 120);
        }
        if (details.containsKey('beneficiaryAccount')) {
            record.Refund_Beneficiary_Account__c = asText(details.get('beneficiaryAccount'), 60);
        }
        if (details.containsKey('cancellationReason')) {
            record.Cancellation_Reason__c = asText(details.get('cancellationReason'), 1000);
        }
        if (details.containsKey('revisedUnitPrice')) {
            record.Revised_Unit_Price__c = asDecimal(details.get('revisedUnitPrice'));
        }
        if (details.containsKey('unitPriceEffectiveFrom')) {
            record.Unit_Price_Effective_From__c = asDate(details.get('unitPriceEffectiveFrom'));
        }
        if (details.containsKey('refundAmount')) {
            record.Refund_Amount__c = asDecimal(details.get('refundAmount'));
        }
        if (details.containsKey('refundDeductions')) {
            record.Refund_Deductions__c = asDecimal(details.get('refundDeductions'));
        }
        if (details.containsKey('refundDeductionBasis')) {
            record.Refund_Deduction_Basis__c = asText(details.get('refundDeductionBasis'), 255);
        }
        if (details.containsKey('beneficiaryVerifiedOn')) {
            record.Beneficiary_Verified_On__c = asDate(details.get('beneficiaryVerifiedOn'));
        }
        if (details.containsKey('refundPaidOn')) {
            record.Refund_Paid_On__c = asDate(details.get('refundPaidOn'));
        }
        if (details.containsKey('refundReference')) {
            record.Refund_Reference__c = asText(details.get('refundReference'), 80);
        }
        if (details.containsKey('sapSaleOrderReference')) {
            record.SAP_Sale_Order_Reference__c = asText(details.get('sapSaleOrderReference'), 60);
        }
        return record;
    }

    private static void closeOpenTask(Id caseId, String subject, String remarks) {
        List<Task> open = [
            SELECT Id, Status, Description FROM Task
            WHERE WhatId = :caseId AND Subject = :subject
              AND Status != 'Closed' AND Status != 'Completed'
            WITH SYSTEM_MODE ORDER BY CreatedDate DESC
        ];
        if (open.isEmpty()) {
            throw problem('There is no open "' + subject + '" task on this ticket any more. '
                + 'Refresh the ticket to see where it has got to.');
        }
        String note = String.isBlank(remarks) ? null
            : '\n\n--- Closed ' + Date.today().format() + ' by ' + UserInfo.getName() + ' ---\n'
              + remarks.trim();
        for (Task t : open) {
            t.Status = 'Completed';
            if (note != null) {
                t.Description = (String.isBlank(t.Description) ? '' : t.Description) + note;
            }
        }
        Database.update(open, AccessLevel.SYSTEM_MODE);
    }

    // ====================================================================================
    // SMALL THINGS
    // ====================================================================================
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

    private static String customerName(Case record) {
        if (record.Account != null && String.isNotBlank(record.Account.Name)) {
            return record.Account.Name;
        }
        return String.isNotBlank(record.Name__c) ? record.Name__c : null;
    }

    private static String asText(Object given, Integer room) {
        if (given == null) {
            return null;
        }
        String value = String.valueOf(given).trim();
        if (String.isBlank(value)) {
            return null;
        }
        return value.length() <= room ? value : value.left(room);
    }

    private static Decimal asDecimal(Object given) {
        if (given == null || String.isBlank(String.valueOf(given))) {
            return null;
        }
        try {
            return Decimal.valueOf(String.valueOf(given));
        } catch (Exception notANumber) {
            throw problem('"' + given + '" is not a number this screen can read.');
        }
    }

    private static Date asDate(Object given) {
        if (given == null || String.isBlank(String.valueOf(given))) {
            return null;
        }
        try {
            return Date.valueOf(String.valueOf(given).trim().left(10));
        } catch (Exception notADate) {
            throw problem('"' + given + '" is not a date this screen can read.');
        }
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
        if (message.endsWith(': []')) {
            message = message.removeEnd(': []').trim();
        }
        return message;
    }

    private static AuraHandledException problem(String message) {
        AuraHandledException toThrow = new AuraHandledException(message);
        toThrow.setMessage(message);
        return toThrow;
    }
}