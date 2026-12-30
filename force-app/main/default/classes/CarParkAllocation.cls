/**
 * Which car parks belong to which unit, and which can still be sold.
 *
 * A car park (Parking__c) is tied to a unit through Parking__c.Unit__c, and Allocation__c says how:
 *   Default     it comes with the unit and is never sold on its own;
 *   Additional  the unit's buyer opted for it on top. It is tied to the unit when the cost sheet is
 *               finalised, and set free again if the unit is released.
 * A car park with no unit and status Available (Z0) can be offered as an additional car park.
 *
 * Car parks tied to a unit follow its status (hold, booked, sold, released) through the Unit trigger,
 * so every path that moves a unit (finalise, deposit stage, Sales Order cancellation, SAP inventory)
 * moves its car parks too.
 */
public without sharing class CarParkAllocation {

    public static final String DEFAULT_ALLOCATION = 'Default';
    public static final String ADDITIONAL = 'Additional';

    /**
     * Car parks the buyer of currentUnitId may add: free ones in the project, plus the ones already
     * added to this unit (so a new cost sheet for the same booking can keep them).
     */
    public static List<Parking__c> sellable(Id projectId, Id currentUnitId) {
        String available = parkingStatus('Available');
        return [
            SELECT Id, Name, Material_Code__c, Parking_Type__c, Block__c, Unit__c, Allocation__c, Status__c
            FROM Parking__c
            WHERE (Project__c = :projectId OR Block__r.Project__c = :projectId)
              AND ((Unit__c = null AND Status__c = :available)
                   OR (Unit__c = :currentUnitId AND Unit__c != null AND Allocation__c = :ADDITIONAL))
            ORDER BY Material_Code__c NULLS LAST, Name
            LIMIT 1000
        ];
    }

    /** The default car parks of the given units. */
    public static List<Parking__c> defaultsOf(Set<Id> unitIds) {
        return [
            SELECT Id, Name, Material_Code__c, Parking_Type__c, Unit__c
            FROM Parking__c
            WHERE Unit__c IN :unitIds AND Unit__c != null AND Allocation__c = :DEFAULT_ALLOCATION
            ORDER BY Material_Code__c NULLS LAST, Name
        ];
    }

    /**
     * Whether a car park may go on a new cost sheet for unitId as an additional car park.
     */
    public static Boolean canAdd(Parking__c p, Id unitId) {
        if (p.Unit__c == null) {
            return p.Status__c == parkingStatus('Available');
        }
        return p.Unit__c == unitId && p.Allocation__c == ADDITIONAL;
    }

    /**
     * At finalisation: the cost sheet's additional car parks are tied to its unit and held with it.
     * Additional car parks of that unit that are not on the finalised sheet are set free again.
     */
    public static void attachExtras(Id costSheetId, String unitStatus) {
        Cost_Sheet__c sheet = [SELECT Id, Unit__c FROM Cost_Sheet__c WHERE Id = :costSheetId];
        if (sheet.Unit__c == null) {
            return;
        }
        Set<Id> onSheet = new Set<Id>();
        for (Pricing_Element__c pe : [SELECT Parking__c FROM Pricing_Element__c WHERE Cost_Sheet__c = :costSheetId AND Parking__c != null]) {
            onSheet.add(pe.Parking__c);
        }
        List<Parking__c> changes = new List<Parking__c>();
        for (Parking__c p : [SELECT Id, Unit__c, Allocation__c, Status__c FROM Parking__c
                             WHERE Id IN :onSheet OR (Unit__c = :sheet.Unit__c AND Allocation__c = :ADDITIONAL)]) {
            if (p.Unit__c == sheet.Unit__c && p.Allocation__c == DEFAULT_ALLOCATION) {
                continue; // comes with the unit; its status follows the unit
            }
            if (onSheet.contains(p.Id)) {
                if (p.Unit__c != null && p.Unit__c != sheet.Unit__c) {
                    throw new AuraHandledException('A car park on this cost sheet now belongs to another unit. Generate a new cost sheet.');
                }
                changes.add(new Parking__c(Id = p.Id, Unit__c = sheet.Unit__c, Allocation__c = ADDITIONAL, Status__c = unitStatus));
            } else {
                changes.add(freed(p.Id));
            }
        }
        update changes;
    }

    /**
     * Unit trigger (after update): car parks tied to a unit take its new status. Additional car parks
     * of a unit that becomes available again are set free; default ones stay with the unit.
     */
    public static void followUnits(List<Unit__c> units, Map<Id, Unit__c> oldMap) {
        Map<Id, String> statusByUnit = new Map<Id, String>();
        for (Unit__c u : units) {
            if (u.Status__c != oldMap.get(u.Id).Status__c && String.isNotBlank(u.Status__c)) {
                statusByUnit.put(u.Id, u.Status__c);
            }
        }
        if (statusByUnit.isEmpty()) {
            return;
        }
        List<Parking__c> changes = new List<Parking__c>();
        String unitAvailable = Utility.getPicklistValueByLabel(Unit__c.Status__c, 'Available');
        for (Parking__c p : [SELECT Id, Unit__c, Allocation__c, Status__c FROM Parking__c WHERE Unit__c IN :statusByUnit.keySet()]) {
            String status = statusByUnit.get(p.Unit__c);
            if (p.Allocation__c == ADDITIONAL && status == unitAvailable) {
                changes.add(freed(p.Id));
            } else if (p.Status__c != status) {
                changes.add(new Parking__c(Id = p.Id, Status__c = status));
            }
        }
        update changes;
    }

    /** A car park set free: no unit, no allocation, available to sell. */
    private static Parking__c freed(Id parkingId) {
        Parking__c p = new Parking__c(Id = parkingId);
        p.Unit__c = null;
        p.Allocation__c = null;
        p.Status__c = parkingStatus('Available');
        return p;
    }

    /** Parking__c.Status__c's value for a label, read from the picklist (Utility), so a changed SAP code needs no deploy. */
    private static String parkingStatus(String label) {
        return Utility.getPicklistValueByLabel(Parking__c.Status__c, label);
    }
}