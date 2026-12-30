/**
 * The Next Action screen of "Deposit Amount Overdue" (lwc/depositOverdue, BRD SW 12 - 15).
 *
 * The advisor records the customer's response, which completes the overdue task; the engine then
 * routes the booking (OpportunitySalesFlow / OpportunityDepositStage):
 *   No Response / Not Paying     -> the offer letter is revoked
 *   Requesting Time Extension    -> the standard approval process for that extension count
 * Or the customer pays: the advisor records the receipt, and a deposit paid in full closes the
 * overdue task by itself.
 *
 * Revoking and requesting an extension are not buttons of their own any more: they follow from the
 * response, so the reason is always recorded and the approver is always the one for the count.
 */
public with sharing class DepositOverdueController {

    public class OverdueView {
        @AuraEnabled public Date depositDueDate;
        @AuraEnabled public Decimal outstanding;
        @AuraEnabled public Integer extensionsGranted;
        @AuraEnabled public Integer maxExtensions;
        @AuraEnabled public Boolean extensionPending;
        @AuraEnabled public Boolean hasOpenTask;
        @AuraEnabled public Boolean taskIsMine;
        @AuraEnabled public String taskOwnerName;
    }

    @AuraEnabled
    public static OverdueView load(Id opportunityId) {
        if (opportunityId == null) {
            throw error('Opportunity Id is required.');
        }
        Opportunity opp = [
            SELECT Id, Deposit_Due_Date__c, Number_Of_Extension__c FROM Opportunity WHERE Id = :opportunityId LIMIT 1
        ];
        OverdueView v = new OverdueView();
        v.depositDueDate = opp.Deposit_Due_Date__c;
        v.outstanding = OpportunityDepositStage.depositOutstanding(new Set<Id>{ opp.Id }).get(opp.Id);
        v.extensionsGranted = opp.Number_Of_Extension__c == null ? 0 : opp.Number_Of_Extension__c.intValue();
        v.maxExtensions = OpportunityDepositStage.MAX_EXTENSIONS;
        v.extensionPending = OpportunityDepositStage.extensionAwaitingDecision(new Set<Id>{ opp.Id }).contains(opp.Id);
        Task overdue = openOverdueTask(opp.Id);
        v.hasOpenTask = overdue != null;
        v.taskIsMine = overdue != null && overdue.OwnerId == UserInfo.getUserId();
        v.taskOwnerName = overdue == null || overdue.Owner == null ? null : overdue.Owner.Name;
        return v;
    }

    /** Records the response on the open overdue task and completes it. The trigger's gates have the last word. */
    @AuraEnabled
    public static void recordCustomerResponse(Id opportunityId, String response) {
        if (opportunityId == null) {
            throw error('Opportunity Id is required.');
        }
        if (String.isBlank(response)) {
            throw error('Choose the customer\'s response.');
        }
        Task overdue = openOverdueTask(opportunityId);
        if (overdue == null) {
            throw error('There is no open Deposit Amount Overdue task on this booking.');
        }
        try {
            update new Task(Id = overdue.Id, Customer_Response__c = response, Status = 'Completed');
        } catch (DmlException e) {
            throw error(e.getDmlMessage(0));
        }
    }

    @AuraEnabled
    public static void createReceipt(Id opportunityId, Decimal amount, String receiptType, Date receiptDate,
                                     String paymentMode, String referenceNumber, String bank, String remarks,
                                     Decimal chequeAmount, Boolean documentConfirmed) {
        insertReceipt(opportunityId, amount, receiptType, receiptDate, paymentMode, referenceNumber, bank, remarks,
            chequeAmount, documentConfirmed);
    }

    /** Payment methods where the customer hands over a cheque: Cheque No. and Cheque Amount apply. */
    public static final Set<String> CHEQUE_MODES = new Set<String>{ 'Cheque', 'Bank Draft' };

    /**
     * Records a customer receipt on a booking, in the Investment Advisor / Customer Service Receipt
     * Confirmation format. Shared by the deposit screen and the Next Action screen's Follow-up Payment
     * step (lwc/receiptEntryForm on both). Project, unit and customer come from the booking (formula
     * fields), the amount is in the booking's currency, and referenceNumber is the Cheque No. or the
     * Fund Transfer Reference depending on the payment method. Bank is the customer's bank / branch.
     * Remarks also carries why the amount is not the amount due (SW 12.7).
     */
    public static Id insertReceipt(Id opportunityId, Decimal amount, String receiptType, Date receiptDate,
                                   String paymentMode, String referenceNumber, String bank, String remarks,
                                   Decimal chequeAmount, Boolean documentConfirmed) {
        if (opportunityId == null) {
            throw error('Opportunity Id is required.');
        }
        if (amount == null || amount <= 0) {
            throw error('Please enter a valid Amount.');
        }
        if (String.isBlank(receiptType)) {
            throw error('Please select Type.');
        }
        if (String.isBlank(paymentMode)) {
            throw error('Please select the Payment Method.');
        }
        Boolean cheque = CHEQUE_MODES.contains(paymentMode);
        if (cheque && String.isBlank(referenceNumber)) {
            throw error('Please enter the Cheque No.');
        }
        if (cheque && (chequeAmount == null || chequeAmount <= 0)) {
            throw error('Please enter the Cheque Amount.');
        }
        if (documentConfirmed != true) {
            throw error('Please confirm the receipt details are accurate and the supporting document '
                + '(cheque copy or fund transfer confirmation) has been provided to Finance.');
        }
        List<Opportunity> booking = [SELECT CurrencyIsoCode FROM Opportunity WHERE Id = :opportunityId LIMIT 1];
        if (booking.isEmpty()) {
            throw error('This booking no longer exists, or you cannot see it.');
        }
        Receipt_Log__c receipt = new Receipt_Log__c(
            Opportunity__c = opportunityId,
            Amount__c = amount,
            Type__c = receiptType,
            Receipt_Date__c = receiptDate,
            Mode_of_Payment__c = paymentMode,
            Reference_Number__c = referenceNumber,
            Bank__c = bank,
            Remarks__c = remarks,
            Cheque_Amount__c = cheque ? chequeAmount : null,
            Supporting_Document_Confirmed__c = true
        );
        // Receipts are totted up against the booking without conversion, so they share its currency.
        receipt.put('CurrencyIsoCode', booking[0].get('CurrencyIsoCode'));
        try {
            // The Finance confirmation task is raised for every receipt by ReceiptLogTrigger (SW 16).
            insert receipt;
        } catch (DmlException e) {
            throw error(e.getDmlMessage(0));
        }
        return receipt.Id;
    }

    private static Task openOverdueTask(Id opportunityId) {
        List<Task> found = [
            SELECT Id, OwnerId, Owner.Name FROM Task
            WHERE WhatId = :opportunityId AND Subject = :OpportunitySalesFlow.TASK_OVERDUE AND Status != 'Completed'
            ORDER BY CreatedDate DESC LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    private static AuraHandledException error(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}