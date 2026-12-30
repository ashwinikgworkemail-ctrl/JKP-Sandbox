/**
 * The discount on a cost sheet (BRD SW 03 - SW 05). A cost sheet carries at most ONE discount, and the advisor picks its type:
 *
 *   Special  - a project Special Discount the Financial Controller has approved, active today and tagged to the
 *              unit (Special_Discount__c + Special_Discount_Unit__c). It was approved up front, so the cost sheet
 *              needs no approval of its own.
 *   On Spot  - a discount the advisor enters, also when the unit has a Special Discount. It is approved level by level
 *              through the project's active, approved Discount Master: the slab the amount falls into decides how
 *              many levels it needs (slab 1 = level 1 only, slab 3 = levels 1, 2 and 3) and each slab's role names
 *              the approver at that level (Project_Roles__c). Level 2 hears of it only after level 1 approves.
 *              Saving the cost sheet submits it once to the standard approval process On_Spot_Discount_Approval, which
 *              has a step per level, so Approval History shows every level.
 *
 * Outcomes (SW 05): L1 rejection ends the request. L2 / L3 cannot reject without entering the discount they do
 * approve (the counter-amount); it replaces the discount, the sheet is re-priced and the amount re-enters the
 * check: if the levels already through cover it, the sheet is approved, otherwise it goes on to the next level.
 * The advisor hears of every outcome. Only Not Required / Approved sheets go on the cost sheet document and can be
 * finalised (Discount_Approval_Status__c).
 */
