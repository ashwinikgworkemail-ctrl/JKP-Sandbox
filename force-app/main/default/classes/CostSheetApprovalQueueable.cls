/**
 * Discount approval steps that cannot run inside the approval action that triggered them (CostSheetDiscount):
 * sending a request on to its next level, and putting an L2 / L3 counter-amount back through the check.
 */
public without sharing class CostSheetApprovalQueueable implements Queueable {
    private Map<Id, Integer> nextLevel;
    private Set<Id> countered;

    public CostSheetApprovalQueueable(Map<Id, Integer> nextLevel, Set<Id> countered) {
        this.nextLevel = nextLevel == null ? new Map<Id, Integer>() : nextLevel;
        this.countered = countered == null ? new Set<Id>() : countered;
    }

    public void execute(QueueableContext context) {
        for (Id costSheetId : nextLevel.keySet()) {
            run(costSheetId, nextLevel.get(costSheetId), false);
        }
        for (Id costSheetId : countered) {
            run(costSheetId, null, true);
        }
    }

    private static void run(Id costSheetId, Integer level, Boolean counter) {
        Savepoint sp = Database.setSavepoint();
        try {
            if (counter) {
                CostSheetDiscount.applyCounter(costSheetId);
            } else {
                CostSheetDiscount.submitNext(costSheetId, level);
            }
        } catch (Exception e) {
            Database.rollback(sp);
            // Tell the advisor the request is stuck rather than letting it go quiet
            Cost_Sheet__c cs = [SELECT Name, CreatedById FROM Cost_Sheet__c WHERE Id = :costSheetId];
            OpportunitySalesFlow.notify('Discount approval could not continue',
                cs.Name + ': ' + e.getMessage(), costSheetId, cs.CreatedById);
        }
    }
}