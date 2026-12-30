/**
 * Puts an L2 / L3 counter-amount back through the discount check (CostSheetDiscount.applyCounter). It runs after the
 * rejection that carried it, because a new approval request cannot start inside that action.
 */
public without sharing class CostSheetApprovalQueueable implements Queueable {
    private Set<Id> countered;

    public CostSheetApprovalQueueable(Set<Id> countered) {
        this.countered = countered == null ? new Set<Id>() : countered;
    }

    public void execute(QueueableContext context) {
        for (Id costSheetId : countered) {
            run(costSheetId);
        }
    }

    private static void run(Id costSheetId) {
        Savepoint sp = Database.setSavepoint();
        try {
            CostSheetDiscount.applyCounter(costSheetId);
        } catch (Exception e) {
            Database.rollback(sp);
            // Tell the advisor the request is stuck rather than letting it go quiet
            Cost_Sheet__c cs = [SELECT Name, CreatedById FROM Cost_Sheet__c WHERE Id = :costSheetId WITH SYSTEM_MODE];
            OpportunitySalesFlow.notify('Discount approval could not continue',
                cs.Name + ': ' + e.getMessage(), costSheetId, cs.CreatedById);
        }
    }
}