public without sharing class CostSheetDiscount {

    public static final String TYPE_SPECIAL = 'Special';
    public static final String TYPE_ON_SPOT = 'On Spot';

    public static final String STATUS_NOT_REQUIRED = 'Not Required';
    public static final String STATUS_PENDING = 'Pending';
    public static final String STATUS_APPROVED = 'Approved';
    public static final String STATUS_REJECTED = 'Rejected';

    public static final String SPECIAL_APPROVED = 'Approved';
    public static final String SLASH_PRICE = 'Slash price';
    public static final String MASTER_APPROVED = 'Approved';

    // The standard approval process: step N runs while Approval_Level__c is N, goes to Next_Approver__c and writes the
    // status field of its level.
    @TestVisible
    private static final String APPROVAL_PROCESS = 'On_Spot_Discount_Approval';
    @TestVisible
    private static final List<String> LEVEL_STATUS_FIELDS = new List<String>{
        'Senior_Manager_Sales_Approval_Status__c', 'Chief_Commercial_Approval_Status__c', 'Sector_Head_GMC_Approval_Status__c'
    };
    private static final String LEVEL_PENDING = 'Pending';
    private static final String LEVEL_APPROVED = 'Approved';
    private static final String LEVEL_REJECTED = 'Rejected';

    /** An aged request reminds its approver once it has waited this many days, then daily (D-35; bands OP-16). */
    public static final Integer REMINDER_AFTER_DAYS = 2;

    public class DiscountException extends Exception {}

    /** One Discount Master slab, as routed. */
    public class Slab {
        public Decimal minimum;
        public Decimal maximum;
        public String role;
        public Slab(Decimal minimum, Decimal maximum, String role) {
            this.minimum = minimum;
            this.maximum = maximum;
            this.role = role;
        }
    }

    // L2 / L3 counter-amounts given through decide(), read by the trigger the rejection fires
    @TestVisible
    private static Map<Id, Decimal> counterOffers = new Map<Id, Decimal>();

    // ---------------------------------------------------------------- which discount applies

    /** The approved Special Discount active on this date for the unit; null when there is none. */
    public static Special_Discount__c specialFor(Id unitId, Date onDate) {
        if (unitId == null) {
            return null;
        }
        Date day = onDate == null ? Date.today() : onDate;
        for (Special_Discount_Unit__c tagged : [
            SELECT Special_Discount__c FROM Special_Discount_Unit__c
            WHERE Unit__c = :unitId
              AND Special_Discount__r.Status__c = :SPECIAL_APPROVED
              AND Special_Discount__r.Start_Date__c <= :day
              AND Special_Discount__r.End_Date__c >= :day
            ORDER BY Special_Discount__r.Approved_Date__c DESC NULLS LAST, Special_Discount__r.CreatedDate DESC
            LIMIT 1
        ]) {
            return [
                SELECT Id, Name, Special_Discount_Name__c, Discount_Type__c, Discount_Percentage__c, Slash_Price__c,
                       Is_Active__c, Start_Date__c, End_Date__c, Project__c, CurrencyIsoCode, Status__c
                FROM Special_Discount__c WHERE Id = :tagged.Special_Discount__c
            ];
        }
        return null;
    }

    /**
     * The amount a Special Discount takes off the unit's price: a percentage of it, or
     * the Slash Price amount, never more than the price itself.
     */
    public static Decimal specialAmount(Special_Discount__c special, Decimal unitNet, String bookingCurrency) {
        if (special == null || unitNet == null || unitNet <= 0) {
            return 0;
        }
        Decimal amount;
        if (special.Discount_Type__c == SLASH_PRICE) {
            if (String.isNotBlank(bookingCurrency) && String.isNotBlank(special.CurrencyIsoCode)
                    && special.CurrencyIsoCode != bookingCurrency) {
                throw new DiscountException('Special Discount ' + nameOf(special) + ' is in ' + special.CurrencyIsoCode
                    + ' and this booking is in ' + bookingCurrency + '.');
            }
            amount = special.Slash_Price__c == null ? 0 : special.Slash_Price__c;
        } else {
            Decimal pct = special.Discount_Percentage__c == null ? 0 : special.Discount_Percentage__c;
            amount = unitNet * pct / 100;
        }
        return Math.min(amount, unitNet).setScale(2, RoundingMode.HALF_UP);
    }

    /** Whether the project has an approved, active Discount Master in force today for On Spot discounts. */
    public static Boolean onSpotAvailable(Id projectId) {
        return projectId != null && !mastersInForce(projectId, 1).isEmpty();
    }

    /** The project's approved, active Discount Masters whose Start/End Dates include today (blank = open-ended). */
    private static List<Discount_Master__c> mastersInForce(Id projectId, Integer max) {
        Date today = Date.today();
        return [
            SELECT Id FROM Discount_Master__c
            WHERE Project__c = :projectId AND Active__c = true AND Status__c = :MASTER_APPROVED
              AND (Start_Date__c = null OR Start_Date__c <= :today)
              AND (End_Date__c = null OR End_Date__c >= :today)
            ORDER BY Start_Date__c DESC NULLS LAST
            LIMIT :max
        ];
    }

    /** The slabs of the project's active, approved Discount Master in force today, lowest first. */
    public static List<Slab> activeSlabs(Id projectId) {
        List<Discount_Master__c> masters = mastersInForce(projectId, 2);
        if (masters.isEmpty()) {
            throw new DiscountException('This project has no approved, active Discount Master in force today, so no On Spot discount can be given.');
        }
        if (masters.size() > 1) {
            throw new DiscountException('This project has more than one active Discount Master. Ask the admin to keep one.');
        }
        List<Slab> slabs = new List<Slab>();
        for (Discount_LineItem__c item : [
            SELECT Minimum__c, Maximum__c, Roles__c FROM Discount_LineItem__c
            WHERE Discount_Master__c = :masters[0].Id ORDER BY Minimum__c ASC NULLS LAST
        ]) {
            slabs.add(new Slab(item.Minimum__c, item.Maximum__c, item.Roles__c));
        }
        if (slabs.isEmpty()) {
            throw new DiscountException('The project\'s Discount Master has no slabs.');
        }
        return slabs;
    }

    /** How many levels this amount needs: the position of the slab it falls into. */
    public static Integer levelsFor(List<Slab> slabs, Decimal amount) {
        for (Integer i = 0; i < slabs.size(); i++) {
            Slab s = slabs[i];
            if (s.minimum != null && s.maximum != null && amount >= s.minimum && amount <= s.maximum) {
                return i + 1;
            }
        }
        throw new DiscountException('No Discount Master slab covers a discount of ' + amount.format() + '.');
    }

    /**
     * Whether the sheet's price may go to the customer and be finalised: no discount, an approved Special
     * Discount, or an On Spot discount approved by every level. Sheets made before Discount Approval Status
     * existed are judged from their level statuses. Needs Discount_Approval_Status__c, Discount_Amount__c and
     * the three level status fields.
     */
    public static Boolean isApproved(Cost_Sheet__c cs) {
        if (cs.Discount_Approval_Status__c != null) {
            return cs.Discount_Approval_Status__c == STATUS_NOT_REQUIRED || cs.Discount_Approval_Status__c == STATUS_APPROVED;
        }
        // Sheets from before the discount status: a level still pending or rejected says no, whatever the amount
        Boolean anyApproved = false;
        for (String field : LEVEL_STATUS_FIELDS) {
            Object status = cs.get(field);
            if (status == LEVEL_PENDING || status == LEVEL_REJECTED) {
                return false;
            }
            anyApproved = anyApproved || status == LEVEL_APPROVED;
        }
        return anyApproved || nz(cs.Discount_Amount__c) <= 0;
    }

    /** Why a sheet cannot go to the customer or be finalised; null when it can. */
    public static String notApprovedReason(Cost_Sheet__c cs) {
        if (isApproved(cs)) {
            return null;
        }
        return cs.Discount_Approval_Status__c == STATUS_REJECTED || cs.Senior_Manager_Sales_Approval_Status__c == LEVEL_REJECTED
            ? 'Its discount was rejected.' : 'Its discount is still awaiting approval.';
    }

    // ---------------------------------------------------------------- starting the approval

    /**
     * Run once the cost sheet is saved: Special and no-discount sheets need nothing more; an On Spot discount
     * goes to its first level. True when an approval was started.
     */
    public static Boolean start(Id costSheetId) {
        Cost_Sheet__c cs = load(costSheetId);
        Decimal amount = nz(cs.Discount_Amount__c);
        if (cs.Discount_Type__c != TYPE_ON_SPOT || amount <= 0) {
            cs.Discount_Approval_Status__c = cs.Discount_Type__c == TYPE_SPECIAL && amount > 0 ? STATUS_APPROVED : STATUS_NOT_REQUIRED;
            update cs;
            return false;
        }
        List<Slab> route = activeSlabs(cs.Opportunity__r.Project__c);
        Integer levels = levelsFor(route, amount);
        if (levels > LEVEL_STATUS_FIELDS.size()) {
            throw new DiscountException('Discount approval goes up to ' + LEVEL_STATUS_FIELDS.size() + ' levels; this discount needs ' + levels + '.');
        }
        // Each level's approver must exist before anything is submitted, so a request never stalls half-way
        Map<String, Id> holders = roleHolders(new Set<Id>{ cs.Opportunity__r.Project__c }).get(cs.Opportunity__r.Project__c);
        for (Integer level = 1; level <= levels; level++) {
            approverFor(holders, route[level - 1].role);
        }
        cs.Approval_Route__c = JSON.serialize(route);
        cs.Required_Approval_Levels__c = levels;
        cs.Requested_Discount_Amount__c = amount;
        cs.Highest_Approver__c = route[levels - 1].role;
        submitFrom(cs, route, 1);
        return true;
    }

    /** Submits the sheet to its approval process at this level; the process takes it through the levels after it. */
    private static void submitFrom(Cost_Sheet__c cs, List<Slab> route, Integer level) {
        Id projectId = cs.Opportunity__r.Project__c;
        placeAt(cs, level, approverFor(roleHolders(new Set<Id>{ projectId }).get(projectId), route[level - 1].role));
        cs.Discount_Approval_Status__c = STATUS_PENDING;
        update cs;

        List<String> levels = new List<String>();
        for (Integer i = level; i <= (Integer) cs.Required_Approval_Levels__c; i++) {
            levels.add('level ' + i + ' ' + route[i - 1].role);
        }
        Approval.ProcessSubmitRequest request = new Approval.ProcessSubmitRequest();
        request.setObjectId(cs.Id);
        request.setProcessDefinitionNameOrId(APPROVAL_PROCESS);
        // Always in the owner's name: a counter-amount is sent on while the approver who entered it is the running user
        request.setSubmitterId(cs.OwnerId);
        request.setComments('Discount ' + money(cs.Discount_Amount__c) + ' - ' + String.join(levels, ', '));
        Approval.ProcessResult result = Approval.process(request);
        if (!result.isSuccess()) {
            List<String> errors = new List<String>();
            for (Database.Error e : result.getErrors()) {
                errors.add(e.getMessage());
            }
            throw new DiscountException('Level ' + level + ' approval could not be submitted: ' + String.join(errors, ' '));
        }
    }

    /** Where the request stands. The approval process reads the level and the approver to open the right step. */
    private static void placeAt(Cost_Sheet__c cs, Integer level, Id approver) {
        cs.Approval_Level__c = level;
        cs.Next_Approver__c = approver;
        cs.Approval_Pending_Since__c = System.now();
        cs.put(LEVEL_STATUS_FIELDS[level - 1], LEVEL_PENDING);
    }

    /** Per project, the active user holding each role (Project_Roles__c); role names in lower case. */
    private static Map<Id, Map<String, Id>> roleHolders(Set<Id> projectIds) {
        Map<Id, Map<String, Id>> holders = new Map<Id, Map<String, Id>>();
        for (Project_Roles__c pr : [
            SELECT Project__c, Roles__c, User__c FROM Project_Roles__c
            WHERE Project__c IN :projectIds AND Roles__c != null AND User__c != null AND User__r.IsActive = true
        ]) {
            if (!holders.containsKey(pr.Project__c)) {
                holders.put(pr.Project__c, new Map<String, Id>());
            }
            String role = pr.Roles__c.trim().toLowerCase();
            if (!holders.get(pr.Project__c).containsKey(role)) {
                holders.get(pr.Project__c).put(role, pr.User__c);
            }
        }
        return holders;
    }

    private static Id approverFor(Map<String, Id> holders, String role) {
        if (String.isBlank(role)) {
            throw new DiscountException('A Discount Master slab has no approver role.');
        }
        Id approver = holders == null ? null : holders.get(role.trim().toLowerCase());
        if (approver == null) {
            throw new DiscountException('No user holds the project role "' + role + '" on this project, so the discount cannot be routed.');
        }
        return approver;
    }

    // ---------------------------------------------------------------- approver decisions

    /** The approver's panel on the cost sheet: whether the running user holds its pending approval, and at which level. */
    public class Decision {
        @AuraEnabled public Boolean canDecide = false;
        @AuraEnabled public Integer level;
        @AuraEnabled public Integer requiredLevels;
        @AuraEnabled public Boolean counterRequiredOnReject = false;
        @AuraEnabled public Decimal discountAmount;
        @AuraEnabled public Decimal requestedAmount;
        @AuraEnabled public String status;
        @AuraEnabled public String discountType;
        @AuraEnabled public String currencyCode;
    }

    public static Decision decisionFor(Id costSheetId) {
        Cost_Sheet__c cs = load(costSheetId);
        Decision d = new Decision();
        d.status = cs.Discount_Approval_Status__c;
        d.discountType = cs.Discount_Type__c;
        d.discountAmount = cs.Discount_Amount__c;
        d.requestedAmount = cs.Requested_Discount_Amount__c;
        d.currencyCode = cs.CurrencyIsoCode;
        d.level = cs.Approval_Level__c == null ? null : (Integer) cs.Approval_Level__c;
        d.requiredLevels = cs.Required_Approval_Levels__c == null ? null : (Integer) cs.Required_Approval_Levels__c;
        d.counterRequiredOnReject = d.level != null && d.level >= 2;
        d.canDecide = workItemFor(cs.Id) != null;
        return d;
    }

    /**
     * Approve or reject the level the running user holds. Rejecting at L2 / L3 needs the discount they do
     * approve (less than the one asked for); it goes back into the check instead of ending the request.
     */
    public static void decide(Id costSheetId, Boolean approve, Decimal counterAmount, String comments) {
        Cost_Sheet__c cs = load(costSheetId);
        ProcessInstanceWorkitem item = workItemFor(cs.Id);
        if (item == null) {
            throw new DiscountException('You do not hold a pending discount approval on this cost sheet.');
        }
        Integer level = cs.Approval_Level__c == null ? 1 : (Integer) cs.Approval_Level__c;
        if (!approve && level >= 2) {
            validateCounter(cs, counterAmount);
            counterOffers.put(cs.Id, counterAmount.setScale(2, RoundingMode.HALF_UP));
        }
        Approval.ProcessWorkitemRequest request = new Approval.ProcessWorkitemRequest();
        request.setWorkitemId(item.Id);
        request.setAction(approve ? 'Approve' : 'Reject');
        String note = String.isBlank(comments) ? '' : comments.trim();
        if (!approve && level >= 2) {
            note = ('Approved discount instead: ' + money(counterAmount) + '. ' + note).trim();
        }
        request.setComments(note.left(4000));
        Approval.ProcessResult result = Approval.process(request);
        if (!result.isSuccess()) {
            List<String> errors = new List<String>();
            for (Database.Error e : result.getErrors()) {
                errors.add(e.getMessage());
            }
            throw new DiscountException(String.join(errors, ' '));
        }
    }

    private static void validateCounter(Cost_Sheet__c cs, Decimal counterAmount) {
        if (counterAmount == null) {
            throw new DiscountException('Enter the discount you approve. At level 2 and 3 a rejection must carry the approved amount.');
        }
        if (counterAmount < 0 || counterAmount >= nz(cs.Discount_Amount__c)) {
            throw new DiscountException('The approved discount must be at least 0 and less than the ' + money(cs.Discount_Amount__c)
                + ' asked for.');
        }
    }

    private static ProcessInstanceWorkitem workItemFor(Id costSheetId) {
        Id me = UserInfo.getUserId();
        for (ProcessInstanceWorkitem item : [
            SELECT Id, ActorId FROM ProcessInstanceWorkitem
            WHERE ProcessInstance.TargetObjectId = :costSheetId AND ProcessInstance.Status = 'Pending'
        ]) {
            if (item.ActorId == me) {
                return item;
            }
        }
        return null;
    }

    // ---------------------------------------------------------------- trigger

    /**
     * Before update: a level's status moving to Approved or Rejected (the approval process's field update). An approval
     * that needs more levels moves the sheet on, so the process opens its next step for the next approver.
     * L2 / L3 rejection without a counter-amount is refused here, so the standard Reject cannot bypass it.
     */
    public static void beforeUpdate(List<Cost_Sheet__c> records, Map<Id, Cost_Sheet__c> oldMap) {
        Map<Id, Integer> nextLevel = new Map<Id, Integer>();
        for (Cost_Sheet__c cs : records) {
            Cost_Sheet__c old = oldMap.get(cs.Id);
            for (Integer i = 0; i < LEVEL_STATUS_FIELDS.size(); i++) {
                String field = LEVEL_STATUS_FIELDS[i];
                Object now = cs.get(field);
                if (now == old.get(field)) {
                    continue;
                }
                Integer level = i + 1;
                Integer required = cs.Required_Approval_Levels__c == null ? 1 : (Integer) cs.Required_Approval_Levels__c;
                if (now == LEVEL_REJECTED) {
                    if (level == 1) {
                        cs.Discount_Approval_Status__c = STATUS_REJECTED;
                        cs.Approval_Pending_Since__c = null;
                    } else if (!counterOffers.containsKey(cs.Id)) {
                        cs.addError('At level ' + level + ' a rejection must carry the discount you approve. Open the cost sheet and use '
                            + '"Approve / Reject Discount" to enter it.');
                    } else {
                        cs.Counter_Discount_Amount__c = counterOffers.get(cs.Id);
                    }
                } else if (now == LEVEL_APPROVED && level >= required) {
                    cs.Discount_Approval_Status__c = STATUS_APPROVED;
                    cs.Approval_Pending_Since__c = null;
                } else if (now == LEVEL_APPROVED) {
                    nextLevel.put(cs.Id, level + 1);
                }
            }
        }
        if (!nextLevel.isEmpty()) {
            moveOn(records, nextLevel);
        }
    }

    /** Places these sheets at their next level, with the approver the Discount Master route names there. */
    private static void moveOn(List<Cost_Sheet__c> records, Map<Id, Integer> nextLevel) {
        Map<Id, Id> projects = new Map<Id, Id>();
        for (Cost_Sheet__c cs : [SELECT Id, Opportunity__r.Project__c FROM Cost_Sheet__c WHERE Id IN :nextLevel.keySet()]) {
            projects.put(cs.Id, cs.Opportunity__r.Project__c);
        }
        Map<Id, Map<String, Id>> holders = roleHolders(new Set<Id>(projects.values()));
        for (Cost_Sheet__c cs : records) {
            Integer level = nextLevel.get(cs.Id);
            if (level == null) {
                continue;
            }
            Id projectId = projects.get(cs.Id);
            try {
                placeAt(cs, level, approverFor(holders.get(projectId), routeOf(cs.Approval_Route__c, projectId)[level - 1].role));
            } catch (DiscountException e) {
                cs.addError(e.getMessage());
            }
        }
    }

    /** After update: tells the advisor. The counter-amount re-check runs in a queueable (a new request cannot start here). */
    public static void afterUpdate(List<Cost_Sheet__c> records, Map<Id, Cost_Sheet__c> oldMap) {
        Set<Id> countered = new Set<Id>();
        for (Cost_Sheet__c cs : records) {
            Cost_Sheet__c old = oldMap.get(cs.Id);
            for (Integer i = 0; i < LEVEL_STATUS_FIELDS.size(); i++) {
                String field = LEVEL_STATUS_FIELDS[i];
                Object now = cs.get(field);
                if (now == old.get(field)) {
                    continue;
                }
                Integer level = i + 1;
                Integer required = cs.Required_Approval_Levels__c == null ? 1 : (Integer) cs.Required_Approval_Levels__c;
                if (now == LEVEL_APPROVED && level < required) {
                    notifyAdvisor(cs, 'Discount approved at level ' + level, 'Level ' + level + ' approved the discount of '
                        + money(cs.Discount_Amount__c) + ' on ' + cs.Name + '. It now goes to level ' + (level + 1) + '.');
                } else if (now == LEVEL_APPROVED) {
                    notifyAdvisor(cs, 'Discount approved', 'The discount of ' + money(cs.Discount_Amount__c) + ' on ' + cs.Name
                        + ' is approved by all ' + required + ' level(s). You can now generate the cost sheet document.');
                } else if (now == LEVEL_REJECTED && level == 1) {
                    notifyAdvisor(cs, 'Discount rejected', 'Level 1 rejected the discount of ' + money(cs.Discount_Amount__c)
                        + ' on ' + cs.Name + '. The request has ended; create a new cost sheet to quote again.');
                } else if (now == LEVEL_REJECTED && cs.Counter_Discount_Amount__c != null) {
                    countered.add(cs.Id);
                }
            }
        }
        if (!countered.isEmpty()) {
            System.enqueueJob(new CostSheetApprovalQueueable(countered));
        }
    }

    // ---------------------------------------------------------------- queueable work

    /**
     * An L2 / L3 approver rejected with a counter-amount: it becomes the discount, the sheet is re-priced, and
     * the amount is checked again. Covered by the levels already through it is approved; otherwise it goes on.
     */
    public static void applyCounter(Id costSheetId) {
        Cost_Sheet__c cs = load(costSheetId);
        Decimal counter = cs.Counter_Discount_Amount__c;
        Integer level = cs.Approval_Level__c == null ? 1 : (Integer) cs.Approval_Level__c;
        if (counter == null) {
            return;
        }
        reprice(cs, counter);
        List<Slab> route = routeOf(cs.Approval_Route__c, cs.Opportunity__r.Project__c);
        Integer needed = counter <= 0 ? 0 : levelsFor(route, counter);
        if (needed <= level) {
            cs.Discount_Approval_Status__c = counter <= 0 ? STATUS_NOT_REQUIRED : STATUS_APPROVED;
            if (counter <= 0) {
                cs.Discount_Type__c = null;
            }
            cs.Approval_Pending_Since__c = null;
            cs.Required_Approval_Levels__c = Math.max(needed, 1);
            update cs;
            notifyAdvisor(cs, 'Discount approved at ' + money(counter),
                'Level ' + level + ' approved a discount of ' + money(counter) + ' on ' + cs.Name + ' instead of '
                + money(cs.Requested_Discount_Amount__c) + '. The cost sheet has been re-priced and is approved.');
            return;
        }
        // The countering level stands behind the revised amount; the next level decides on it
        cs.Required_Approval_Levels__c = needed;
        submitFrom(cs, route, level + 1);
        notifyAdvisor(cs, 'Discount revised to ' + money(counter),
            'Level ' + level + ' revised the discount on ' + cs.Name + ' to ' + money(counter) + '. It now goes to level '
            + (level + 1) + ' for approval.');
    }

    /** Puts the counter-amount on the sheet: the discount line, the totals and the preview schedule. */
    private static void reprice(Cost_Sheet__c cs, Decimal discount) {
        List<Pricing_Element__c> lines = [
            SELECT Id, Amount__c, Rate__c, Tax_Percentage__c, Tax_Amount__c, Condition_Type__c, Material_Unit__c, Statistical__c,
                   Pricing_Master__c
            FROM Pricing_Element__c WHERE Cost_Sheet__c = :cs.Id
        ];
        Decimal unitNet = 0;
        Pricing_Element__c discountLine;
        for (Pricing_Element__c pe : lines) {
            if (CostSheetPricing.isCostSheetDiscount(pe)) {
                discountLine = pe;
            } else if (pe.Material_Unit__c == cs.Unit__c && pe.Statistical__c != true) {
                unitNet += nz(pe.Amount__c);
            }
        }
        if (discountLine != null) {
            if (discount <= 0) {
                delete discountLine;
            } else {
                CostSheetPricing.setDiscount(discountLine, discount);
                update discountLine;
            }
        }
        cs.Discount_Amount__c = discount;
        cs.Discount_Percent__c = unitNet > 0 ? (discount / unitNet * 100).setScale(2, RoundingMode.HALF_UP) : 0;
        update cs;
        delete [SELECT Id FROM Cost_Sheet_Payment_Schedule__c WHERE Cost_Sheet__c = :cs.Id];
        CostSheetGenerationController.buildPaymentSchedule(cs.Id);
    }

    // ---------------------------------------------------------------- reminders and notices

    /** D-35: approvers holding a request for REMINDER_AFTER_DAYS or longer get a reminder (run daily). */
    public static Integer remindAgedApprovers() {
        Datetime cutoff = System.now().addDays(-REMINDER_AFTER_DAYS);
        Integer sent = 0;
        for (Cost_Sheet__c cs : [
            SELECT Id, Name, Next_Approver__c, Approval_Level__c, Discount_Amount__c, Approval_Pending_Since__c,
                   Opportunity__r.Name
            FROM Cost_Sheet__c
            WHERE Discount_Approval_Status__c = :STATUS_PENDING AND Approval_Pending_Since__c <= :cutoff
              AND Next_Approver__c != null
            LIMIT 200
        ]) {
            Integer days = (Integer) Math.floor((System.now().getTime() - cs.Approval_Pending_Since__c.getTime()) / 86400000.0);
            OpportunitySalesFlow.notify('Discount approval waiting ' + days + ' days',
                cs.Name + ' (' + cs.Opportunity__r?.Name + '): a discount of ' + money(cs.Discount_Amount__c)
                + ' has been waiting for your level ' + (Integer) cs.Approval_Level__c + ' decision for ' + days + ' days.',
                cs.Id, cs.Next_Approver__c);
            sent++;
        }
        return sent;
    }

    private static void notifyAdvisor(Cost_Sheet__c cs, String title, String body) {
        Id advisor = cs.CreatedById != null ? cs.CreatedById : cs.OwnerId;
        try {
            OpportunitySalesFlow.notify(title, body, cs.Id, advisor);
        } catch (Exception e) {
            // A notice must never undo an approval decision
            System.debug(LoggingLevel.WARN, 'Discount notice not sent for ' + cs.Id + ': ' + e.getMessage());
        }
    }

    // ---------------------------------------------------------------- helpers

    /** The slabs a sheet was routed on; those in force today for a sheet without them. */
    private static List<Slab> routeOf(String savedRoute, Id projectId) {
        if (String.isBlank(savedRoute)) {
            return activeSlabs(projectId);
        }
        return (List<Slab>) JSON.deserialize(savedRoute, List<Slab>.class);
    }

    private static Cost_Sheet__c load(Id costSheetId) {
        return [
            SELECT Id, Name, OwnerId, CreatedById, CurrencyIsoCode, Unit__c, Discount_Amount__c, Discount_Percent__c,
                   Discount_Type__c, Discount_Approval_Status__c, Approval_Level__c, Required_Approval_Levels__c,
                   Approval_Route__c, Approval_Pending_Since__c, Requested_Discount_Amount__c, Counter_Discount_Amount__c,
                   Next_Approver__c, Highest_Approver__c, Approval_Submitted_By__c, Special_Discount__c,
                   Senior_Manager_Sales_Approval_Status__c, Chief_Commercial_Approval_Status__c, Sector_Head_GMC_Approval_Status__c,
                   Opportunity__c, Opportunity__r.Project__c
            FROM Cost_Sheet__c WHERE Id = :costSheetId
        ];
    }

    private static String nameOf(Special_Discount__c special) {
        return String.isNotBlank(special.Special_Discount_Name__c) ? special.Special_Discount_Name__c : special.Name;
    }

    private static Decimal nz(Decimal value) {
        return value == null ? 0 : value;
    }

    private static String money(Decimal amount) {
        return amount == null ? '0.00' : amount.setScale(2).format();
    }
}