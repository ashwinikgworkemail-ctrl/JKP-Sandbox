/**
 * The tax rates of each booking item and when each applies (Booking_Tax_Rate__c).
 *
 * Periods
 *  - A booking item is the unit or a car park charged on the finalised cost sheet.
 *  - The first period is the Booked Rate: the rate and Tax Master row the booking was priced with, from
 *    that row's Valid From.
 *  - Each later SAP rate for the item's tax classification (customer classification 8) is a Tax Change
 *    period from its row's Valid From, when the rate differs from the one before it. A row with the same
 *    rate only carries the period on.
 *  - Valid To is the day before the next period starts, else the row's Valid To; blank while open-ended.
 *  - Kept from the Tax Master: on finalise, and whenever a row is saved (TaxMasterTrigger). New, corrected,
 *    moved and withdrawn (deactivated) rows are all handled by rebuilding the items' periods.
 *  - Tax classifications come from the Tax Master row the booking was priced with: classifications are
 *    not expected to change in SAP inventory (assumed, 2026-12-15).
 *
 * SAP
 *  - A Tax Change period not yet sent (Sent_To_SAP__c unticked) goes in the Sales Order UPDATE as
 *    taxChangeIndicator X and taxChangeDate (Valid From) on the item. A new rate or date unticks it again.
 *
 * Installments
 *  - An installment with nothing received yet is taxed at the rates valid on its Demand Date: in a Tax
 *    Change period at that rate, otherwise as booked. Earlier or (partly) paid installments keep theirs.
 *  - Re-taxed when periods change and when their dates move (PaymentScheduleMasterTriggerHandler). The tax
 *    is worked out as at finalise: the lines' tax, times the installment's percentage, rounded up.
 *  - The booking's Total Amount Including Tax and Amount move by the same difference.
 */
