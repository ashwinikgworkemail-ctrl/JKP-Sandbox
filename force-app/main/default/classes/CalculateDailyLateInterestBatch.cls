public without sharing class CalculateDailyLateInterestBatch
    implements Database.Batchable<SObject>, Database.Stateful {

    public static final Integer BATCH_SIZE = 200;

     private static final Integer MAX_ERRORS_KEPT = 200;
    // rate% / 100 / 365  ==  amount * rate / 36500
     private static final Decimal DIVISOR = 36500;

     private Late_Interest_Rate__c activeRate;
     private Boolean skippedDueToOtherRun = false;
     private Integer candidatesRead = 0;
     private Integer notEligibleCount = 0;
     private Integer zeroAmountCount = 0;
     private Integer alreadyCalculatedCount = 0;
     private Integer createdCount = 0;
     private Integer failedCount = 0;
     private List<String> errorMessages = new List<String>();

    private final Date calculationDate;

    public CalculateDailyLateInterestBatch() {
        this(Date.today());
    }

    public CalculateDailyLateInterestBatch(Date calcDate) {
        this.calculationDate = (calcDate == null) ? Date.today() : calcDate;
    }

    public Database.QueryLocator start(Database.BatchableContext bc) {
        Date calcDate = this.calculationDate;

        // if (isOlderRunActive(bc == null ? null : bc.getJobId())) {
        //     this.skippedDueToOtherRun = true;
        //     System.debug(LoggingLevel.ERROR, 'CalculateDailyLateInterestBatch: another run is '+ 'still active. This run does nothing to avoid duplicate interest.');
        //     return emptyLocator();
        // }

        this.activeRate = selectActiveRate(calcDate);
        if (this.activeRate == null) {
            return emptyLocator(); 
        }

        return Database.getQueryLocator([
            SELECT Id, Opportunity__c, Due_Date__c, Total_Due_Amount__c, Apply_Late_Interest__c, Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Apply_Late_Interest__c
            FROM Payment_Schedule__c
            WHERE Due_Date__c != null
              AND Due_Date__c < :calcDate
              AND Total_Due_Amount__c > 0
              AND (Payment_Scheme_Installment__r.Payment_Schedule_Master__r.Apply_Late_Interest__c = true
                   OR Apply_Late_Interest__c = true)
              AND Opportunity__r.Project__c != null
            //   AND (Opportunity__r.Project__r.Allowed_Days_To_Calculate_Late_Interest__c = null
            //        OR Opportunity__r.Project__r.Allowed_Days_To_Calculate_Late_Interest__c >= 0)
            ORDER BY Id
        ]);
    }

    public void execute(Database.BatchableContext bc, List<Payment_Schedule__c> scope) {
        if (skippedDueToOtherRun) {
            return;
        }
        if (activeRate == null) {
            activeRate = selectActiveRate(calculationDate);
        }
        if (activeRate == null) {
            return;
        }

        candidatesRead += scope.size();
        Decimal ratePercent = activeRate.Final_Rate__c; 

        Map<Id, Late_Interest__c> byScheduleId = new Map<Id, Late_Interest__c>();
        for (Payment_Schedule__c ps : scope) {
            // Set on the milestone, or on the tranche itself (a customization, or an installment named on a special plan).
            Boolean applies = ps.Apply_Late_Interest__c
                || ps.Payment_Scheme_Installment__r?.Payment_Schedule_Master__r?.Apply_Late_Interest__c == true;

            if (!isEligible(ps.Due_Date__c, ps.Total_Due_Amount__c, applies,  calculationDate)) {
                notEligibleCount++;
                continue;
            }

            Decimal amount = calculateDailyInterest(ps.Total_Due_Amount__c, ratePercent);
            if (amount <= 0) {
                zeroAmountCount++;
                continue;
            }

            byScheduleId.put(ps.Id, new Late_Interest__c(
                Payment_Schedule__c = ps.Id,
                Opportunity__c = ps.Opportunity__c,
                Late_Interest_Rate__c = activeRate.Id,
                Late_Interest_Amount__c = amount,
                Late_Interest_Date__c = calculationDate 
            ));
        }
        if (byScheduleId.isEmpty()) {
            return;
        }

        Set<Id> alreadyDone = new Set<Id>();
        // for (Late_Interest__c li : [SELECT Payment_Schedule__c FROM Late_Interest__c WHERE Payment_Schedule__c IN :byScheduleId.keySet() AND CreatedDate = TODAY]) {
        //     alreadyDone.add(li.Payment_Schedule__c);
        // }

        List<Late_Interest__c> toInsert = new List<Late_Interest__c>();
        for (Id psId : byScheduleId.keySet()) {
            if (alreadyDone.contains(psId)) {
                alreadyCalculatedCount++;
            } else {
                toInsert.add(byScheduleId.get(psId));
            }
        }
        if (toInsert.isEmpty()) {
            return;
        }

        List<Database.SaveResult> results = Database.insert(toInsert, false);
        for (Integer i = 0; i < results.size(); i++) {
            Database.SaveResult sr = results.get(i);
            if (sr.isSuccess()) {
                createdCount++;
                continue;
            }
            Database.Error err = sr.getErrors().get(0);
            failedCount++;
            String msg = 'Payment Schedule ' + toInsert.get(i).Payment_Schedule__c + ': '+ err.getStatusCode() + ' - ' + err.getMessage() + ' ' + err.getFields();
            System.debug(LoggingLevel.ERROR, 'CalculateDailyLateInterestBatch DML failure: ' + msg);
            if (errorMessages.size() < MAX_ERRORS_KEPT) {
                errorMessages.add(msg);
            }
        }
    }

    public void finish(Database.BatchableContext bc) {
        String summary = 'CalculateDailyLateInterestBatch summary for ' + calculationDate
            + (skippedDueToOtherRun ? ' | SKIPPED: another run active' : '')
            + ' | rate=' + (activeRate == null ? 'NONE' : activeRate.Name + ' (' + activeRate.Id + ') ' + activeRate.Final_Rate__c + '%')
            + ' | candidatesRead=' + candidatesRead
            + ' | created=' + createdCount
            + ' | alreadyCalculated=' + alreadyCalculatedCount
            + ' | notEligible=' + notEligibleCount
            + ' | zeroAmount=' + zeroAmountCount
            + ' | failed=' + failedCount;

        if (bc != null) {
            AsyncApexJob job = [SELECT Status, NumberOfErrors, JobItemsProcessed, TotalJobItems, ExtendedStatus FROM AsyncApexJob WHERE Id = :bc.getJobId()];
            summary += ' | job=' + job.Status + ', batches=' + job.JobItemsProcessed + '/' + job.TotalJobItems+ ', failedBatches=' + job.NumberOfErrors+ (String.isBlank(job.ExtendedStatus) ? '' : ', extendedStatus=' + job.ExtendedStatus);
        }

        Boolean problem = failedCount > 0 || activeRate == null || skippedDueToOtherRun;
        System.debug(problem ? LoggingLevel.ERROR : LoggingLevel.INFO, summary);
        for (String msg : errorMessages) {
            System.debug(LoggingLevel.ERROR, 'CalculateDailyLateInterestBatch error: ' + msg);
        }
    }

    private static Database.QueryLocator emptyLocator() {
        return Database.getQueryLocator([SELECT Id FROM Payment_Schedule__c WHERE Id = null]);
    }
    
    // private static Boolean isOlderRunActive(Id currentJobId) {
    //     for (AsyncApexJob j : [SELECT Id FROM AsyncApexJob WHERE ApexClass.Name = 'CalculateDailyLateInterestBatch' AND JobType = 'BatchApex' AND Status IN ('Queued', 'Preparing', 'Processing')]) {
    //         if (currentJobId == null || String.valueOf(j.Id) < String.valueOf(currentJobId)) {
    //             if (currentJobId != null) {
    //                 return true;
    //             }
    //         }
    //     }
    //     return false;
    // }
    
    private static Late_Interest_Rate__c selectActiveRate(Date calcDate) {
        List<Late_Interest_Rate__c> candidates = [SELECT Id, Name, Final_Rate__c, Start_Date__c, End_Date__c FROM Late_Interest_Rate__c WHERE IsActive__c = true AND Final_Rate__c != null AND Final_Rate__c > 0 AND (Start_Date__c = null OR Start_Date__c <= :calcDate) AND (End_Date__c = null OR End_Date__c >= :calcDate) ORDER BY Start_Date__c DESC NULLS LAST, CreatedDate DESC LIMIT 50];

        if (candidates.isEmpty()) {
            System.debug(LoggingLevel.ERROR, 'CalculateDailyLateInterestBatch: no active, valid '+ 'Late_Interest_Rate__c for ' + calcDate + '. No late interest will be created.');
            return null;
        }
        if (candidates.size() > 1) {
            List<Id> ids = new List<Id>();
            for (Late_Interest_Rate__c r : candidates) {
                ids.add(r.Id);
            }
            System.debug(LoggingLevel.WARN, 'CalculateDailyLateInterestBatch: ' + candidates.size()+ ' rates are valid for ' + calcDate + ' ' + ids + '. Using latest Start_Date__c: '+ candidates[0].Id);
        }
        return candidates[0];
    }

    
    private static Boolean isEligible(Date dueDate, Decimal totalDueAmount, Boolean applyLateInterest, Date calcDate) {
        if (dueDate == null || calcDate == null) {
            return false;
        }
        if (totalDueAmount == null || totalDueAmount <= 0) {
            return false;
        }
        if (applyLateInterest != true) {
            return false;
        }
        return dueDate < calcDate;
    }

	private static Decimal calculateDailyInterest(Decimal totalDueAmount, Decimal ratePercent) {
		return (totalDueAmount * ratePercent).divide(DIVISOR, 2, RoundingMode.HALF_UP);
	}
}