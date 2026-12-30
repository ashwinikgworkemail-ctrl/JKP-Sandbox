/**
 * Applies SAP receipts to the booking's payment schedule. A payment is a DZ (customer receipt) or DA
 * (escrow) document; its transaction type says what it pays, and it never pays anything else:
 *
 *  - DEPOSIT: the installments, in Installment Sequence order, oldest first (Total Received Amount).
 *  - INTEREST: the late interest charged on the tranches, in the same order (Interest Paid).
 *  - CUSTOMIZE: the customization tranches, earliest agreed date first (Total Received Amount).
 *  - Refunds: DZ with transaction type REFUND (a positive amount) take money back, newest
 *    installment first. They never touch interest or customization.
 *  - Reversals: a receipt marked Reversed gives back exactly what it had paid down, or puts back
 *    what a reversed refund had taken.
 * Amounts are in local currency (Local_Amount__c, LKR), falling back to Amount__c for receipts
 * that have no local amount.
 *
 * Every change is recorded as a Receipt_Payment_Schedule_Link__c: positive "Added", negative
 * "Subtracted". The links of a receipt add up to what it has applied so far, so running again
 * (an update, SAP sending the line twice) applies only what is still missing and never twice.
 */
public without sharing class ReceiptTriggerHandler {

    private static final Set<String> PAYMENT_DOCUMENT_TYPES = new Set<String>{ 'DZ', 'DA' };
    private static final String DEPOSIT = 'DEPOSIT';
    private static final String REFUND = 'REFUND';
    private static final String INTEREST = 'INTEREST';
    private static final String CUSTOMIZE = 'CUSTOMIZE';
    /** SAP's own spelling; the picklist of some orgs has this value instead. */
    private static final String CUSTOMIZ = 'CUSTOMIZ';
    private static final Set<String> PAYMENT_TRANSACTION_TYPES = new Set<String>{ DEPOSIT, INTEREST, CUSTOMIZE };

    /**
     * A Deed of Assignment clones a booking's receipts onto the new Opportunity. Those rows are a
     * copy of money that has ALREADY been allocated, not new money arriving, so the allocation must
     * not run again: it would pay the schedules down a second time and raise fresh links against
     * the booking being cancelled.
     */
    public static Boolean skipAllocation = false;

    /** Applies what the bookings' customization receipts have not paid yet, when a customization tranche is added. */
    public static void applyCustomizationReceipts(Set<Id> bookingIds) {
        if (skipAllocation) {
            return;
        }
        updtRcpdAmtOnPymntSchedule([
            SELECT Id, Opportunity__c, Transaction_type__c, Document_Type__c, Amount__c, Local_Amount__c, Reversed__c
            FROM SAP_Receipt__c
            WHERE Opportunity__c IN :bookingIds AND Transaction_type__c IN (:CUSTOMIZE, :CUSTOMIZ)
              AND Document_Type__c IN :PAYMENT_DOCUMENT_TYPES AND Reversed__c = false
            ORDER BY Document_Date__c ASC NULLS LAST, CreatedDate ASC
        ], null);
    }

    /** After insert and after update. oldMap is null on insert. */
    public static void updtRcpdAmtOnPymntSchedule(List<SAP_Receipt__c> newRecords, Map<Id, SAP_Receipt__c> oldMap) {
        if (skipAllocation || newRecords == null || newRecords.isEmpty()) {
            return;
        }

        List<SAP_Receipt__c> payments = new List<SAP_Receipt__c>();
        List<SAP_Receipt__c> refunds = new List<SAP_Receipt__c>();
        List<SAP_Receipt__c> reversed = new List<SAP_Receipt__c>();
        Set<Id> bookingIds = new Set<Id>();
        for (SAP_Receipt__c receipt : newRecords) {
            if (receipt.Reversed__c) {
                Boolean newlyReversed = oldMap == null || !oldMap.get(receipt.Id).Reversed__c;
                if (newlyReversed) {
                    reversed.add(receipt);
                }
                continue;
            }
            if (receipt.Opportunity__c == null || amount(receipt) <= 0) {
                continue;
            }
            String transactionType = typeOf(receipt);
            if (PAYMENT_TRANSACTION_TYPES.contains(transactionType) && PAYMENT_DOCUMENT_TYPES.contains(receipt.Document_Type__c)) {
                payments.add(receipt);
                bookingIds.add(receipt.Opportunity__c);
            } else if (transactionType == REFUND && receipt.Document_Type__c == 'DZ') {
                refunds.add(receipt);
                bookingIds.add(receipt.Opportunity__c);
            }
        }
        if (payments.isEmpty() && refunds.isEmpty() && reversed.isEmpty()) {
            return;
        }

        // What each receipt has applied so far, in total and per schedule. A receipt pays one kind of amount only
        // (interest or not), kept on its links, so a reversal gives back the same kind.
        Set<Id> receiptIds = new Set<Id>();
        for (List<SAP_Receipt__c> kind : new List<List<SAP_Receipt__c>>{ payments, refunds, reversed }) {
            for (SAP_Receipt__c receipt : kind) {
                receiptIds.add(receipt.Id);
            }
        }
        Map<Id, Decimal> appliedByReceipt = new Map<Id, Decimal>();
        Map<Id, Map<Id, Decimal>> appliedByReceiptAndSchedule = new Map<Id, Map<Id, Decimal>>();
        Set<Id> interestReceipts = new Set<Id>();
        Set<Id> reversedScheduleIds = new Set<Id>();
        for (AggregateResult row : [
            SELECT SAP_Receipt__c receiptId, Payment_Schedule__c scheduleId, Receipt_Type__c receiptType,
                   SUM(Amount_Contributed__c) applied
            FROM Receipt_Payment_Schedule_Link__c
            WHERE SAP_Receipt__c IN :receiptIds
            GROUP BY SAP_Receipt__c, Payment_Schedule__c, Receipt_Type__c
        ]) {
            Id receiptId = (Id) row.get('receiptId');
            Id scheduleId = (Id) row.get('scheduleId');
            Decimal applied = (Decimal) row.get('applied');
            applied = applied == null ? 0 : applied;
            appliedByReceipt.put(receiptId, (appliedByReceipt.containsKey(receiptId) ? appliedByReceipt.get(receiptId) : 0) + applied);
            if (!appliedByReceiptAndSchedule.containsKey(receiptId)) {
                appliedByReceiptAndSchedule.put(receiptId, new Map<Id, Decimal>());
            }
            Map<Id, Decimal> bySchedule = appliedByReceiptAndSchedule.get(receiptId);
            bySchedule.put(scheduleId, (bySchedule.containsKey(scheduleId) ? bySchedule.get(scheduleId) : 0) + applied);
            if (INTEREST.equalsIgnoreCase((String) row.get('receiptType'))) {
                interestReceipts.add(receiptId);
            }
            reversedScheduleIds.add(scheduleId);
        }

        Map<Id, Payment_Schedule__c> schedules = new Map<Id, Payment_Schedule__c>([
            SELECT Id, Opportunity__c, Installment_Sequence__c, Total_Amount_Inclusive_Of_Tax__c,
                   Total_Received_Amount__c, Total_Due_Amount__c, Schedule_Type__c, Late_Interest_Amount__c,
                   Interest_Paid__c
            FROM Payment_Schedule__c
            WHERE Opportunity__c IN :bookingIds OR Id IN :reversedScheduleIds
            ORDER BY Installment_Sequence__c ASC NULLS LAST, Agreed_Date__c ASC NULLS LAST, CreatedDate ASC
        ]);
        Map<Id, List<Payment_Schedule__c>> installmentsByBooking = new Map<Id, List<Payment_Schedule__c>>();
        Map<Id, List<Payment_Schedule__c>> customizationsByBooking = new Map<Id, List<Payment_Schedule__c>>();
        Ledger ledger = new Ledger();
        for (Payment_Schedule__c schedule : schedules.values()) {
            ledger.open(schedule);
            if (!bookingIds.contains(schedule.Opportunity__c)
                    || (!PaymentScheduleTriggerHandler.isCustomization(schedule) && schedule.Installment_Sequence__c == null)) {
                continue;
            }
            Map<Id, List<Payment_Schedule__c>> byBooking = PaymentScheduleTriggerHandler.isCustomization(schedule) ? customizationsByBooking : installmentsByBooking;
            if (!byBooking.containsKey(schedule.Opportunity__c)) {
                byBooking.put(schedule.Opportunity__c, new List<Payment_Schedule__c>());
            }
            byBooking.get(schedule.Opportunity__c).add(schedule);
        }

        // Reversals first, so a payment or refund in the same save sees the schedule as it really is.
        for (SAP_Receipt__c receipt : reversed) {
            Map<Id, Decimal> applied = appliedByReceiptAndSchedule.get(receipt.Id);
            if (applied == null) {
                continue;
            }
            for (Id scheduleId : applied.keySet()) {
                if (applied.get(scheduleId) != 0 && schedules.containsKey(scheduleId)) {
                    ledger.apply(receipt, schedules.get(scheduleId), -applied.get(scheduleId), interestReceipts.contains(receipt.Id));
                }
            }
        }

        for (SAP_Receipt__c receipt : payments) {
            Boolean paysInterest = typeOf(receipt) == INTEREST;
            List<Payment_Schedule__c> tranches = new List<Payment_Schedule__c>();
            if (typeOf(receipt) != CUSTOMIZE && installmentsByBooking.containsKey(receipt.Opportunity__c)) {
                tranches.addAll(installmentsByBooking.get(receipt.Opportunity__c));
            }
            // Interest can be charged on a customization too, after the installments.
            if (typeOf(receipt) != DEPOSIT && customizationsByBooking.containsKey(receipt.Opportunity__c)) {
                tranches.addAll(customizationsByBooking.get(receipt.Opportunity__c));
            }
            Decimal left = amount(receipt) - (appliedByReceipt.containsKey(receipt.Id) ? appliedByReceipt.get(receipt.Id) : 0);
            for (Payment_Schedule__c schedule : tranches) {
                if (left <= 0) {
                    break;
                }
                Decimal due = ledger.due(schedule, paysInterest);
                if (due <= 0) {
                    continue;
                }
                Decimal paid = Math.min(left, due);
                ledger.apply(receipt, schedule, paid, paysInterest);
                left -= paid;
            }
        }

        for (SAP_Receipt__c receipt : refunds) {
            List<Payment_Schedule__c> installments = installmentsByBooking.get(receipt.Opportunity__c);
            // A refund's links are negative: what it has taken back so far.
            Decimal left = amount(receipt) + (appliedByReceipt.containsKey(receipt.Id) ? appliedByReceipt.get(receipt.Id) : 0);
            if (installments == null) {
                continue;
            }
            for (Integer i = installments.size() - 1; i >= 0 && left > 0; i--) {
                Decimal received = ledger.received(installments[i], false);
                if (received <= 0) {
                    continue;
                }
                Decimal taken = Math.min(left, received);
                ledger.apply(receipt, installments[i], -taken, false);
                left -= taken;
            }
        }

        ledger.save();
    }

    private static String typeOf(SAP_Receipt__c receipt) {
        String type = receipt.Transaction_type__c == null ? null : receipt.Transaction_type__c.toUpperCase();
        return type == CUSTOMIZ ? CUSTOMIZE : type;
    }

    /** The local currency amount the schedule is paid down with. */
    private static Decimal amount(SAP_Receipt__c receipt) {
        Decimal value = receipt.Local_Amount__c != null ? receipt.Local_Amount__c : receipt.Amount__c;
        return value == null ? 0 : value;
    }

    /** After insert: emails an acknowledgement for each new DZ / DA payment. */
    public static void sendAcknowledgements(List<SAP_Receipt__c> newRecords) {
        // Deed of Assignment copies of old receipts are not new money
        if (skipAllocation) {
            return;
        }
        List<Id> receiptIds = new List<Id>();
        for (SAP_Receipt__c receipt : newRecords) {
            if (PAYMENT_DOCUMENT_TYPES.contains(receipt.Document_Type__c)
                    && receipt.Opportunity__c != null
                    && !receipt.Reversed__c
                    && typeOf(receipt) != REFUND) {
                receiptIds.add(receipt.Id);
            }
        }
        DocGenBulk.sendReceiptAcknowledgements(receiptIds);
    }

    /**
     * What is received and due on each schedule, for its own amount and for its late interest, kept up
     * to date as receipts are applied: with several receipts in one save, the second must see what the
     * first paid, or the same installment would be paid twice.
     */
    private class Ledger {
        Map<Id, Decimal> receivedBySchedule = new Map<Id, Decimal>();
        Map<Id, Decimal> dueBySchedule = new Map<Id, Decimal>();
        Map<Id, Decimal> interestPaidBySchedule = new Map<Id, Decimal>();
        Map<Id, Decimal> interestDueBySchedule = new Map<Id, Decimal>();
        Map<Id, Payment_Schedule__c> changed = new Map<Id, Payment_Schedule__c>();
        List<Receipt_Payment_Schedule_Link__c> links = new List<Receipt_Payment_Schedule_Link__c>();

        void open(Payment_Schedule__c schedule) {
            receivedBySchedule.put(schedule.Id, nz(schedule.Total_Received_Amount__c));
            dueBySchedule.put(schedule.Id, nz(schedule.Total_Due_Amount__c));
            interestPaidBySchedule.put(schedule.Id, nz(schedule.Interest_Paid__c));
            interestDueBySchedule.put(schedule.Id, nz(schedule.Late_Interest_Amount__c) - nz(schedule.Interest_Paid__c));
        }

        Decimal due(Payment_Schedule__c schedule, Boolean interest) {
            return (interest ? interestDueBySchedule : dueBySchedule).get(schedule.Id);
        }

        Decimal received(Payment_Schedule__c schedule, Boolean interest) {
            return (interest ? interestPaidBySchedule : receivedBySchedule).get(schedule.Id);
        }

        /** Pays the schedule (or its interest) down by amount, or takes it back when amount is negative. */
        void apply(SAP_Receipt__c receipt, Payment_Schedule__c schedule, Decimal amount, Boolean interest) {
            Decimal due = due(schedule, interest) - amount;
            Decimal received = received(schedule, interest) + amount;
            // Paid in full: record the schedule's own total, so rounding cannot leave a few cents due.
            if (!interest && due == 0 && schedule.Total_Amount_Inclusive_Of_Tax__c != null) {
                received = schedule.Total_Amount_Inclusive_Of_Tax__c;
            }
            if (!changed.containsKey(schedule.Id)) {
                changed.put(schedule.Id, new Payment_Schedule__c(Id = schedule.Id));
            }
            if (interest) {
                interestDueBySchedule.put(schedule.Id, due);
                interestPaidBySchedule.put(schedule.Id, received);
                changed.get(schedule.Id).Interest_Paid__c = received;
            } else {
                dueBySchedule.put(schedule.Id, due);
                receivedBySchedule.put(schedule.Id, received);
                changed.get(schedule.Id).Total_Received_Amount__c = received;
            }
            links.add(new Receipt_Payment_Schedule_Link__c(
                SAP_Receipt__c = receipt.Id,
                Payment_Schedule__c = schedule.Id,
                Amount_Contributed__c = amount,
                Receipt_Type__c = receipt.Transaction_type__c,
                Adjustment_Type__c = amount >= 0 ? 'Added' : 'Subtracted'
            ));
        }

        void save() {
            if (!changed.isEmpty()) {
                update changed.values();
            }
            if (!links.isEmpty()) {
                insert links;
            }
        }

        private Decimal nz(Decimal value) {
            return value == null ? 0 : value;
        }
    }
}