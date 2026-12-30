trigger UnitTrigger on Unit__c (after update) {
    // DLP dates live on the unit; its bookings carry a copy (UnitDlpSync).
    UnitDlpSync.afterUnitUpdate(Trigger.new, Trigger.oldMap);
    // A unit that reached handover without DLP dates starts its DLP when they are entered (BRD QC 13.3).
    Case_DlpIssue.afterUnitUpdate(Trigger.new, Trigger.oldMap);
    // Car parks tied to a unit follow its status (CarParkAllocation).
    CarParkAllocation.followUnits(Trigger.new, Trigger.oldMap);
}