public without sharing class FinaliseCostSheetController {
    
    public class CostSheetWrapper {
        @AuraEnabled public List<Cost_Sheet__c> costSheetRecords { get; set; }
        @AuraEnabled public List<Payment_Schedule__c> paymentScheduleRecords { get; set; }
        @AuraEnabled public List<Pricing_Element__c> costPricingAsstnList { get; set; }
        
        public CostSheetWrapper() {
            costSheetRecords = new List<Cost_Sheet__c>();
            paymentScheduleRecords = new List<Payment_Schedule__c>();
            costPricingAsstnList = new List<Pricing_Element__c>();
        }
    }
    
    @AuraEnabled
    public static CostSheetWrapper getRecordDetails(Id recordId) {
        System.debug('Received Record Id: ' + recordId);
        // Query the Task record
       // Task ts = [SELECT Id, WhatId FROM Task WHERE Id = :recordId LIMIT 1];
        Opportunity oppRec = [SELECT Id from Opportunity where Id =:recordId  LIMIT 1]; //ts.WhatId
       // System.debug('Task: ' + ts);
        System.debug('Opportunity: ' + oppRec);

        
        // SW 09: only a sheet whose price is approved (no discount, an approved Special Discount, or an On Spot
        // discount approved by every level) can be finalised, so only those are offered
        List<Cost_Sheet__c> relatedCostSheetRecords = new List<Cost_Sheet__c>();
        for (Cost_Sheet__c cs : [SELECT Id, Opportunity__c, Name, Payment_Scheme__c, Opportunity__r.Name, Payment_Scheme__r.Name, Payment_Scheme__r.IsStandard__c, Total_Pricing_Value__c, finalize_CostSheet__c, CreatedDate,
                                        Version__c, Discount_Amount__c, Discount_Type__c, Discount_Approval_Status__c,
                                        Senior_Manager_Sales_Approval_Status__c, Chief_Commercial_Approval_Status__c, Sector_Head_GMC_Approval_Status__c
                                 FROM Cost_Sheet__c
                                 WHERE Opportunity__c = :oppRec.Id
                                 ORDER BY CreatedDate DESC]) {
            if (cs.finalize_CostSheet__c == true || CostSheetDiscount.isApproved(cs)) {
                relatedCostSheetRecords.add(cs);
            }
        }
        
        System.debug('Related Cost Sheets: ' + relatedCostSheetRecords);
        String finalizeCostSheet = '';
        List<Payment_Schedule__c> getPaymentSchemes;
        for(Cost_Sheet__c finalize : relatedCostSheetRecords){
            if(finalize.finalize_CostSheet__c == true){
                finalizeCostSheet = finalize.Id;

                getPaymentSchemes = [SELECT Id, Name, Installment__c, Agreement_Value__c, Opportunity__c, Opportunity__r.Name ,Tax_Amount__c,Due_Date__c,Pay_Date__c,Agreed_Date__c,Milestone_Completion_Date__c,Other_Charges__c,Other_Tax_Amount__c
                                    FROM Payment_Schedule__c  
                                    WHERE Opportunity__c = :oppRec.Id];
                System.debug('Payment Schedules: ' + getPaymentSchemes);
            }
        }
        
        List<Pricing_Element__c> costPricingAsstnList;
        if(finalizeCostSheet != null){
            costPricingAsstnList = [select id,Name,Line_Name__c,Condition_Type__c,Statistical__c,Tax_Percentage__c,Amount__c,Actual_Amount__c,Discount__c,Discount_Amount__c,Tax_Amount__c,Final_Tax_Amount__c,PE_Type__c,Quantity__c,Rate__c,Total_Amount_Excluding_Tax__c from Pricing_Element__c where Cost_Sheet__c =:finalizeCostSheet order by Sequence__c];
        }
        
        
        CostSheetWrapper wrapper = new CostSheetWrapper();
        wrapper.paymentScheduleRecords = getPaymentSchemes;
        wrapper.costSheetRecords = relatedCostSheetRecords;
        wrapper.costPricingAsstnList = costPricingAsstnList;
        
        System.debug('wrapper==>'+wrapper);
        
        return wrapper;
    }
    
    
    
    @AuraEnabled
    public static costSheetAndTemplateWrapper createPaymentSchedule(Id recordId,Id costSheetId) {
        System.debug('Record ID: ' + recordId);
        System.debug('Processing Cost Sheet ID: ' + costSheetId);
        
        Cost_Sheet__c getCostSheet = [select id,Opportunity__c,Name,Payment_Scheme__c,finalize_CostSheet__c,Total_Pricing_Value__c, Total_Pricing_Value_Excluding_Tax__c, Total_Tax_Value__c from Cost_Sheet__c Where Id =:costSheetId Limit 1];
        getCostSheet.finalize_CostSheet__c = true;
        // SW 09.7: who finalised it (and held the unit), and when
        getCostSheet.Finalised_By__c = UserInfo.getUserId();
        getCostSheet.Finalised_On__c = System.now();
        update getCostSheet;
        
        Id opportunityId = getCostSheet.Opportunity__c;
        Id paymentSchemeId = getCostSheet.Payment_Scheme__c;
        if (paymentSchemeId == null) {
            throw new AuraHandledException('The cost sheet has no payment plan.');
        }
        
        List<Payment_Scheme_Installment__c> getPaymetSchemeRecords = [select id,Payment_Scheme__c,Payment_Scheme__r.Name,Installment__c,Name, Payment_Schedule_Master__c,Payment_Schedule_Master__r.Name,Display_Order__c,Payment_Schedule_Master__r.Installment_Code__c, 
        Payment_Schedule_Master__r.Before_AOS_Demand_Letter__c,
        Payment_Schedule_Master__r.Completion_Date__c, Payment_Schedule_Master__r.Due_Date_Window_Period__c, Milestone_Completion_Date__c,
        Installment_Name__c, Apply_Late_Interest__c,
        Payment_Schedule_Master__r.Installment_Sequence__c,Type__c,Payment_Schedule_Master__r.Description__c  from Payment_Scheme_Installment__c Where Payment_Scheme__c  =:paymentSchemeId];
        System.debug('Received Record Id: ' + recordId);
        System.debug('getPaymetSchemeRecords size: ' + getPaymetSchemeRecords.size());
       // Task ts = [select id,WhatId from Task Where id =: recordId Limit 1];
        Decimal smallDisplayNum =  10000;
        for(Payment_Scheme_Installment__c psi : getPaymetSchemeRecords){
            if(psi.Display_Order__c  < smallDisplayNum){
                smallDisplayNum = psi.Display_Order__c;
            }
        }

        Decimal totalAgreementValue = 0;
        Decimal tokenAmount = 0;
        List<Payment_Schedule__c> allPaymentSchedules = new List<Payment_Schedule__c>();
        
        for(Payment_Scheme_Installment__c psi : getPaymetSchemeRecords){
            Payment_Schedule__c ps = new Payment_Schedule__c();
            Decimal rawAgreement = (getCostSheet.Total_Pricing_Value_Excluding_Tax__c / 100) * psi.Installment__c;
            Decimal rawTax = (getCostSheet.Total_Tax_Value__c / 100) * psi.Installment__c;
            
            ps.Opportunity__c = opportunityId;//ts.WhatId;
            ps.Installment__c = psi.Installment__c;
            // ps.Agreement_Value__c = (getCostSheet.Total_Pricing_Value_Excluding_Tax__c / 100) * psi.Installment__c;
            // ps.Tax_Amount__c = (getCostSheet.Total_Tax_Value__c / 100) * psi.Installment__c;
            ps.Agreement_Value__c = Math.ceil(rawAgreement);
            ps.Tax_Amount__c = Math.ceil(rawTax);

            ps.Diff_Agreement_Value__c = ps.Agreement_Value__c - rawAgreement;
            ps.Diff_Tax_Amount__c = ps.Tax_Amount__c - rawTax;
            ps.Other_Charges__c = 0;
            ps.Other_Tax_Amount__c = 0;
            //ps.Installment_Sequence__c =  psi.Payment_Schedule_Master__r.Installment_Sequence__c;
            ps.Installment_Sequence__c =  psi.Display_Order__c;
            ps.Description__c = psi.Payment_Schedule_Master__r.Description__c != null ? psi.Payment_Schedule_Master__r.Description__c : null;
            if (smallDisplayNum == psi.Display_Order__c) {
                
            } else {
                
                Date nextMonth = Date.today().addMonths(1);
                Integer lastDayOfNextMonth = Date.daysInMonth(nextMonth.year(), nextMonth.month());
                Date nextMonthLastDate = Date.newInstance(nextMonth.year(), nextMonth.month(), lastDayOfNextMonth);
                
            }
            
            
            ps.Name = installmentName(psi);
            if(ps.Name == 'Token Advance (TA) – Rs.3,12,000/'){
                tokenAmount = ps.Agreement_Value__c;
            }

            ps.Before_AOS_Demand_Letter__c = psi.Payment_Schedule_Master__r?.Before_AOS_Demand_Letter__c == true;
            // Linked to its scheme installment, so the milestone date reaches it whenever it is filled
            // (PaymentScheduleMasterTriggerHandler); a date already known is set now.
            ps.Payment_Scheme_Installment__c = psi.Id;
            ps.Schedule_Type__c = PaymentScheduleTriggerHandler.INSTALLMENT;
            // An installment named on a special plan brings its own late interest setting.
            ps.Apply_Late_Interest__c = psi.Apply_Late_Interest__c;
            PaymentScheduleMasterTriggerHandler.applyMilestoneDate(ps, psi.Milestone_Completion_Date__c,
                psi.Payment_Schedule_Master__r);
            allPaymentSchedules.add(ps);
        }
        allPaymentSchedules.addAll(customizationTranches(costSheetId, opportunityId));
        
        
        
        insert allPaymentSchedules;
        List<Cost_Sheet__c> costSheetList = [SELECT Id, Unit__c, Total_Pricing_Value_Excluding_Tax__c, Total_Pricing_Value__c
                                             FROM Cost_Sheet__c WHERE Id =: costSheetId];
        
        Opportunity opp = [select id,Payment_Scheme__c,Token_Amount__c from Opportunity where Id =: opportunityId Limit 1]; //:ts.WhatId Limit 1];
        opp.Payment_Scheme__c = paymentSchemeId;
        opp.Token_Amount__c = tokenAmount;
        opp.Unit__c = costSheetList[0].Unit__c;
        // The booking's value is the finalised cost sheet's: Amount is the price including tax (what the
        // customer pays, as the customer portal shows it), with the totals with and without tax beside it.
        opp.Total_Amount_Excluding_Tax__c = costSheetList[0].Total_Pricing_Value_Excluding_Tax__c;
        opp.Total_Amount_Including_Tax__c = costSheetList[0].Total_Pricing_Value__c;
        opp.Amount = costSheetList[0].Total_Pricing_Value__c;
        update opp;
        // The booking items get their tax rate periods: the booked rate, then any rate SAP has already
        // announced for later, which the installments demanded from then on take (BookingTaxRateService).
        BookingTaxRateService.afterFinalise(opportunityId);

        List<Payment_Schedule__c> insertedPaymentSchedules = [SELECT Id, Name, Installment__c, Agreement_Value__c, Opportunity__c, Opportunity__r.Name ,Tax_Amount__c,Due_Date__c,Pay_Date__c,Agreed_Date__c,Milestone_Completion_Date__c,Other_Charges__c,Other_Tax_Amount__c
                                                            FROM Payment_Schedule__c WHERE Id IN :allPaymentSchedules];
        
        List<Pricing_Element__c> costPricingAsstnList = [select id,Name,Line_Name__c,Condition_Type__c,Statistical__c,Tax_Percentage__c,Amount__c,Actual_Amount__c,Discount__c,Discount_Amount__c,Tax_Amount__c,PE_Type__c,Quantity__c,Rate__c,Final_Tax_Amount__c,Total_Amount_Excluding_Tax__c from Pricing_Element__c where Cost_Sheet__c =:getCostSheet.ID order by Sequence__c];
        
        System.debug('costPricingAsstnList==>'+costPricingAsstnList);
        
        costSheetAndTemplateWrapper wrp = new costSheetAndTemplateWrapper();
        wrp.costPricingAsstnList = costPricingAsstnList;
        wrp.paymentScheduleList = insertedPaymentSchedules;
        return wrp;
    }
    
    /** The customizations entered on a cost sheet, for the finalise review. */
    @AuraEnabled
    public static List<Cost_Sheet_Customization__c> getCustomizations(Id costSheetId) {
        return [
            SELECT Id, Name, Amount__c, Tax_Percent__c, Tax_Amount__c, Total_Amount__c, Agreed_Date__c,
                   Apply_Late_Interest__c, Description__c
            FROM Cost_Sheet_Customization__c
            WHERE Cost_Sheet__c = :costSheetId
            ORDER BY Agreed_Date__c, Name
        ];
    }

    /**
     * One tranche for each customization of the cost sheet, outside the payment plan: no percentage and no installment
     * sequence, so nothing that works through the installments (deposits, tax changes, booking amount) counts it.
     */
    private static List<Payment_Schedule__c> customizationTranches(Id costSheetId, Id opportunityId) {
        List<Payment_Schedule__c> tranches = new List<Payment_Schedule__c>();
        for (Cost_Sheet_Customization__c c : getCustomizations(costSheetId)) {
            tranches.add(new Payment_Schedule__c(
                Name = c.Name,
                Opportunity__c = opportunityId,
                Cost_Sheet__c = costSheetId,
                Schedule_Type__c = PaymentScheduleTriggerHandler.CUSTOMIZATION,
                Agreement_Value__c = c.Amount__c,
                Tax_Amount__c = c.Tax_Amount__c,
                Other_Charges__c = 0,
                Other_Tax_Amount__c = 0,
                Agreed_Date__c = c.Agreed_Date__c,
                Apply_Late_Interest__c = c.Apply_Late_Interest__c,
                Description__c = c.Description__c
            ));
        }
        return tranches;
    }

    /** The name given on a special plan, else the milestone's. */
    private static String installmentName(Payment_Scheme_Installment__c psi) {
        return String.isNotBlank(psi.Installment_Name__c) ? psi.Installment_Name__c : psi.Payment_Schedule_Master__r?.Name;
    }

    public class costSheetAndTemplateWrapper{
        @AuraEnabled public List<Payment_Schedule__c> paymentScheduleList{get;set;}
        @AuraEnabled public List<Pricing_Element__c> costPricingAsstnList{get;set;}
    }
    
    //added by sagar 30-05 
    @AuraEnabled
    public static CostSheetWrapper getCostSheetPreview(Id costSheetId) {
        
        System.debug('costSheetId:::>> '+costSheetId);
        Cost_Sheet__c cs = [select Id, finalize_CostSheet__c, Opportunity__c, Opportunity__r.Name from Cost_Sheet__c where Id = :costSheetId limit 1];
        
        List<Pricing_Element__c> pricingElements = [
            select id, Name, Line_Name__c, Condition_Type__c, Statistical__c, Tax_Percentage__c, Amount__c, Actual_Amount__c, Discount__c, Discount_Amount__c,
            Tax_Amount__c, Final_Tax_Amount__c, PE_Type__c, Quantity__c, Rate__c, Total_Amount_Excluding_Tax__c
            from Pricing_Element__c where Cost_Sheet__c = :costSheetId order by Sequence__c
        ];
        
        List<Payment_Schedule__c> existingSchedules = new List<Payment_Schedule__c>();
        if (cs.finalize_CostSheet__c == true) {
            existingSchedules = [select Id, Name, Installment__c, Agreement_Value__c, Tax_Amount__c, Due_Date__c, Pay_Date__c, Agreed_Date__c, Milestone_Completion_Date__c,
                                Other_Charges__c, Other_Tax_Amount__c, Opportunity__c, Opportunity__r.Name from Payment_Schedule__c
                                where Opportunity__c = :cs.Opportunity__c];
        }
        
        CostSheetWrapper wrapper = new CostSheetWrapper();
        wrapper.costSheetRecords = new List<Cost_Sheet__c>{ cs };
            wrapper.paymentScheduleRecords = existingSchedules;
        wrapper.costPricingAsstnList = pricingElements;
        return wrapper;
    }
    
    
    @AuraEnabled
    public static String updateTaskAndOpportunity(Id recordId) {
        try {
            if (recordId == null) {
                throw new AuraHandledException('Opportunity Id is required.');
            }

            List<Task> finaliseTasks = [
                SELECT Id, Status
                FROM Task
                WHERE WhatId = :recordId
                    AND Subject = 'Finalise Cost Sheet & Generate Payment Schedule'
                    AND Status != 'Completed'
            ];
            for (Task finaliseTask : finaliseTasks) {
                finaliseTask.Status = 'Completed';
            }
            if (!finaliseTasks.isEmpty()) {
                update finaliseTasks;
            }

            Opportunity opp = [
                SELECT Id, Payment_Scheme__c, Cost_Sheet_Finalised__c, OwnerId, CreatedDate,
                    Cost_Sheet_Approval_Status__c
                FROM Opportunity
                WHERE Id = :recordId
                LIMIT 1
            ];
            opp.Cost_Sheet_Finalised__c = true;
            opp.StageName = 'Offer Letter and Deposit Collection';
            update opp;
            return 'Success';
        } catch (AuraHandledException e) {
            throw e;
        } catch (Exception e) {
            System.debug('Error updating Task and Opportunity: ' + e.getMessage());
            throw new AuraHandledException('Unable to update finalization records: ' + e.getMessage());
        }
    }
    
    //added by sagar 31-05 
    @AuraEnabled
    public static List<Payment_Schedule__c> generatePaymentSchedulePreview(Id costSheetId) {
        Cost_Sheet__c getCostSheet = [select Id, Opportunity__c, Opportunity__r.Project__r.Allowed_Days_To_Calculate_Late_Interest__c, Total_Pricing_Value_Excluding_Tax__c, Total_Tax_Value__c, Payment_Scheme__c
                                from Cost_Sheet__c where Id = :costSheetId limit 1];
        
        List<Payment_Scheme_Installment__c> schemeInstallments = [SELECT Installment__c, Name, Type__c, Installment_Name__c, Payment_Schedule_Master__r.Name,
                                                                Payment_Schedule_Master__r.Installment_Sequence__c, Display_Order__c,
                                                                Milestone_Completion_Date__c, Payment_Schedule_Master__r.Completion_Date__c,
                                                                Payment_Schedule_Master__r.Due_Date_Window_Period__c
                                                                from Payment_Scheme_Installment__c
                                                                where Payment_Scheme__c = :getCostSheet.Payment_Scheme__c
                                                                AND Type__c = 'Agreement'
                                                                ORDER BY Display_Order__c NULLS LAST];
        
        List<Payment_Schedule__c> previewList = new List<Payment_Schedule__c>();
    
        for (Payment_Scheme_Installment__c psi : schemeInstallments) {
            Decimal rawAgreement = (getCostSheet.Total_Pricing_Value_Excluding_Tax__c / 100) * psi.Installment__c;
            Decimal rawTax = (getCostSheet.Total_Tax_Value__c / 100) * psi.Installment__c;
    
            Payment_Schedule__c ps = new Payment_Schedule__c();
            
            ps.Opportunity__c = getCostSheet.Opportunity__c;
            ps.Name = installmentName(psi);
            ps.Installment__c = psi.Installment__c;
            // ps.Agreement_Value__c = (getCostSheet.Total_Pricing_Value_Excluding_Tax__c / 100) * psi.Installment__c;
            // ps.Tax_Amount__c = (getCostSheet.Total_Tax_Value__c / 100) * psi.Installment__c;
            ps.Agreement_Value__c = Math.ceil(rawAgreement);
            ps.Tax_Amount__c = Math.ceil(rawTax);
            ps.Other_Charges__c = 0;
            ps.Other_Tax_Amount__c = 0;
            //ps.Installment_Sequence__c = psi.Payment_Schedule_Master__r.Installment_Sequence__c;
            //ps.Installment_Sequence__c = (psi.Display_Order__c != null) ? psi.Display_Order__c : 0;
            ps.Installment_Sequence__c = psi.Display_Order__c;
            // The dates finalise will give the installment (shown on the review before finalising).
            PaymentScheduleMasterTriggerHandler.applyMilestoneDate(ps, psi.Milestone_Completion_Date__c,
                psi.Payment_Schedule_Master__r);
            ps.Due_Date__c = PaymentScheduleMasterTriggerHandler.dueDateOf(
                PaymentScheduleMasterTriggerHandler.baseDateOf(psi.Milestone_Completion_Date__c, psi.Payment_Schedule_Master__r),
                psi.Payment_Schedule_Master__r, getCostSheet.Opportunity__r.Project__r?.Allowed_Days_To_Calculate_Late_Interest__c, null);
            ps.Diff_Agreement_Value__c = ps.Agreement_Value__c - rawAgreement;
            ps.Diff_Tax_Amount__c = ps.Tax_Amount__c - rawTax;
            
            previewList.add(ps);
        }
        
        return previewList;
    }
    /**
     * Finalises the cost sheet in one transaction: the collection account is mapped first (escrow or
     * the project's virtual account), then the unit and its car parks are held, the payment schedule
     * is created and the booking moves to Offer Letter and Deposit Collection. If any step fails,
     * every step is rolled back, so a failure never leaves the unit On Hold on an unfinalised booking.
     * escrowOption is WITH or WITHOUT for a standard plan; a special plan always uses the virtual account.
     */
    @AuraEnabled
    public static String finalise(Id recordId, Id costSheetId, String escrowOption) {
        if (recordId == null || costSheetId == null) {
            throw auraError('Select a cost sheet to finalise.');
        }
        assertCanFinalise(recordId, costSheetId);
        Savepoint beforeFinalise = Database.setSavepoint();
        try {
            Boolean standardPlan = checkStandardPaymentScheme(costSheetId);
            if (standardPlan && escrowOption == 'WITH') {
                createEscrowAccount(costSheetId);
            } else if (standardPlan && escrowOption != 'WITHOUT') {
                throw auraError('Choose With or Without Escrow Account before finalising (SW 10.8).');
            } else {
                tagActiveBankDetail(costSheetId);
            }
            markUnitOnHold(costSheetId);
            createPaymentSchedule(recordId, costSheetId);
            return updateTaskAndOpportunity(recordId);
        } catch (AuraHandledException e) {
            Database.rollback(beforeFinalise);
            throw e;
        } catch (Exception e) {
            Database.rollback(beforeFinalise);
            throw auraError(e.getMessage());
        }
    }

    /**
     * SW 09.2 / 09.4: one finalised cost sheet per booking - a second is refused naming the first; and only a
     * sheet whose price is approved can be finalised (the same sheets the cost sheet document offers).
     */
    @TestVisible
    private static void assertCanFinalise(Id recordId, Id costSheetId) {
        List<Cost_Sheet__c> sheets = [
            SELECT Id, Name, Opportunity__c, finalize_CostSheet__c, Version__c, Discount_Amount__c, Discount_Approval_Status__c,
                   Senior_Manager_Sales_Approval_Status__c, Chief_Commercial_Approval_Status__c, Sector_Head_GMC_Approval_Status__c
            FROM Cost_Sheet__c WHERE Id = :costSheetId WITH SYSTEM_MODE LIMIT 1
        ];
        if (sheets.isEmpty() || sheets[0].Opportunity__c != recordId) {
            throw auraError('The cost sheet was not found on this booking.');
        }
        Cost_Sheet__c sheet = sheets[0];
        for (Cost_Sheet__c finalised : [
            SELECT Id, Name FROM Cost_Sheet__c
            WHERE Opportunity__c = :recordId AND finalize_CostSheet__c = true WITH SYSTEM_MODE LIMIT 1
        ]) {
            throw auraError(finalised.Id == sheet.Id
                ? sheet.Name + ' is already finalised.'
                : 'Cost sheet ' + finalised.Name + ' is already finalised on this booking. Only one cost sheet can be finalised.');
        }
        String reason = CostSheetDiscount.notApprovedReason(sheet);
        if (reason != null) {
            throw auraError(sheet.Name + ' cannot be finalised: ' + reason);
        }
    }

    /**
     * SW 09.5: a finalised cost sheet is read-only. Its unit, plan and discount cannot change, and it cannot be
     * un-finalised except by a user given the "Un-finalise Cost Sheet" permission (the governed exception, OP-2).
     */
    public static void guardFinalised(List<Cost_Sheet__c> records, Map<Id, Cost_Sheet__c> oldMap) {
        List<String> locked = new List<String>{
            'Unit__c', 'Payment_Scheme__c', 'Opportunity__c', 'Discount_Amount__c', 'Discount_Percent__c', 'Discount_Type__c',
            'Special_Discount__c'
        };
        Boolean mayUnfinalise;
        for (Cost_Sheet__c cs : records) {
            Cost_Sheet__c old = oldMap.get(cs.Id);
            if (old.finalize_CostSheet__c != true) {
                continue;
            }
            if (cs.finalize_CostSheet__c != true) {
                if (mayUnfinalise == null) {
                    mayUnfinalise = FeatureManagement.checkPermission('Unfinalise_Cost_Sheet');
                }
                if (!mayUnfinalise) {
                    cs.addError('A finalised cost sheet cannot be un-finalised. It needs the "Un-finalise Cost Sheet" permission.');
                }
                continue;
            }
            for (String field : locked) {
                if (cs.get(field) != old.get(field)) {
                    cs.addError('Cost sheet ' + cs.Name + ' is finalised and read-only.');
                    break;
                }
            }
        }
    }

    @AuraEnabled
    public static void markUnitOnHold(Id costSheetId) {
        System.debug('markUnitOnHold called with costSheetId: ' + costSheetId);
        if (costSheetId == null) {
            throw new AuraHandledException('Cost Sheet Id is required.');
        }
        Cost_Sheet__c costSheet = [ SELECT Id,Unit__c, Opportunity__c FROM Cost_Sheet__c WHERE Id = :costSheetId LIMIT 1 ];

        if (costSheet.Unit__c == null) {
            throw new AuraHandledException('Unit is not associated with this Cost Sheet.');
        }
        Unit__c unitRecord = [SELECT Id, Status__c FROM Unit__c WHERE Id = :costSheet.Unit__c LIMIT 1 ];
        // The sheet's additional car parks are tied to the unit and held with it.
        String onHold = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'On Hold');
        CarParkAllocation.attachExtras(costSheetId, onHold);
        unitRecord.Status__c = onHold;
        update unitRecord;
    }
    /**
     * Standard or special plan (SW 10, TP 01). Worked out from the installments, never from a hand-set
     * flag: a plan with any dated installment is special, including a mix of dated and milestone rows.
     * Standard plans take their dates from the SAP milestone completion dates.
     */
    @AuraEnabled
    public static Boolean checkStandardPaymentScheme(Id costSheetId) {
        if (costSheetId == null) {
            throw new AuraHandledException('Cost Sheet Id is required.');
        }
        Cost_Sheet__c costSheet = [SELECT Id, Payment_Scheme__c FROM Cost_Sheet__c WHERE Id = :costSheetId LIMIT 1];
        return isStandardScheme(costSheet.Payment_Scheme__c);
    }

    public static Boolean isStandardScheme(Id paymentSchemeId) {
        if (paymentSchemeId == null) {
            return false;
        }
        return [SELECT Id FROM Payment_Scheme_Installment__c
                WHERE Payment_Scheme__c = :paymentSchemeId AND Milestone_Completion_Date__c != null LIMIT 1].isEmpty();
    }

    /**
     * SW 10, Without Escrow or a special payment plan: maps the project's active virtual account in
     * the booking's currency (OpportunityDepositStage), and records the answer on the booking.
     */
    @AuraEnabled
    public static Id tagActiveBankDetail(Id costSheetId) {
        Cost_Sheet__c costSheet = costSheetForMapping(costSheetId);
        try {
            return OpportunityDepositStage.mapVirtualAccount(costSheet.Opportunity__c);
        } catch (OpportunityDepositStage.DepositException e) {
            throw auraError(e.getMessage());
        }
    }

    /**
     * SW 10, With Escrow: maps a free escrow account from the project's pool in the booking's
     * currency (OpportunityDepositStage). A special payment plan can never be mapped to escrow.
     * Escrow accounts are no longer created here: they are real accounts the administrator loads.
     */
    @AuraEnabled
    public static Id createEscrowAccount(Id costSheetId) {
        Cost_Sheet__c costSheet = costSheetForMapping(costSheetId);
        if (costSheet.Unit__c == null) {
            throw auraError('Unit is missing on Cost Sheet.');
        }
        if (checkStandardPaymentScheme(costSheetId) != true) {
            throw auraError('A special payment plan always collects into a virtual account, never an escrow account (SW 10.7).');
        }
        try {
            return OpportunityDepositStage.mapEscrowAccount(costSheet.Opportunity__c, costSheet.Unit__c);
        } catch (OpportunityDepositStage.DepositException e) {
            throw auraError(e.getMessage());
        }
    }

    private static Cost_Sheet__c costSheetForMapping(Id costSheetId) {
        if (costSheetId == null) {
            throw auraError('Cost Sheet Id is required.');
        }
        Cost_Sheet__c costSheet = [
            SELECT Id, Opportunity__c, Unit__c, Opportunity__r.Project__c
            FROM Cost_Sheet__c WHERE Id = :costSheetId LIMIT 1
        ];
        if (costSheet.Opportunity__c == null) {
            throw auraError('Opportunity is missing on Cost Sheet.');
        }
        if (costSheet.Opportunity__r.Project__c == null) {
            throw auraError('Project is not tagged on the Opportunity.');
        }
        return costSheet;
    }

    private static AuraHandledException auraError(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}