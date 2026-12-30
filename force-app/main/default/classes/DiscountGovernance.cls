/**
 * Governance of the two project discounts (BRD SW 03), both approved by the Financial Controller
 * (role Financial_Controller_Property_Group) through a standard approval process routed to Next_Approver__c:
 *
 *   Special Discount  - tagged to units with validity dates and a type (% or slash price). Only an Approved one, inside
 *                       its dates, applies to a cost sheet (CostSheetDiscount.specialFor). A unit can be in only one
 *                       at a time: a second one for any of the same days is refused, naming the first. Its units
 *                       cannot change while it is with the approver; once it is approved, only an admin can change or
 *                       delete it or its units.
 *   Discount Master   - the On Spot slab set. It can be made active only once Approved, only one can be active per
 *                       project (a clash is refused naming the active one), and changing a slab of an approved set
 *                       sends it back to Draft (inactive) for approval again. Requests already routed keep the
 *                       slabs they were routed on (Cost_Sheet__c.Approval_Route__c).
 *
 * Who submitted, who decided, when and with which comments is in the standard Approval History of each record.
 */
public without sharing class DiscountGovernance {

    public static final List<String> FC_ROLES = new List<String>{ 'Financial_Controller_Property_Group' };
    private static final String DRAFT = 'Draft';
    private static final String PENDING = 'Pending Approval';
    private static final String APPROVED = 'Approved';
    private static final String REJECTED = 'Rejected';
    /** A special discount that takes its units: approved, or on its way to be. */
    private static final Set<String> TAKES_UNITS = new Set<String>{ PENDING, APPROVED };
    /** The profiles that may still change an approved special discount. */
    private static final Set<String> ADMIN_PROFILES = new Set<String>{ 'System Administrator', 'JKP - Admin' };
    private static final String ADMIN_ONLY = 'This special discount is approved. Only an admin can change it.';
    private static final Integer UNITS_NAMED = 10;

    // ------------------------------------------------------------ Special Discount

    public static void beforeSpecial(List<Special_Discount__c> records, Map<Id, Special_Discount__c> oldMap) {
        if (oldMap != null) {
            guardApprovedSpecial(records, oldMap);
        }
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
                sd.Approved_Date__c = System.now();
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

    /** Once approved, only an admin can change or delete a special discount. */
    public static void guardApprovedSpecial(List<Special_Discount__c> records, Map<Id, Special_Discount__c> oldMap) {
        List<Special_Discount__c> closed = new List<Special_Discount__c>();
        for (Special_Discount__c sd : records) {
            if (oldMap.get(sd.Id).Status__c == APPROVED) {
                closed.add(sd);
            }
        }
        if (closed.isEmpty() || isAdmin()) {
            return;
        }
        for (Special_Discount__c sd : closed) {
            sd.addError(ADMIN_ONLY);
        }
    }

    /** Refuses a second special discount for a unit; tells the approver about a new request, and the owner about the decision. */
    public static void afterSpecial(List<Special_Discount__c> records, Map<Id, Special_Discount__c> oldMap) {
        List<Special_Discount__c> toCheck = new List<Special_Discount__c>();
        for (Special_Discount__c sd : records) {
            Special_Discount__c old = oldMap.get(sd.Id);
            if (TAKES_UNITS.contains(sd.Status__c) && (old.Status__c != sd.Status__c
                    || old.Start_Date__c != sd.Start_Date__c || old.End_Date__c != sd.End_Date__c)) {
                toCheck.add(sd);
            }
        }
        refuseSecondSpecial(toCheck);
        for (Special_Discount__c sd : records) {
            Special_Discount__c old = oldMap.get(sd.Id);
            if (old.Status__c == sd.Status__c || sd.hasErrors()) {
                continue;
            }
            String name = String.isNotBlank(sd.Special_Discount_Name__c) ? sd.Special_Discount_Name__c : sd.Name;
            if (sd.Status__c == PENDING && sd.Next_Approver__c != null) {
                OpportunitySalesFlow.notify('Special discount to approve', name + ' is waiting for your approval.', sd.Id, sd.Next_Approver__c);
            } else if (old.Status__c == PENDING && (sd.Status__c == APPROVED || sd.Status__c == REJECTED)) {
                OpportunitySalesFlow.notify('Special discount ' + sd.Status__c.toLowerCase(), name + ' was ' + sd.Status__c.toLowerCase()
                    + ' by the Financial Controller.', sd.Id, sd.OwnerId);
            }
        }
    }

    /** A special discount's units are fixed while it is with the approver; once it is approved only an admin can change them. */
    public static void guardSpecialUnits(List<Special_Discount_Unit__c> records) {
        Set<Id> parents = new Set<Id>();
        for (Special_Discount_Unit__c u : records) {
            parents.add(u.Special_Discount__c);
        }
        Map<Id, Special_Discount__c> closed = new Map<Id, Special_Discount__c>([
            SELECT Id, Status__c FROM Special_Discount__c WHERE Id IN :parents AND Status__c IN :TAKES_UNITS
        ]);
        if (closed.isEmpty()) {
            return;
        }
        Boolean admin = isAdmin();
        for (Special_Discount_Unit__c u : records) {
            Special_Discount__c parent = closed.get(u.Special_Discount__c);
            if (parent != null && parent.Status__c == PENDING) {
                u.addError('The units of a special discount that is pending approval cannot change. Create a new special discount instead.');
            } else if (parent != null && !admin) {
                u.addError(ADMIN_ONLY);
            }
        }
    }

    /**
     * A unit can be in only one special discount at a time: refuses the saved special discounts, or unit tags, whose
     * units are in another one that is approved or with the approver for any of the same days. Runs after the save, so
     * the tags read here already have the new status, dates and units. A special discount without both dates never
     * applies, so it takes no unit.
     */
    public static void refuseSecondSpecial(List<SObject> records) {
        if (records.isEmpty()) {
            return;
        }
        Map<Id, SObject> saved = new Map<Id, SObject>(records);
        Set<Id> units = new Set<Id>();
        for (Special_Discount_Unit__c tag : [
            SELECT Unit__c FROM Special_Discount_Unit__c
            WHERE Unit__c != null AND (Id IN :saved.keySet() OR Special_Discount__c IN :saved.keySet())
        ]) {
            units.add(tag.Unit__c);
        }
        Map<Id, List<Special_Discount_Unit__c>> tagsByUnit = new Map<Id, List<Special_Discount_Unit__c>>();
        for (Special_Discount_Unit__c tag : [
            SELECT Unit__c, Unit__r.Name, Unit__r.Unit_Name_Code__c, Special_Discount__c, Special_Discount__r.Name,
                   Special_Discount__r.Special_Discount_Name__c, Special_Discount__r.Status__c,
                   Special_Discount__r.Start_Date__c, Special_Discount__r.End_Date__c
            FROM Special_Discount_Unit__c
            WHERE Unit__c IN :units AND Special_Discount__r.Status__c IN :TAKES_UNITS
              AND Special_Discount__r.Start_Date__c != null AND Special_Discount__r.End_Date__c != null
            ORDER BY Unit__r.Unit_Name_Code__c
        ]) {
            if (!tagsByUnit.containsKey(tag.Unit__c)) {
                tagsByUnit.put(tag.Unit__c, new List<Special_Discount_Unit__c>());
            }
            tagsByUnit.get(tag.Unit__c).add(tag);
        }
        // By saved record: the other special discounts, each with the units they have in common
        Map<Id, Map<String, List<String>>> taken = new Map<Id, Map<String, List<String>>>();
        for (List<Special_Discount_Unit__c> tags : tagsByUnit.values()) {
            for (Special_Discount_Unit__c tag : tags) {
                Id mine = saved.containsKey(tag.Id) ? tag.Id : tag.Special_Discount__c;
                if (!saved.containsKey(mine)) {
                    continue;
                }
                for (Special_Discount_Unit__c other : tags) {
                    if (other.Special_Discount__c == tag.Special_Discount__c
                            || !overlaps(tag.Special_Discount__r.Start_Date__c, tag.Special_Discount__r.End_Date__c,
                                         other.Special_Discount__r.Start_Date__c, other.Special_Discount__r.End_Date__c)) {
                        continue;
                    }
                    if (!taken.containsKey(mine)) {
                        taken.put(mine, new Map<String, List<String>>());
                    }
                    String offer = describe(other.Special_Discount__r);
                    if (!taken.get(mine).containsKey(offer)) {
                        taken.get(mine).put(offer, new List<String>());
                    }
                    taken.get(mine).get(offer).add(String.isBlank(tag.Unit__r.Unit_Name_Code__c) ? tag.Unit__r.Name : tag.Unit__r.Unit_Name_Code__c);
                }
            }
        }
        for (Id mine : taken.keySet()) {
            List<String> found = new List<String>();
            for (String offer : taken.get(mine).keySet()) {
                found.add(firstFew(taken.get(mine).get(offer)) + ' in ' + offer);
            }
            saved.get(mine).addError('A unit can be in only one special discount at a time. Already taken on these dates: '
                + String.join(found, '; ') + '. Leave these units out or change the dates.');
        }
    }

    /** 'SD-00002 New Year Offer (approved, 30 Dec 2026 to 31 Mar 2027)' */
    private static String describe(Special_Discount__c sd) {
        return sd.Name + (String.isBlank(sd.Special_Discount_Name__c) ? '' : ' ' + sd.Special_Discount_Name__c)
            + ' (' + sd.Status__c.toLowerCase() + ', ' + CommissionFormat.dateText(sd.Start_Date__c)
            + ' to ' + CommissionFormat.dateText(sd.End_Date__c) + ')';
    }

    private static String firstFew(List<String> units) {
        List<String> named = new List<String>();
        for (Integer i = 0; i < Math.min(units.size(), UNITS_NAMED); i++) {
            named.add(units[i]);
        }
        return String.join(named, ', ') + (units.size() > UNITS_NAMED ? ' and ' + (units.size() - UNITS_NAMED) + ' more' : '');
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
                if (overlaps(dm.Start_Date__c, dm.End_Date__c, other.Start_Date__c, other.End_Date__c)) {
                    dm.Active__c.addError('Another active discount flow of this project, ' + (other.Name == null ? 'in this save' : other.Name)
                        + ', covers the same dates. Change the dates or deactivate it first.');
                    break;
                }
            }
            activeByProject.get(dm.Project__c).add(dm);
        }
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

    private static Boolean isAdmin() {
        return [SELECT COUNT() FROM Profile WHERE Id = :UserInfo.getProfileId() AND Name IN :ADMIN_PROFILES] > 0;
    }

    /** Whether two validity periods share a day; a blank start or end is open-ended. */
    private static Boolean overlaps(Date startA, Date endA, Date startB, Date endB) {
        Boolean aEndsBeforeB = endA != null && startB != null && endA < startB;
        Boolean bEndsBeforeA = endB != null && startA != null && endB < startA;
        return !aEndsBeforeB && !bEndsBeforeA;
    }
}