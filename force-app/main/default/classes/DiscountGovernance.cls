/**
 * Governance of the two project discounts (BRD SW 03), both approved by the Financial Controller
 * (role Financial_Controller_Property_Group) through a standard approval process routed to Next_Approver__c:
 *
 *   Special Discount  - tagged to units with validity dates and a type (% or slash price). Submitting it records a
 *                       Special Discount Approval row; the decision completes that row. Only an Approved one, inside
 *                       its dates, applies to a cost sheet (CostSheetDiscount.specialFor). Its units cannot change
 *                       while it is with the approver or once approved.
 *   Discount Master   - the On Spot slab set. It can be made active only once Approved, only one can be active per
 *                       project (a clash is refused naming the active one), and changing a slab of an approved set
 *                       sends it back to Draft (inactive) for approval again. Requests already routed keep the
 *                       slabs they were routed on (Cost_Sheet__c.Approval_Route__c).
 */
public without sharing class DiscountGovernance {

    public static final List<String> FC_ROLES = new List<String>{ 'Financial_Controller_Property_Group' };
    private static final String DRAFT = 'Draft';
    private static final String PENDING = 'Pending Approval';
    private static final String APPROVED = 'Approved';
    private static final String REJECTED = 'Rejected';

    // ------------------------------------------------------------ Special Discount

    public static void beforeSpecial(List<Special_Discount__c> records, Map<Id, Special_Discount__c> oldMap) {
        Id fc;
        for (Special_Discount__c sd : records) {
            Special_Discount__c old = oldMap == null ? null : oldMap.get(sd.Id);
            if (String.isBlank(sd.Status__c)) {
                sd.Status__c = DRAFT;
            }
            if (sd.Next_Approver__c == null) {
                fc = fc != null ? fc : financialController();
                sd.Next_Approver__c = fc;
            }
            Boolean moved = old != null && old.Status__c != sd.Status__c;
            if (moved && sd.Status__c == APPROVED) {
                sd.Approved_by__c = UserInfo.getUserId();
                sd.Approved_Date__c = Date.today();
            }
            if (moved && sd.Status__c == REJECTED) {
                String comments = latestComments(sd.Id);
                if (String.isNotBlank(comments)) {
                    sd.Rejection_Comments__c = comments.left(255);
                }
            }
        }
        // Nothing goes to the approver without units to apply to
        Set<Id> submitted = new Set<Id>();
        for (Special_Discount__c sd : records) {
            Special_Discount__c old = oldMap == null ? null : oldMap.get(sd.Id);
            if (old != null && old.Status__c != PENDING && sd.Status__c == PENDING) {
                submitted.add(sd.Id);
            }
        }
        if (!submitted.isEmpty()) {
            Set<Id> withUnits = new Set<Id>();
            for (AggregateResult ar : [
                SELECT Special_Discount__c sd FROM Special_Discount_Unit__c WHERE Special_Discount__c IN :submitted GROUP BY Special_Discount__c
            ]) {
                withUnits.add((Id) ar.get('sd'));
            }
            for (Special_Discount__c sd : records) {
                if (submitted.contains(sd.Id) && !withUnits.contains(sd.Id)) {
                    sd.addError('Tag the units this special discount applies to before submitting it for approval.');
                }
            }
        }
    }

    /** Submission opens a Special Discount Approval row for the approver; the decision completes it. */
    public static void afterSpecial(List<Special_Discount__c> records, Map<Id, Special_Discount__c> oldMap) {
        List<Special_Discount_Approval__c> opened = new List<Special_Discount_Approval__c>();
        Map<Id, Special_Discount__c> decided = new Map<Id, Special_Discount__c>();
        for (Special_Discount__c sd : records) {
            Special_Discount__c old = oldMap.get(sd.Id);
            if (old.Status__c == sd.Status__c) {
                continue;
            }
            if (sd.Status__c == PENDING) {
                opened.add(new Special_Discount_Approval__c(
                    Special_Discount__c = sd.Id,
                    Approval_Level__c = 1,
                    User__c = sd.Next_Approver__c,
                    Status__c = 'Pending',
                    Submitted_Date_Time__c = System.now()
                ));
                if (sd.Next_Approver__c != null) {
                    OpportunitySalesFlow.notify('Special discount to approve',
                        (String.isNotBlank(sd.Special_Discount_Name__c) ? sd.Special_Discount_Name__c : sd.Name)
                        + ' is waiting for your approval.', sd.Id, sd.Next_Approver__c);
                }
            } else if (old.Status__c == PENDING) {
                decided.put(sd.Id, sd);
            }
        }
        if (!opened.isEmpty()) {
            insert opened;
        }
        if (!decided.isEmpty()) {
            List<Special_Discount_Approval__c> rows = [
                SELECT Id, Special_Discount__c, User__c FROM Special_Discount_Approval__c
                WHERE Special_Discount__c IN :decided.keySet() AND Status__c = 'Pending'
            ];
            for (Special_Discount_Approval__c row : rows) {
                Special_Discount__c sd = decided.get(row.Special_Discount__c);
                row.Status__c = sd.Status__c == APPROVED ? 'Approved' : sd.Status__c == REJECTED ? 'Rejected' : 'Cancelled';
                row.Action_Date_Time__c = System.now();
                row.User__c = sd.Status__c == DRAFT ? row.User__c : UserInfo.getUserId();
                row.Comments__c = sd.Status__c == REJECTED ? sd.Rejection_Comments__c : latestComments(sd.Id);
            }
            update rows;
            for (Special_Discount__c sd : decided.values()) {
                if (sd.Status__c == APPROVED || sd.Status__c == REJECTED) {
                    OpportunitySalesFlow.notify('Special discount ' + sd.Status__c.toLowerCase(),
                        (String.isNotBlank(sd.Special_Discount_Name__c) ? sd.Special_Discount_Name__c : sd.Name) + ' was '
                        + sd.Status__c.toLowerCase() + ' by the Financial Controller.', sd.Id, sd.OwnerId);
                }
            }
        }
    }

    /** A special discount's units are fixed while it is with the approver and once it is approved. */
    public static void guardSpecialUnits(List<Special_Discount_Unit__c> records) {
        Set<Id> parents = new Set<Id>();
        for (Special_Discount_Unit__c u : records) {
            parents.add(u.Special_Discount__c);
        }
        Map<Id, Special_Discount__c> status = new Map<Id, Special_Discount__c>([
            SELECT Id, Status__c FROM Special_Discount__c WHERE Id IN :parents
        ]);
        for (Special_Discount_Unit__c u : records) {
            Special_Discount__c parent = status.get(u.Special_Discount__c);
            if (parent != null && (parent.Status__c == PENDING || parent.Status__c == APPROVED)) {
                u.addError('The units of a special discount that is ' + parent.Status__c.toLowerCase()
                    + ' cannot change. Create a new special discount instead.');
            }
        }
    }

    // ------------------------------------------------------------ Discount Master

    public static void beforeMaster(List<Discount_Master__c> records, Map<Id, Discount_Master__c> oldMap) {
        Id fc;
        Set<Id> projects = new Set<Id>();
        for (Discount_Master__c dm : records) {
            Discount_Master__c old = oldMap == null ? null : oldMap.get(dm.Id);
            if (String.isBlank(dm.Status__c)) {
                dm.Status__c = DRAFT;
            }
            if (dm.Next_Approver__c == null) {
                fc = fc != null ? fc : financialController();
                dm.Next_Approver__c = fc;
            }
            if (old != null && old.Status__c != dm.Status__c && dm.Status__c == APPROVED) {
                dm.Approved_By__c = UserInfo.getUserId();
                dm.Approved_On__c = System.now();
            }
            // SW 03.1: the validity period is part of what the Financial Controller approves
            if (dm.Start_Date__c != null && dm.End_Date__c != null && dm.End_Date__c < dm.Start_Date__c) {
                dm.End_Date__c.addError('The End Date cannot be before the Start Date.');
            }
            if (dm.Status__c == PENDING && dm.Start_Date__c == null && (old == null || old.Status__c != PENDING)) {
                dm.Start_Date__c.addError('Enter the Start Date before sending the discount flow for approval.');
            }
            Boolean datesChanged = old != null
                && (old.Start_Date__c != dm.Start_Date__c || old.End_Date__c != dm.End_Date__c);
            if (datesChanged && old.Status__c == PENDING && dm.Status__c == PENDING) {
                dm.addError('The discount flow is with the Financial Controller; its dates cannot change until it is approved or recalled.');
            } else if (datesChanged && old.Status__c == APPROVED && dm.Status__c == APPROVED) {
                dm.Status__c = DRAFT;   // new dates need a new approval
                dm.Active__c = false;
            }
            if (dm.Active__c == true && dm.Status__c != APPROVED) {
                dm.Active__c.addError('A discount flow can be made active only after the Financial Controller has approved it.');
            }
            if (dm.Active__c == true && dm.Project__c != null) {
                projects.add(dm.Project__c);
            }
        }
        if (projects.isEmpty()) {
            return;
        }
        Set<Id> own = new Set<Id>();
        for (Discount_Master__c dm : records) {
            if (dm.Id != null) {
                own.add(dm.Id);
            }
        }
        // A project may have several active discount flows only for periods that do not overlap (blank = open-ended)
        Map<Id, List<Discount_Master__c>> activeByProject = new Map<Id, List<Discount_Master__c>>();
        for (Discount_Master__c other : [
            SELECT Id, Name, Project__c, Start_Date__c, End_Date__c FROM Discount_Master__c
            WHERE Project__c IN :projects AND Active__c = true AND Id NOT IN :own
        ]) {
            if (!activeByProject.containsKey(other.Project__c)) {
                activeByProject.put(other.Project__c, new List<Discount_Master__c>());
            }
            activeByProject.get(other.Project__c).add(other);
        }
        for (Discount_Master__c dm : records) {
            if (dm.Active__c != true || dm.Project__c == null) {
                continue;
            }
            if (!activeByProject.containsKey(dm.Project__c)) {
                activeByProject.put(dm.Project__c, new List<Discount_Master__c>());
            }
            for (Discount_Master__c other : activeByProject.get(dm.Project__c)) {
                if (overlaps(dm, other)) {
                    dm.Active__c.addError('Another active discount flow of this project, ' + (other.Name == null ? 'in this save' : other.Name)
                        + ', covers the same dates. Change the dates or deactivate it first.');
                    break;
                }
            }
            activeByProject.get(dm.Project__c).add(dm);
        }
    }

    /** Whether two validity periods share a day; a blank start or end is open-ended. */
    @TestVisible
    private static Boolean overlaps(Discount_Master__c a, Discount_Master__c b) {
        Boolean aEndsBeforeB = a.End_Date__c != null && b.Start_Date__c != null && a.End_Date__c < b.Start_Date__c;
        Boolean bEndsBeforeA = b.End_Date__c != null && a.Start_Date__c != null && b.End_Date__c < a.Start_Date__c;
        return !aEndsBeforeB && !bEndsBeforeA;
    }

    public static void afterMaster(List<Discount_Master__c> records, Map<Id, Discount_Master__c> oldMap) {
        for (Discount_Master__c dm : records) {
            Discount_Master__c old = oldMap.get(dm.Id);
            if (old.Status__c != dm.Status__c && dm.Status__c == PENDING && dm.Next_Approver__c != null) {
                OpportunitySalesFlow.notify('Discount flow to approve', dm.Name + ' is waiting for your approval.', dm.Id, dm.Next_Approver__c);
            } else if (old.Status__c == PENDING && (dm.Status__c == APPROVED || dm.Status__c == REJECTED)) {
                OpportunitySalesFlow.notify('Discount flow ' + dm.Status__c.toLowerCase(), dm.Name + ' was ' + dm.Status__c.toLowerCase()
                    + ' by the Financial Controller.' + (dm.Status__c == APPROVED ? ' It can now be made active.' : ''), dm.Id, dm.OwnerId);
            }
        }
    }

    /** Slab changes: refused while the set is with the approver; on an approved set they send it back to Draft. */
    public static void slabsChanged(List<Discount_LineItem__c> records) {
        Set<Id> masters = new Set<Id>();
        for (Discount_LineItem__c item : records) {
            masters.add(item.Discount_Master__c);
        }
        Map<Id, Discount_Master__c> byId = new Map<Id, Discount_Master__c>([
            SELECT Id, Status__c, Active__c FROM Discount_Master__c WHERE Id IN :masters
        ]);
        List<Discount_Master__c> reopen = new List<Discount_Master__c>();
        for (Discount_LineItem__c item : records) {
            Discount_Master__c dm = byId.get(item.Discount_Master__c);
            if (dm == null) {
                continue;
            }
            if (dm.Status__c == PENDING) {
                item.addError('The discount flow is with the Financial Controller; its slabs cannot change until it is approved or recalled.');
            } else if (dm.Status__c == APPROVED) {
                dm.Status__c = DRAFT;
                dm.Active__c = false;
                reopen.add(dm);
            }
        }
        if (!reopen.isEmpty()) {
            update reopen;
        }
    }

    // ------------------------------------------------------------ helpers

    private static Id financialController() {
        return OpportunitySalesFlow.userForRoles(FC_ROLES);
    }

    private static String latestComments(Id targetId) {
        for (ProcessInstanceStep step : [
            SELECT Comments FROM ProcessInstanceStep
            WHERE ProcessInstance.TargetObjectId = :targetId ORDER BY CreatedDate DESC LIMIT 1
        ]) {
            return step.Comments;
        }
        return null;
    }
}