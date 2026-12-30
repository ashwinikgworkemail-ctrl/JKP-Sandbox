/* Author          : Nazir_Patel
   Description     : The Confirm Payment screen Finance opens from Next Action on the Deed of
                     Assignment "Confirm Payment" task. BRD DOA 04.6: that task closes ONLY against a
                     verified receipt, so the screen shows the financial position the approval will
                     carry (DOA 05.1) and makes Finance name the receipt the money actually came in
                     on. The receipts are the ones SAP has already synced against the case's
                     Opportunity - nothing is re-typed. Closing the task here is what lets the flow
                     move on to Signing.
*/
public with sharing class DOAConfirmPaymentController {

    private static final String TASK_CONFIRM_PAYMENT = 'Confirm Payment';

    public class ReceiptOption {
        @AuraEnabled public String label;
        @AuraEnabled public String value;
    }

    public class PaymentView {
        @AuraEnabled public Id caseId;
        @AuraEnabled public String caseNumber;
        @AuraEnabled public Decimal pendingAmount;
        @AuraEnabled public Decimal interestAmount;
        @AuraEnabled public String settlementType;
        @AuraEnabled public String currencyCode;
        @AuraEnabled public Boolean hasOpportunity = false;
        @AuraEnabled public List<ReceiptOption> receipts = new List<ReceiptOption>();
        @AuraEnabled public String receiptId;
        @AuraEnabled public String remarks;
    }

    @AuraEnabled
    public static PaymentView load(String recordId) {
        PaymentView view = new PaymentView();
        Id caseId = resolveCaseId(recordId);
        if (caseId == null) {
            return view;
        }
        List<Case> found = [
            SELECT Id, CaseNumber, Opportunity__c, CurrencyIsoCode,
                   Pending_Amount__c, Interest_Amount__c, Amount_Settlement_Type__c,
                   Payment_Receipt__c, Payment_Receipt_Log__c, Payment_Confirmation_Remarks__c
            FROM Case WHERE Id = :caseId WITH SYSTEM_MODE LIMIT 1
        ];
        if (found.isEmpty()) {
            return view;
        }
        Case record = found[0];
        view.caseId         = record.Id;
        view.caseNumber     = record.CaseNumber;
        view.pendingAmount  = record.Pending_Amount__c;
        view.interestAmount = record.Interest_Amount__c;
        view.settlementType = record.Amount_Settlement_Type__c;
        view.currencyCode   = record.CurrencyIsoCode;
        view.receiptId      = record.Payment_Receipt__c != null
                            ? String.valueOf(record.Payment_Receipt__c)
                            : String.valueOf(record.Payment_Receipt_Log__c);
        view.remarks        = record.Payment_Confirmation_Remarks__c;

        // Only the receipts of this case's own Opportunity: a receipt against another unit is not
        // evidence of this payment, and offering it would invite the wrong one being picked.
        if (record.Opportunity__c != null) {
            view.hasOpportunity = true;
            for (SAP_Receipt__c receipt : [
                SELECT Id, Name, Amount__c, Transaction_Date__c, Transaction_type__c, CurrencyIsoCode
                FROM SAP_Receipt__c WHERE Opportunity__c = :record.Opportunity__c AND Reversed__c = false
                    AND Document_Type__c IN ('DZ', 'DA')
                WITH SYSTEM_MODE ORDER BY Transaction_Date__c DESC NULLS LAST, Name
            ]) {
                view.receipts.add(option(receipt));
            }
            // The receipt Customer Service typed on the Next Action screen of a Before DOA case.
            // SAP has nothing to sync at that point in the chart, so without this Finance would be
            // asked to confirm a payment against an empty list.
            for (Receipt_Log__c logged : [
                SELECT Id, Name, Amount__c, Receipt_Date__c, Mode_of_Payment__c,
                       Reference_Number__c, Type__c, CurrencyIsoCode
                FROM Receipt_Log__c WHERE Opportunity__c = :record.Opportunity__c
                WITH SYSTEM_MODE ORDER BY Receipt_Date__c DESC NULLS LAST, Name
            ]) {
                view.receipts.add(option(logged));
            }
        }
        return view;
    }

    @AuraEnabled
    public static String confirmPayment(String recordId, String receiptId, String remarks) {
        try {
            Id caseId = resolveCaseId(recordId);
            if (caseId == null) {
                throw problem('Unable to locate the related Case record.');
            }
            if (String.isBlank(receiptId)) {
                throw problem('Choose the receipt the payment came in on. The task cannot be closed without one.');
            }

            // Two lookups, one question. Which one is written is decided by what was picked, not
            // by the screen, and the other is cleared so the case can never name two receipts.
            Id chosen = (Id) receiptId;
            Boolean isLogged = chosen.getSObjectType() == Receipt_Log__c.SObjectType;
            Database.update(new Case(
                Id = caseId,
                Payment_Receipt__c = isLogged ? null : chosen,
                Payment_Receipt_Log__c = isLogged ? chosen : null,
                Payment_Confirmed_Date__c = Date.today(),
                Payment_Confirmation_Remarks__c = remarks
            ), AccessLevel.SYSTEM_MODE);

            // Closing the task is what advances the flow. Only Finance may do it - that rule lives in
            // Case_DeedOfAssignment and runs on this update, so a wrong user is stopped here too.
            String pattern = '%' + TASK_CONFIRM_PAYMENT + '%';
            List<Task> open = [
                SELECT Id, Status, Description FROM Task
                WHERE WhatId = :caseId AND Subject LIKE :pattern
                  AND Status != 'Closed' AND Status != 'Completed'
                WITH SYSTEM_MODE
            ];
            for (Task t : open) {
                t.Status = 'Completed';
                t.Description = 'Payment confirmed by Finance against the receipt recorded on the case.';
            }
            if (!open.isEmpty()) {
                Database.update(open, AccessLevel.SYSTEM_MODE);
            }
            return String.valueOf(caseId);

        } catch (AuraHandledException handled) {
            throw handled;
        } catch (DmlException dml) {
            throw problem(dml.getDmlMessage(0));
        } catch (Exception other) {
            throw problem(other.getMessage());
        }
    }

    // Next Action hands the component the parent record, but the same screen opened on the task
    // itself should still work
    private static Id resolveCaseId(String recordIdStr) {
        if (String.isBlank(recordIdStr)) {
            return null;
        }
        Id recordId = (Id) recordIdStr;
        if (recordId.getSObjectType() != Task.SObjectType) {
            return recordId;
        }
        List<Task> tasks = [SELECT WhatId FROM Task WHERE Id = :recordId WITH SYSTEM_MODE LIMIT 1];
        return tasks.isEmpty() ? null : tasks[0].WhatId;
    }

    private static ReceiptOption option(SAP_Receipt__c receipt) {
        ReceiptOption choice = new ReceiptOption();
        choice.value = receipt.Id;
        List<String> parts = new List<String>{ receipt.Name };
        if (receipt.Transaction_Date__c != null) {
            parts.add(receipt.Transaction_Date__c.format());
        }
        if (receipt.Amount__c != null) {
            parts.add(receipt.CurrencyIsoCode + ' ' + receipt.Amount__c.format());
        }
        if (String.isNotBlank(receipt.Transaction_type__c)) {
            parts.add(receipt.Transaction_type__c);
        }
        choice.label = String.join(parts, '  ·  ');
        return choice;
    }

    private static ReceiptOption option(Receipt_Log__c receipt) {
        ReceiptOption choice = new ReceiptOption();
        choice.value = receipt.Id;
        List<String> parts = new List<String>{ receipt.Name };
        if (receipt.Receipt_Date__c != null) {
            parts.add(receipt.Receipt_Date__c.format());
        }
        if (receipt.Amount__c != null) {
            parts.add(receipt.CurrencyIsoCode + ' ' + receipt.Amount__c.format());
        }
        if (String.isNotBlank(receipt.Mode_of_Payment__c)) {
            parts.add(receipt.Mode_of_Payment__c);
        }
        if (String.isNotBlank(receipt.Reference_Number__c)) {
            parts.add(receipt.Reference_Number__c);
        }
        parts.add('recorded on the case');
        choice.label = String.join(parts, '  \u00b7  ');
        return choice;
    }

    private static AuraHandledException problem(String message) {
        AuraHandledException raised = new AuraHandledException(message);
        raised.setMessage(message);
        return raised;
    }
}