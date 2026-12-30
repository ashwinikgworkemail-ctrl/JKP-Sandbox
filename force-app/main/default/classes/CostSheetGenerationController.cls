/**
 * Generate Cost Sheet (SW 01-08). The advisor picks an available unit of the booking's project, a
 * payment plan, and optionally extra car parks. Prices and tax come from SAP's master data through
 * CostSheetPricing. The cost sheet keeps the payment plan on Payment_Scheme__c.
 *
 * Discounts (CostSheetDiscount): an approved Special Discount tagged to the unit, or else an On Spot discount
 * approved level by level through the project's Discount Master - never both. Each cost sheet is a numbered
 * version of the booking's quote; a re-quote records why. The first cost sheet moves the booking to Negotiation.
 *
 * Payment plans: the project's standard schemes, plus special plans built for this booking here
 * (saveSpecialPlan). A plan with any dated installment is special (virtual account, never escrow);
 * a standard plan's dates come from the SAP milestone completion dates.
 */
public without Sharing  class CostSheetGenerationController {
    private static final String STAGE_PROPOSAL = 'Proposal/Quotation';
    private static final String STAGE_NEGOTIATION = 'Negotiation';

    private static final String FINALISE_TASK_SUBJECT = 'Finalise Cost Sheet & Generate Payment Schedule';
    private static final String INSTALLMENT_TYPE = 'Agreement';

    public class fetchDataWrapper {
        @AuraEnabled public Opportunity opp { get; set; }
        @AuraEnabled public List<Unit__c> unitList { get; set; }
        @AuraEnabled public List<Payment_Scheme__c> schemeList { get; set; }
        /** Car parks the buyer can opt for on top of the unit (free ones, or already added to this booking's unit). */
        @AuraEnabled public List<Parking__c> parkingList { get; set; }
        /** Car parks that come with the units on offer (Allocation Default); always on the unit's cost sheet. */
        @AuraEnabled public List<Parking__c> defaultParkingList { get; set; }
        @AuraEnabled public List<Payment_Schedule_Master__c> milestoneList { get; set; }
        /** BRD SW 03: the discount field shows only while the project has an active discount flow. */
        @AuraEnabled public Boolean discountAvailable { get; set; }
        @AuraEnabled public String errorMessage { get; set; }
        @AuraEnabled public String emailError { get; set; }
        /** BRD SW 08: the version the next cost sheet will be; from 2 on a revision reason is required. */
        @AuraEnabled public Integer nextVersion { get; set; }
    }

    /** One row of a special plan, as the screen sends it. */
    public class PlanRow {
        @AuraEnabled public Id milestoneId { get; set; }
        @AuraEnabled public Decimal percent { get; set; }
        @AuraEnabled public Decimal displayOrder { get; set; }
        @AuraEnabled public Date dueDate { get; set; }
    }

    @AuraEnabled
    public static fetchDataWrapper getOnLoadData(String recordId) {
        Id oppId = opportunityIdFor(recordId);
        Opportunity opp = [
            SELECT Id, Name, Email__c, Unit__c, OwnerId, Project__c, Project__r.Name, CurrencyIsoCode, Channel_Partner__c,
                   Unit__r.Name, Unit__r.Unit_Name_Code__c
            FROM Opportunity WHERE Id = :oppId
        ];
        fetchDataWrapper wrp = new fetchDataWrapper();
        wrp.opp = opp;
        wrp.unitList = new List<Unit__c>();
        wrp.schemeList = new List<Payment_Scheme__c>();
        wrp.parkingList = new List<Parking__c>();
        wrp.milestoneList = new List<Payment_Schedule_Master__c>();
        wrp.discountAvailable = false;
        wrp.nextVersion = nextVersion(oppId);
        if (String.isBlank(opp.Email__c)) {
            wrp.emailError = 'Email is mandatory on the Opportunity before generating a Cost Sheet.';
        }
        if (opp.Project__c == null) {
            wrp.errorMessage = 'Tag the Project on the Opportunity before generating a Cost Sheet.';
            return wrp;
        }
        Id projectId = opp.Project__c;
        Id currentUnitId = opp.Unit__c;
        String available = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available');
        // SW 01.4: only units available for the project; the booking's own unit stays selectable.
        wrp.unitList = [
            SELECT Id, Name, Unit_Name_Code__c, Status__c, Floor__r.Block__c, Super_Built_Up_Area_sq_ft__c
            FROM Unit__c
            WHERE Floor__r.Block__r.Project__c = :projectId
              AND (Status__c = :available OR Id = :currentUnitId)
            ORDER BY Unit_Name_Code__c NULLS LAST, Name
            LIMIT 1000
        ];
        wrp.schemeList = schemesFor(opp);
        wrp.parkingList = CarParkAllocation.sellable(projectId, currentUnitId);
        wrp.defaultParkingList = CarParkAllocation.defaultsOf(new Map<Id, Unit__c>(wrp.unitList).keySet());
        wrp.milestoneList = milestonesFor(opp);
        // An On Spot discount needs the project's approved, active Discount Master (SW 03)
        wrp.discountAvailable = CostSheetDiscount.onSpotAvailable(projectId);
        wrp.nextVersion = nextVersion(oppId);
        if (wrp.unitList.isEmpty()) {
            wrp.errorMessage = 'No unit of ' + opp.Project__r.Name + ' is available.';
        }
        return wrp;
    }

    /** Prices the selection (CostSheetPricing) so the advisor sees every line before saving. */
    @AuraEnabled
    public static CostSheetPricing.Result getPricing(Id opportunityId, Id unitId, List<Id> parkingIds) {
        try {
            return CostSheetPricing.price(opportunityId, unitId, parkingIds, Date.today(), 0, null);
        } catch (CostSheetPricing.PricingException e) {
            throw auraError(e.getMessage());
        }
    }

    /**
     * The approved Special Discount active today for the unit, if any. When there is one it is the cost sheet's
     * only discount: the advisor cannot enter an On Spot discount on top of it.
     */
    @AuraEnabled
    public static Special_Discount__c getSpecialDiscount(Id unitId) {
        return CostSheetDiscount.specialFor(unitId, Date.today());
    }

    /** Installments of a plan, to start a special plan from. */
    @AuraEnabled
    public static List<Payment_Scheme_Installment__c> getSchemeInstallments(Id paymentSchemeId) {
        return [
            SELECT Id, Payment_Schedule_Master__c, Payment_Schedule_Master__r.Name, Installment__c, Display_Order__c,
                   Milestone_Completion_Date__c, Type__c
            FROM Payment_Scheme_Installment__c
            WHERE Payment_Scheme__c = :paymentSchemeId
            ORDER BY Display_Order__c NULLS LAST
        ];
    }

    /**
     * Saves a payment plan built for this booking. Each row names an SAP milestone (the Sales Order
     * payment plan sends its milestone number) and may carry the date the user wants: a plan with
     * any dated row is special. Returns the new scheme's id.
     */
    @AuraEnabled
    public static Id saveSpecialPlan(Id opportunityId, Id unitId, String name, String rowsJson, Id baseSchemeId) {
        List<PlanRow> rows;
        try {
            rows = (List<PlanRow>) JSON.deserialize(rowsJson, List<PlanRow>.class);
        } catch (Exception e) {
            throw auraError('The plan rows could not be read: ' + e.getMessage());
        }
        Opportunity opp = [SELECT Id, Name, Project__c, Project__r.Company__c, Channel_Partner__c FROM Opportunity WHERE Id = :opportunityId];
        if (opp.Project__c == null) {
            throw auraError('Tag the Project on the Opportunity first.');
        }
        if (rows == null || rows.isEmpty()) {
            throw auraError('Add at least one installment to the plan.');
        }
        Set<Id> projectMilestones = new Map<Id, Payment_Schedule_Master__c>(milestonesFor(opp)).keySet();
        Decimal totalPercent = 0;
        Boolean anyDate = false;
        Integer rowNo = 0;
        for (PlanRow r : rows) {
            rowNo++;
            if (r.milestoneId == null || !projectMilestones.contains(r.milestoneId)) {
                throw auraError('Row ' + rowNo + ': pick one of the project\'s milestones.');
            }
            if (r.percent == null || r.percent <= 0) {
                throw auraError('Row ' + rowNo + ': enter a percentage above 0.');
            }
            totalPercent += r.percent;
            anyDate = anyDate || r.dueDate != null;
        }
        if (totalPercent.setScale(2) != 100) {
            throw auraError('The installments add up to ' + totalPercent.setScale(2) + '%. They must add up to 100%.');
        }
        Id blockId;
        if (unitId != null) {
            Unit__c u = [SELECT Floor__r.Block__c FROM Unit__c WHERE Id = :unitId];
            blockId = u.Floor__r?.Block__c;
        }
        Payment_Scheme__c base = baseSchemeId == null ? null
            : [SELECT Token_Type__c, Token_Amount__c FROM Payment_Scheme__c WHERE Id = :baseSchemeId];
        String planName = String.isNotBlank(name) ? name.trim() : 'Special Plan - ' + opp.Name;

        Savepoint sp = Database.setSavepoint();
        try {
            Payment_Scheme__c scheme = new Payment_Scheme__c(
                Name = planName.left(80),
                Project__c = opp.Project__c,
                Company__c = opp.Project__r.Company__c,
                Block__c = blockId,
                Opportunity__c = opp.Id,
                IsStandard__c = !anyDate,
                Token_Type__c = base?.Token_Type__c,
                Token_Amount__c = base?.Token_Amount__c
            );
            insert scheme;
            List<Payment_Scheme_Installment__c> installments = new List<Payment_Scheme_Installment__c>();
            rowNo = 0;
            for (PlanRow r : rows) {
                rowNo++;
                installments.add(new Payment_Scheme_Installment__c(
                    Payment_Scheme__c = scheme.Id,
                    Payment_Schedule_Master__c = r.milestoneId,
                    Installment__c = r.percent,
                    Display_Order__c = r.displayOrder != null ? r.displayOrder : rowNo,
                    Milestone_Completion_Date__c = r.dueDate,
                    Type__c = INSTALLMENT_TYPE
                ));
            }
            insert installments;
            return scheme.Id;
        } catch (Exception e) {
            Database.rollback(sp);
            throw auraError('The plan could not be saved: ' + e.getMessage());
        }
    }

    /**
     * Saves the cost sheet. The selection is priced again here from SAP's master data, so what is
     * saved never depends on numbers sent from the browser; the discount is added as its own line.
     * A unit with an approved Special Discount gets that discount (worked out here) and nothing else; any
     * other discount is On Spot and needs the project's Discount Master.
     */
    @AuraEnabled
    public static String saveCostSheet(Id opportunityId, Id unitId, Id paymentSchemeId, List<Id> parkingIds,
        Decimal discountAmount, Decimal discountPercent, String revisionReason) {
        if (opportunityId == null) {
            throw auraError('Please enter the Opportunity');
        }
        if (unitId == null) {
            throw auraError('Please select the Unit');
        }
        if (paymentSchemeId == null) {
            throw auraError('Please select the Payment Plan');
        }
        Opportunity opp = [SELECT Id, OwnerId, Unit__c, Project__c, StageName, CurrencyIsoCode FROM Opportunity WHERE Id = :opportunityId];
        Unit__c unit = [SELECT Id, Status__c, Unit_Name_Code__c, Name FROM Unit__c WHERE Id = :unitId];
        Integer version = nextVersion(opp.Id);
        if (version > 1 && String.isBlank(revisionReason)) {
            throw auraError('This is version ' + version + ' of the quote. Enter the reason for the revision.');
        }
        if (unit.Status__c != Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available') && unit.Id != opp.Unit__c) {
            throw auraError('Unit ' + unit.Unit_Name_Code__c + ' is no longer available.');
        }
        Payment_Scheme__c scheme = [SELECT Id, Project__c, Opportunity__c FROM Payment_Scheme__c WHERE Id = :paymentSchemeId];
        if (scheme.Project__c != opp.Project__c || (scheme.Opportunity__c != null && scheme.Opportunity__c != opp.Id)) {
            throw auraError('The selected payment plan does not belong to this booking\'s project.');
        }
        // Additional car parks only: the unit's default ones are added by the pricing.
        List<Id> parkings = new List<Id>();
        List<Id> requested = parkingIds == null ? new List<Id>() : parkingIds;
        for (Parking__c p : [SELECT Id, Name, Material_Code__c, Status__c, Unit__c, Allocation__c FROM Parking__c
                             WHERE Id IN :requested]) {
            if (p.Unit__c == unitId && p.Allocation__c == CarParkAllocation.DEFAULT_ALLOCATION) {
                continue;
            }
            if (!CarParkAllocation.canAdd(p, opp.Unit__c)) {
                throw auraError('Car park ' + (String.isNotBlank(p.Material_Code__c) ? p.Material_Code__c : p.Name)
                    + ' is no longer available to sell.');
            }
            parkings.add(p.Id);
        }

        // One discount type only: the unit's approved Special Discount, or else an On Spot one
        Special_Discount__c special = CostSheetDiscount.specialFor(unitId, Date.today());
        String discountType;
        Decimal discount = discountAmount == null ? 0 : discountAmount;
        CostSheetPricing.Result priced;
        try {
            if (special != null) {
                CostSheetPricing.Result undiscounted = CostSheetPricing.price(opp.Id, unitId, parkings, Date.today(), 0, null);
                discount = CostSheetDiscount.specialAmount(special, unitNetOf(undiscounted, unitId), opp.CurrencyIsoCode);
                discountType = discount > 0 ? CostSheetDiscount.TYPE_SPECIAL : null;
            } else if (discount > 0) {
                if (!CostSheetDiscount.onSpotAvailable(opp.Project__c)) {
                    throw auraError('This project has no approved, active discount flow, so no discount can be given.');
                }
                discountType = CostSheetDiscount.TYPE_ON_SPOT;
            }
            priced = CostSheetPricing.price(opp.Id, unitId, parkings, Date.today(), discount, discountType);
        } catch (CostSheetPricing.PricingException e) {
            throw auraError(e.getMessage());
        } catch (CostSheetDiscount.DiscountException e) {
            throw auraError(e.getMessage());
        }
        Decimal unitNet = unitNetOf(priced, unitId);
        Decimal percent = special != null ? (unitNet > 0 ? (discount / unitNet * 100).setScale(2, RoundingMode.HALF_UP) : 0)
            : (discountPercent != null ? discountPercent : 0);

        Savepoint sp = Database.setSavepoint();
        try {
            Cost_Sheet__c cs = new Cost_Sheet__c(
                Opportunity__c = opp.Id,
                Unit__c = unitId,
                Payment_Scheme__c = paymentSchemeId,
                Discount_Amount__c = discount,
                Discount_Percent__c = discount > 0 ? percent : 0,
                Discount_Type__c = discountType,
                Special_Discount__c = discountType == CostSheetDiscount.TYPE_SPECIAL ? special.Id : null,
                Discount_Approval_Status__c = discountType == null ? CostSheetDiscount.STATUS_NOT_REQUIRED
                    : discountType == CostSheetDiscount.TYPE_SPECIAL ? CostSheetDiscount.STATUS_APPROVED : null,
                Version__c = version,
                Revision_Reason__c = version > 1 ? revisionReason.trim() : null,
                Revision_Changes__c = version > 1 ? changesFromPrevious(opp.Id, unitId, paymentSchemeId, parkings, discount, discountType) : null
            );
            insert cs;
            for (Pricing_Element__c pe : priced.lines) {
                pe.Cost_Sheet__c = cs.Id;
            }
            insert priced.lines;

            // SW 07: the first cost sheet moves the booking from Proposal / Quotation to Negotiation
            if (version == 1 && opp.StageName == STAGE_PROPOSAL) {
                update new Opportunity(Id = opp.Id, StageName = STAGE_NEGOTIATION);
            }
            if ([SELECT Id FROM Task WHERE WhatId = :opp.Id AND Subject = :FINALISE_TASK_SUBJECT LIMIT 1].isEmpty()) {
                insert new Task(
                    Subject = FINALISE_TASK_SUBJECT,
                    WhatId = opp.Id,
                    OwnerId = opp.OwnerId,
                    ActivityDate = Date.today().addDays(3)
                );
            }
            return cs.Id;
        } catch (Exception e) {
            Database.rollback(sp);
            throw auraError('The cost sheet could not be saved: ' + e.getMessage());
        }
    }

    /** Builds the cost sheet's schedule and starts the discount approval; true when an approval was started. */
    @AuraEnabled
    public static Boolean submitCostSheetForApproval(String data, String costSheetId){
        try{
            if (String.isBlank(costSheetId)) {
                throw new AuraHandledException('Cost Sheet Id is required.');
            }
            createPaymentSchedule(costSheetId);
            return CostSheetDiscount.start(costSheetId);
        }catch(Exception e){
            throw new AuraHandledException('Unable to submit Cost Sheet for approval: ' + e.getMessage());
        }
    }

    /** The cost sheet's preview schedule (Cost_Sheet_Payment_Schedule__c), split by its payment plan. */
    @AuraEnabled
    public static void createPaymentSchedule(Id costSheetId) {
        if (costSheetId == null) {
            return;
        }
        Cost_Sheet__c sheet = [
            SELECT Id, Opportunity__c, Payment_Scheme__c, Total_Pricing_Value_Excluding_Tax__c, Total_Tax_Value__c
            FROM Cost_Sheet__c WHERE Id = :costSheetId LIMIT 1
        ];
        if (sheet.Payment_Scheme__c == null) {
            throw new AuraHandledException('The cost sheet has no payment plan.');
        }
        Decimal net = sheet.Total_Pricing_Value_Excluding_Tax__c == null ? 0 : sheet.Total_Pricing_Value_Excluding_Tax__c;
        Decimal tax = sheet.Total_Tax_Value__c == null ? 0 : sheet.Total_Tax_Value__c;
        List<Cost_Sheet_Payment_Schedule__c> rows = new List<Cost_Sheet_Payment_Schedule__c>();
        for (Payment_Scheme_Installment__c psi : [
            SELECT Installment__c, Display_Order__c, Milestone_Completion_Date__c,
                   Payment_Schedule_Master__r.Name, Payment_Schedule_Master__r.Description__c,
                   Payment_Schedule_Master__r.Completion_Date__c, Payment_Schedule_Master__r.Due_Date_Window_Period__c
            FROM Payment_Scheme_Installment__c
            WHERE Payment_Scheme__c = :sheet.Payment_Scheme__c
            ORDER BY Display_Order__c NULLS LAST
        ]) {
            Decimal share = psi.Installment__c == null ? 0 : psi.Installment__c;
            Decimal rawAgreement = net / 100 * share;
            Decimal rawTax = tax / 100 * share;
            Cost_Sheet_Payment_Schedule__c ps = new Cost_Sheet_Payment_Schedule__c(
                Name = psi.Payment_Schedule_Master__r?.Name,
                // The Installment column of the cost sheet's Payment Schedule (Preview).
                Name__c = psi.Payment_Schedule_Master__r?.Name,
                Opportunity__c = sheet.Opportunity__c,
                Cost_Sheet__c = sheet.Id,
                Installment__c = share,
                Type__c = INSTALLMENT_TYPE,
                Agreement_Value__c = Math.ceil(rawAgreement),
                Tax_Amount__c = Math.ceil(rawTax),
                Other_Charges__c = 0,
                Other_Tax_Amount__c = 0,
                Installment_Sequence__c = psi.Display_Order__c,
                Description__c = psi.Payment_Schedule_Master__r?.Description__c,
                // The dates the booking's installment gets at finalise: the demand date given on the plan
                // (special plan) or the SAP milestone completion date, and the due date after the demand window.
                Pay_Date__c = PaymentScheduleMasterTriggerHandler.demandDateOf(psi.Milestone_Completion_Date__c, psi.Payment_Schedule_Master__r),
                Due_Date__c = PaymentScheduleMasterTriggerHandler.dueDateOf(
                    PaymentScheduleMasterTriggerHandler.demandDateOf(psi.Milestone_Completion_Date__c, psi.Payment_Schedule_Master__r),
                    psi.Payment_Schedule_Master__r)
            );
            ps.Diff_Agreement_Value__c = ps.Agreement_Value__c - rawAgreement;
            ps.Diff_Tax_Amount__c = ps.Tax_Amount__c - rawTax;
            rows.add(ps);
        }
        insert rows;
    }

    /** Standard schemes of the project that are valid today, plus the special plans of this booking. */
    private static List<Payment_Scheme__c> schemesFor(Opportunity opp) {
        Date today = Date.today();
        Id oppId = opp.Id;
        Id projectId = opp.Project__c;
        return [
            SELECT Id, Name, Block__c, Block__r.Name, IsStandard__c, Opportunity__c, Token_Type__c, Token_Amount__c,
                   (SELECT Id FROM Payment_Scheme_Installments__r)
            FROM Payment_Scheme__c
            WHERE Project__c = :projectId
              AND (Opportunity__c = null OR Opportunity__c = :oppId)
              AND (From_Date__c = null OR From_Date__c <= :today)
              AND (To_Date__c = null OR To_Date__c >= :today)
            ORDER BY Opportunity__c NULLS FIRST, Name
        ];
    }

    /** The project's SAP milestones for the booking's distribution channel (or with no channel). */
    private static List<Payment_Schedule_Master__c> milestonesFor(Opportunity opp) {
        String channel = opp.Channel_Partner__c == null ? CostSheetPricing.CHANNEL_DIRECT : CostSheetPricing.CHANNEL_PARTNER;
        Id projectId = opp.Project__c;
        return [
            SELECT Id, Name, SAP_Milestone_No__c, Completion_Date__c, Installment_Sequence__c
            FROM Payment_Schedule_Master__c
            WHERE Project__c = :projectId AND (Distribution_Channel__c = null OR Distribution_Channel__c = :channel)
            ORDER BY Installment_Sequence__c NULLS LAST, Name
        ];
    }

    private static Id opportunityIdFor(String recordId) {
        if (String.isNotBlank(recordId) && recordId.startsWith('00T')) {
            return [SELECT WhatId FROM Task WHERE Id = :recordId].WhatId;
        }
        return recordId;
    }

    private static AuraHandledException auraError(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }

    /** Version the next cost sheet of this booking will be. */
    private static Integer nextVersion(Id oppId) {
        return [SELECT COUNT() FROM Cost_Sheet__c WHERE Opportunity__c = :oppId] + 1;
    }

    /** The unit's own price before the cost sheet's discount. */
    private static Decimal unitNetOf(CostSheetPricing.Result priced, Id unitId) {
        Decimal net = 0;
        for (Pricing_Element__c pe : priced.lines) {
            if (pe.Material_Unit__c == unitId && pe.Statistical__c != true && !CostSheetPricing.isCostSheetDiscount(pe)) {
                net += pe.Amount__c == null ? 0 : pe.Amount__c;
            }
        }
        return net;
    }

    /** SW 08.6: what this version changes against the previous one (unit, plan, car parks, discount). */
    private static String changesFromPrevious(Id oppId, Id unitId, Id schemeId, List<Id> parkingIds, Decimal discount, String discountType) {
        List<Cost_Sheet__c> previous = [
            SELECT Id, Name, Version__c, Unit__c, Unit__r.Unit_Name_Code__c, Unit__r.Name, Payment_Scheme__c, Payment_Scheme__r.Name,
                   Discount_Amount__c, Discount_Type__c,
                   (SELECT Parking__c FROM Pricing_Elements__r WHERE Parking__c != null)
            FROM Cost_Sheet__c WHERE Opportunity__c = :oppId ORDER BY CreatedDate DESC LIMIT 1
        ];
        if (previous.isEmpty()) {
            return null;
        }
        Cost_Sheet__c prev = previous[0];
        List<String> changes = new List<String>();
        if (prev.Unit__c != unitId) {
            Unit__c u = [SELECT Name, Unit_Name_Code__c FROM Unit__c WHERE Id = :unitId];
            changes.add('Unit: ' + nameOf(prev.Unit__r?.Unit_Name_Code__c, prev.Unit__r?.Name) + ' -> ' + nameOf(u.Unit_Name_Code__c, u.Name));
        }
        if (prev.Payment_Scheme__c != schemeId) {
            Payment_Scheme__c ps = [SELECT Name FROM Payment_Scheme__c WHERE Id = :schemeId];
            changes.add('Payment plan: ' + prev.Payment_Scheme__r?.Name + ' -> ' + ps.Name);
        }
        Set<Id> before = new Set<Id>();
        for (Pricing_Element__c pe : prev.Pricing_Elements__r) {
            before.add(pe.Parking__c);
        }
        Set<Id> after = new Set<Id>(parkingIds);
        if (!after.isEmpty() || !before.isEmpty()) {
            Set<Id> addedParks = new Set<Id>(after);
            addedParks.removeAll(before);
            Set<Id> removedParks = new Set<Id>(before);
            removedParks.removeAll(after);
            if (!addedParks.isEmpty()) {
                changes.add('Car parks added: ' + addedParks.size());
            }
            if (!removedParks.isEmpty()) {
                changes.add('Car parks removed: ' + removedParks.size());
            }
        }
        Decimal prevDiscount = prev.Discount_Amount__c == null ? 0 : prev.Discount_Amount__c;
        if (prevDiscount != discount || prev.Discount_Type__c != discountType) {
            changes.add('Discount: ' + prevDiscount.setScale(2).format() + (prev.Discount_Type__c == null ? '' : ' (' + prev.Discount_Type__c + ')')
                + ' -> ' + discount.setScale(2).format() + (discountType == null ? '' : ' (' + discountType + ')'));
        }
        String header = 'Against version ' + (prev.Version__c == null ? prev.Name : String.valueOf((Integer) prev.Version__c)) + ': ';
        return changes.isEmpty() ? header + 'same unit, plan and discount.' : header + String.join(changes, '; ');
    }

    private static String nameOf(String code, String name) {
        return String.isNotBlank(code) ? code : name;
    }
}