public without sharing class BookingTaxRateService {

    public static final String BOOKED = 'Booked Rate';
    public static final String TAX_CHANGE = 'Tax Change';
    private static final String CANCELLED = 'Cancelled';
    /** Salesforce's last date: SAP's open-ended 31.12.9999 is stored as this. */
    private static final Integer LAST_YEAR = 4000;

    /** A charged item of a finalised booking, with the rate it was priced with. */
    private class Item {
        Id oppId;
        Id unitId;
        Id parkingId;
        String code;
        String taxClass;
        Decimal bookedRate;
        Tax_Master__c bookedRow;

        String key() {
            return oppId + '|' + (unitId != null ? unitId : parkingId);
        }
    }

    /** A period the item should have. */
    private class Period {
        Tax_Master__c row;
        Decimal rate;
        Date validFrom;
        Date lastDay;
        String rateType;
        Period(Tax_Master__c row, Decimal rate, String rateType) {
            this.row = row;
            this.rate = rate;
            this.rateType = rateType;
            this.validFrom = row.From_Date__c;
            this.lastDay = row.To_Date__c;
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Entry points
    // ---------------------------------------------------------------------------------------------

    /** Tax_Master__c after insert and after update: rebuilds the periods of the items whose classification the rows touch. */
    public static void afterTaxMasterSave(List<Tax_Master__c> rows, Map<Id, Tax_Master__c> oldMap) {
        Set<String> classes = new Set<String>();
        for (Tax_Master__c row : rows) {
            Tax_Master__c old = oldMap == null ? null : oldMap.get(row.Id);
            Boolean relevant = old == null ? applies(row)
                : (applies(old) || applies(row)) && (old.Tax__c != row.Tax__c || old.From_Date__c != row.From_Date__c
                    || old.To_Date__c != row.To_Date__c || old.Active__c != row.Active__c || old.Tax_Code__c != row.Tax_Code__c
                    || old.Material_Tax_Classification__c != row.Material_Tax_Classification__c
                    || old.Customer_Tax_Classification__c != row.Customer_Tax_Classification__c);
            if (relevant) {
                if (old != null && String.isNotBlank(old.Material_Tax_Classification__c)) {
                    classes.add(old.Material_Tax_Classification__c);
                }
                if (String.isNotBlank(row.Material_Tax_Classification__c)) {
                    classes.add(row.Material_Tax_Classification__c);
                }
            }
        }
        if (!classes.isEmpty()) {
            refresh(items(null, classes), new Set<Id>());
        }
    }

    /** At finalise: the booking's periods start again from the finalised cost sheet. */
    public static void afterFinalise(Id opportunityId) {
        delete [SELECT Id FROM Booking_Tax_Rate__c WHERE Opportunity__c = :opportunityId];
        refresh(items(new Set<Id>{ opportunityId }, null), new Set<Id>{ opportunityId });
    }

    /** Builds or brings up to date the periods of finalised bookings (also for bookings finalised before periods existed). */
    public static void refreshBookings(Set<Id> opportunityIds) {
        refresh(items(opportunityIds, null), new Set<Id>());
    }

    /** Re-taxes the unpaid installments of those bookings that have tax changes (see the class comment). */
    public static void recalcInstallments(Set<Id> opportunityIds) {
        Set<Id> withChanges = new Set<Id>();
        for (Booking_Tax_Rate__c rate : [SELECT Opportunity__c FROM Booking_Tax_Rate__c
                                         WHERE Opportunity__c IN :opportunityIds AND Rate_Type__c = :TAX_CHANGE]) {
            withChanges.add(rate.Opportunity__c);
        }
        if (!withChanges.isEmpty()) {
            retax(withChanges);
        }
    }

    // ---------------------------------------------------------------------------------------------
    // Periods
    // ---------------------------------------------------------------------------------------------

    private static Boolean applies(Tax_Master__c row) {
        return row.Active__c == true && row.From_Date__c != null && String.isNotBlank(row.Material_Tax_Classification__c)
            && row.Customer_Tax_Classification__c == CostSheetPricing.CUSTOMER_TAX_CLASSIFICATION;
    }

    /** The charged items of finalised, live bookings: of the given bookings, or priced in one of the given classifications. */
    private static List<Item> items(Set<Id> opportunityIds, Set<String> classes) {
        String soql = 'SELECT Cost_Sheet__r.Opportunity__c, Material_Code__c, Tax_Percentage__c, Material_Unit__c, Parking__c, '
            + 'Tax_Master__c, Tax_Master__r.From_Date__c, Tax_Master__r.To_Date__c, Tax_Master__r.Tax_Code__c, '
            + 'Tax_Master__r.Material_Tax_Classification__c '
            + 'FROM Pricing_Element__c '
            + 'WHERE Cost_Sheet__r.finalize_CostSheet__c = true AND Cost_Sheet__r.Opportunity__r.StageName != :cancelled '
            + 'AND Statistical__c = false AND Type__c = \'Agreement\' AND Amount__c != 0 AND Tax_Master__c != null '
            + 'AND (Material_Unit__c != null OR Parking__c != null)';
        Map<String, Object> binds = new Map<String, Object>{ 'cancelled' => CANCELLED };
        if (opportunityIds != null) {
            soql += ' AND Cost_Sheet__r.Opportunity__c IN :opportunityIds';
            binds.put('opportunityIds', opportunityIds);
        }
        if (classes != null) {
            soql += ' AND Tax_Master__r.Material_Tax_Classification__c IN :classes';
            binds.put('classes', classes);
        }
        Map<String, Item> byKey = new Map<String, Item>();
        for (Pricing_Element__c line : (List<Pricing_Element__c>) Database.queryWithBinds(soql, binds, AccessLevel.SYSTEM_MODE)) {
            Item it = new Item();
            it.oppId = line.Cost_Sheet__r.Opportunity__c;
            it.unitId = line.Material_Unit__c;
            it.parkingId = line.Parking__c;
            it.code = line.Material_Code__c;
            it.taxClass = line.Tax_Master__r.Material_Tax_Classification__c;
            it.bookedRate = line.Tax_Percentage__c;
            it.bookedRow = new Tax_Master__c(Id = line.Tax_Master__c, From_Date__c = line.Tax_Master__r.From_Date__c,
                To_Date__c = line.Tax_Master__r.To_Date__c, Tax_Code__c = line.Tax_Master__r.Tax_Code__c);
            if (it.bookedRow.From_Date__c != null && String.isNotBlank(it.taxClass) && !byKey.containsKey(it.key())) {
                byKey.put(it.key(), it);
            }
        }
        return byKey.values();
    }

    /** Brings the items' periods in line with the Tax Master, then re-taxes the bookings whose tax changes moved (and alsoRetax). */
    private static void refresh(List<Item> items, Set<Id> alsoRetax) {
        if (items.isEmpty()) {
            if (!alsoRetax.isEmpty()) {
                retax(alsoRetax);
            }
            return;
        }
        Set<String> classes = new Set<String>();
        Set<Id> oppIds = new Set<Id>();
        for (Item it : items) {
            classes.add(it.taxClass);
            oppIds.add(it.oppId);
        }
        Map<String, List<Tax_Master__c>> rowsByClass = new Map<String, List<Tax_Master__c>>();
        for (Tax_Master__c row : [
            SELECT Id, Tax__c, Tax_Code__c, From_Date__c, To_Date__c, Material_Tax_Classification__c
            FROM Tax_Master__c
            WHERE Active__c = true AND From_Date__c != null AND Material_Tax_Classification__c IN :classes
              AND Customer_Tax_Classification__c = :CostSheetPricing.CUSTOMER_TAX_CLASSIFICATION
            ORDER BY From_Date__c
        ]) {
            if (!rowsByClass.containsKey(row.Material_Tax_Classification__c)) {
                rowsByClass.put(row.Material_Tax_Classification__c, new List<Tax_Master__c>());
            }
            rowsByClass.get(row.Material_Tax_Classification__c).add(row);
        }
        Map<String, List<Booking_Tax_Rate__c>> existingByItem = new Map<String, List<Booking_Tax_Rate__c>>();
        for (Booking_Tax_Rate__c rate : [
            SELECT Id, Opportunity__c, Unit__c, Parking__c, Tax_Master__c, Rate_Type__c, Tax_Rate__c, Tax_Code__c,
                   Valid_From__c, Valid_To__c, Material_Code__c, Sent_To_SAP__c
            FROM Booking_Tax_Rate__c WHERE Opportunity__c IN :oppIds
        ]) {
            String key = rate.Opportunity__c + '|' + (rate.Unit__c != null ? rate.Unit__c : rate.Parking__c);
            if (!existingByItem.containsKey(key)) {
                existingByItem.put(key, new List<Booking_Tax_Rate__c>());
            }
            existingByItem.get(key).add(rate);
        }

        List<Booking_Tax_Rate__c> toSave = new List<Booking_Tax_Rate__c>();
        List<Booking_Tax_Rate__c> toDelete = new List<Booking_Tax_Rate__c>();
        Set<Id> retaxed = new Set<Id>(alsoRetax);
        for (Item it : items) {
            List<Period> periods = periodsOf(it, rowsByClass.get(it.taxClass));
            Booking_Tax_Rate__c bookedPeriod = null;
            Map<Id, Booking_Tax_Rate__c> changesByRow = new Map<Id, Booking_Tax_Rate__c>();
            for (Booking_Tax_Rate__c rate : existingByItem.containsKey(it.key()) ? existingByItem.get(it.key()) : new List<Booking_Tax_Rate__c>()) {
                if (rate.Rate_Type__c == BOOKED && bookedPeriod == null) {
                    bookedPeriod = rate;
                } else if (rate.Rate_Type__c == TAX_CHANGE && rate.Tax_Master__c != null && !changesByRow.containsKey(rate.Tax_Master__c)) {
                    changesByRow.put(rate.Tax_Master__c, rate);
                } else {
                    toDelete.add(rate);
                    retaxed.add(it.oppId);
                }
            }
            for (Integer i = 0; i < periods.size(); i++) {
                Period p = periods[i];
                Date validTo = i + 1 < periods.size() ? periods[i + 1].validFrom.addDays(-1) : p.lastDay;
                if (p.lastDay != null && validTo != null && p.lastDay < validTo) {
                    validTo = p.lastDay;
                }
                if (validTo != null && validTo.year() >= LAST_YEAR) {
                    validTo = null;
                }
                Booking_Tax_Rate__c rate = p.rateType == BOOKED ? bookedPeriod : changesByRow.remove(p.row.Id);
                if (rate == null) {
                    rate = new Booking_Tax_Rate__c(Opportunity__c = it.oppId, Rate_Type__c = p.rateType, Sent_To_SAP__c = false);
                    if (p.rateType == TAX_CHANGE) {
                        retaxed.add(it.oppId);
                    }
                } else if (p.rateType == TAX_CHANGE && (rate.Tax_Rate__c != p.rate || rate.Valid_From__c != p.validFrom)) {
                    // SAP has to hear of the new rate or date.
                    rate.Sent_To_SAP__c = false;
                    rate.Sent_To_SAP_On__c = null;
                    retaxed.add(it.oppId);
                } else if (rate.Tax_Rate__c == p.rate && rate.Valid_From__c == p.validFrom && rate.Valid_To__c == validTo
                           && rate.Tax_Master__c == p.row.Id && rate.Tax_Code__c == p.row.Tax_Code__c && rate.Material_Code__c == it.code) {
                    continue;
                }
                rate.Unit__c = it.unitId;
                rate.Parking__c = it.parkingId;
                rate.Material_Code__c = it.code;
                rate.Tax_Master__c = p.row.Id;
                rate.Tax_Code__c = p.row.Tax_Code__c;
                rate.Tax_Rate__c = p.rate;
                rate.Valid_From__c = p.validFrom;
                rate.Valid_To__c = validTo;
                toSave.add(rate);
            }
            if (!changesByRow.isEmpty()) {
                // Rates SAP withdrew, or that no longer change anything.
                toDelete.addAll(changesByRow.values());
                retaxed.add(it.oppId);
            }
        }
        if (!toDelete.isEmpty()) {
            delete toDelete;
        }
        if (!toSave.isEmpty()) {
            upsert toSave;
        }
        if (!retaxed.isEmpty()) {
            retax(retaxed);
        }
    }

    /** The periods an item should have: its booked rate, then each later row whose rate differs from the one before. */
    private static List<Period> periodsOf(Item it, List<Tax_Master__c> rows) {
        List<Period> periods = new List<Period>{ new Period(it.bookedRow, it.bookedRate, BOOKED) };
        if (rows == null) {
            return periods;
        }
        for (Tax_Master__c row : rows) {
            if (row.Id == it.bookedRow.Id || row.From_Date__c <= it.bookedRow.From_Date__c) {
                continue;
            }
            Period last = periods[periods.size() - 1];
            if (row.Tax__c == last.rate) {
                // Same rate: the period carries on as far as this row goes.
                last.lastDay = row.To_Date__c;
                continue;
            }
            periods.add(new Period(row, row.Tax__c, TAX_CHANGE));
        }
        return periods;
    }

    // ---------------------------------------------------------------------------------------------
    // Installments
    // ---------------------------------------------------------------------------------------------

    /** Taxes the bookings' unpaid installments at the rates valid on their agreed or milestone completion dates, and moves the bookings' totals. */
    private static void retax(Set<Id> opportunityIds) {
        Map<String, List<Booking_Tax_Rate__c>> ratesByItem = new Map<String, List<Booking_Tax_Rate__c>>();
        for (Booking_Tax_Rate__c rate : [SELECT Opportunity__c, Unit__c, Parking__c, Rate_Type__c, Tax_Rate__c, Valid_From__c, Valid_To__c
                                         FROM Booking_Tax_Rate__c WHERE Opportunity__c IN :opportunityIds ORDER BY Valid_From__c]) {
            String key = rate.Opportunity__c + '|' + (rate.Unit__c != null ? rate.Unit__c : rate.Parking__c);
            if (!ratesByItem.containsKey(key)) {
                ratesByItem.put(key, new List<Booking_Tax_Rate__c>());
            }
            ratesByItem.get(key).add(rate);
        }

        Map<Id, List<Pricing_Element__c>> linesByOpp = new Map<Id, List<Pricing_Element__c>>();
        for (Pricing_Element__c line : [
            SELECT Cost_Sheet__r.Opportunity__c, Material_Unit__c, Parking__c, Amount__c, Tax_Amount__c
            FROM Pricing_Element__c
            WHERE Cost_Sheet__r.finalize_CostSheet__c = true AND Cost_Sheet__r.Opportunity__c IN :opportunityIds
              AND Statistical__c = false AND Type__c = 'Agreement'
        ]) {
            Id oppId = line.Cost_Sheet__r.Opportunity__c;
            if (!linesByOpp.containsKey(oppId)) {
                linesByOpp.put(oppId, new List<Pricing_Element__c>());
            }
            linesByOpp.get(oppId).add(line);
        }

        List<Payment_Schedule__c> retaxed = new List<Payment_Schedule__c>();
        Map<Id, Decimal> differenceByOpp = new Map<Id, Decimal>();
        for (Payment_Schedule__c ps : [
            SELECT Id, Opportunity__c, Installment__c, Pay_Date__c, Agreed_Date__c, Milestone_Completion_Date__c, Tax_Amount__c, Total_Received_Amount__c
            FROM Payment_Schedule__c WHERE Opportunity__c IN :opportunityIds
        ]) {
            List<Pricing_Element__c> lines = linesByOpp.get(ps.Opportunity__c);
            Boolean paidSomething = ps.Total_Received_Amount__c != null && ps.Total_Received_Amount__c != 0;
            // Taxed as on the agreed date, else the milestone's completion date; the demand date is blank until the letter is sent.
            Date taxDate = ps.Agreed_Date__c != null ? ps.Agreed_Date__c
                : (ps.Milestone_Completion_Date__c != null ? ps.Milestone_Completion_Date__c : ps.Pay_Date__c);
            if (lines == null || taxDate == null || ps.Installment__c == null || paidSomething) {
                continue;
            }
            Decimal linesTax = 0;
            for (Pricing_Element__c line : lines) {
                Id item = line.Material_Unit__c != null ? line.Material_Unit__c : line.Parking__c;
                Booking_Tax_Rate__c rate = rateOn(ratesByItem.get(ps.Opportunity__c + '|' + item), taxDate);
                Decimal bookedTax = line.Tax_Amount__c == null ? 0 : line.Tax_Amount__c;
                linesTax += rate != null && rate.Rate_Type__c == TAX_CHANGE ? CostSheetPricing.taxOn(line.Amount__c, rate.Tax_Rate__c) : bookedTax;
            }
            // As at finalise (FinaliseCostSheetController): the tax total over 100, times the percentage, rounded up.
            Decimal rawTax = (linesTax / 100) * ps.Installment__c;
            Decimal tax = Math.ceil(rawTax);
            Decimal before = ps.Tax_Amount__c == null ? 0 : ps.Tax_Amount__c;
            if (tax != before) {
                retaxed.add(new Payment_Schedule__c(Id = ps.Id, Tax_Amount__c = tax, Diff_Tax_Amount__c = tax - rawTax));
                Decimal sum = differenceByOpp.containsKey(ps.Opportunity__c) ? differenceByOpp.get(ps.Opportunity__c) : 0;
                differenceByOpp.put(ps.Opportunity__c, sum + tax - before);
            }
        }
        if (retaxed.isEmpty()) {
            return;
        }
        update retaxed;

        List<Opportunity> bookings = new List<Opportunity>();
        for (Opportunity o : [SELECT Id, Amount, Total_Amount_Including_Tax__c FROM Opportunity WHERE Id IN :differenceByOpp.keySet()]) {
            Decimal difference = differenceByOpp.get(o.Id);
            if (difference == 0) {
                continue;
            }
            if (o.Total_Amount_Including_Tax__c != null) {
                o.Total_Amount_Including_Tax__c += difference;
            }
            if (o.Amount != null) {
                o.Amount += difference;
            }
            bookings.add(o);
        }
        update bookings;
    }

    /** The period covering a date (rates earliest first), or null. */
    private static Booking_Tax_Rate__c rateOn(List<Booking_Tax_Rate__c> rates, Date onDate) {
        Booking_Tax_Rate__c found = null;
        if (rates != null) {
            for (Booking_Tax_Rate__c rate : rates) {
                if (rate.Valid_From__c <= onDate && (rate.Valid_To__c == null || rate.Valid_To__c >= onDate)) {
                    found = rate;
                }
            }
        }
        return found;
    }
}