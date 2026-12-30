/**
 * DLP dates live on the UNIT and are pulled onto its bookings.
 *
 * The inspection engineer enters them when Internal QC is completed (ChecklistFormController),
 * and they are saved on the unit, sold or not. QC Requests read them by formula. Bookings keep
 * their own DLP Start / End Date fields because the Customer Portal and support tickets read
 * them there, so this class keeps those copies in step:
 *   - a unit's DLP dates change   -> every booking on the unit except Cancelled ones follows;
 *   - a booking is created on a unit, or moved to another unit -> it takes that unit's dates.
 *
 * Without sharing and system mode throughout: whoever saves the unit (the engineer, through the
 * checklist) is not on the bookings' teams.
 */
public without sharing class UnitDlpSync {

    @TestVisible private static final String STAGE_CANCELLED = 'Cancelled';

    /** Unit after update: push changed DLP dates to the unit's bookings. */
    public static void afterUnitUpdate(List<Unit__c> units, Map<Id, Unit__c> oldMap) {
        Map<Id, Unit__c> changed = new Map<Id, Unit__c>();
        for (Unit__c u : units) {
            Unit__c old = oldMap.get(u.Id);
            if (u.DLP_Start_Date__c != old.DLP_Start_Date__c || u.DLP_End_Date__c != old.DLP_End_Date__c) {
                changed.put(u.Id, u);
            }
        }
        if (changed.isEmpty()) {
            return;
        }
        List<Opportunity> toUpdate = new List<Opportunity>();
        for (Opportunity o : [
            SELECT Id, Unit__c, DLP_Start_Date__c, DLP_End_Date__c
            FROM Opportunity
            WHERE Unit__c IN :changed.keySet() AND StageName != :STAGE_CANCELLED
            WITH SYSTEM_MODE
        ]) {
            Unit__c u = changed.get(o.Unit__c);
            if (o.DLP_Start_Date__c == u.DLP_Start_Date__c && o.DLP_End_Date__c == u.DLP_End_Date__c) {
                continue;
            }
            toUpdate.add(new Opportunity(
                Id = o.Id, DLP_Start_Date__c = u.DLP_Start_Date__c, DLP_End_Date__c = u.DLP_End_Date__c
            ));
        }
        if (toUpdate.isEmpty()) {
            return;
        }
        // Partial success: a booking that cannot be saved (for example a stale filtered lookup on
        // it) must not stop the unit - and the Internal QC sign-off behind it - from saving.
        Database.SaveResult[] results = Database.update(toUpdate, false, AccessLevel.SYSTEM_MODE);
        for (Integer i = 0; i < results.size(); i++) {
            if (!results[i].isSuccess()) {
                System.debug(LoggingLevel.WARN, 'DLP dates not copied to booking ' + toUpdate[i].Id
                    + ': ' + results[i].getErrors()[0].getMessage());
            }
        }
    }

    /**
     * Booking before insert / before update: a booking created on a unit, or moved to another
     * unit, takes that unit's DLP dates. A unit with no DLP dates yet leaves the booking as it is.
     */
    public static void beforeBookingSave(List<Opportunity> bookings, Map<Id, Opportunity> oldMap) {
        Set<Id> unitIds = new Set<Id>();
        List<Opportunity> due = new List<Opportunity>();
        for (Opportunity o : bookings) {
            Opportunity old = oldMap == null ? null : oldMap.get(o.Id);
            if (o.Unit__c != null && (old == null || old.Unit__c != o.Unit__c)) {
                unitIds.add(o.Unit__c);
                due.add(o);
            }
        }
        if (due.isEmpty()) {
            return;
        }
        Map<Id, Unit__c> units = new Map<Id, Unit__c>([
            SELECT Id, DLP_Start_Date__c, DLP_End_Date__c
            FROM Unit__c
            WHERE Id IN :unitIds AND DLP_Start_Date__c != null AND DLP_End_Date__c != null
            WITH SYSTEM_MODE
        ]);
        for (Opportunity o : due) {
            Unit__c u = units.get(o.Unit__c);
            if (u != null) {
                o.DLP_Start_Date__c = u.DLP_Start_Date__c;
                o.DLP_End_Date__c = u.DLP_End_Date__c;
            }
        }
    }
}