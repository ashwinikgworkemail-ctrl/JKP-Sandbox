/**
 * "Change DLP Dates" on a unit (BRD QC 13.3, 13.5, 13.8 and QC 02 rule 16).
 *
 * The QC team overrides a unit's Defect Liability Period dates with a reason, and enters them when a
 * unit reached handover without any. The QC profiles may only read units (they can edit dozens of
 * unit fields, prices among them, so they are not given Edit on the object): this action writes the
 * two dates and the reason, and nothing else, in system mode. Who may do it is the same list as the
 * validation rule DLP_Date_Override_QC_Team_Only - the QC profiles, the admins, and the CS Manager by
 * profile or by the role Manager Customer Service; the rule DLP_Date_Change_Needs_Reason still runs.
 * Saving starts the DLP of a booking waiting at Handover for its dates (UnitTrigger).
 */
public without sharing class DlpUnitDatesController {

    @TestVisible
    private static final Set<String> ALLOWED_PROFILES = new Set<String>{
        'JKP - QA and QC', 'JKP - QA and QC Executive', 'JKP - QA and QC Manager',
        'JKP - Customer Service Manager', 'JKP - Admin', 'System Administrator'
    };
    // The CS Manager is whoever holds this role, whatever their profile: QA gives the CS Manager the plain
    // JKP - Customer Service profile, as it does the CS executives.
    @TestVisible
    private static final String CS_MANAGER_ROLE = 'Manager Customer Service';

    public class UnitDates {
        @AuraEnabled public Id unitId;
        @AuraEnabled public String unitName;
        @AuraEnabled public Date startDate;
        @AuraEnabled public Date endDate;
        @AuraEnabled public String lastReason;
        @AuraEnabled public Boolean firstTime = true;
        @AuraEnabled public Boolean canChange = false;
        @AuraEnabled public String whyNot;
        @AuraEnabled public List<String> bookings = new List<String>();
    }

    @AuraEnabled
    public static UnitDates load(Id unitId) {
        List<Unit__c> found = [
            SELECT Id, Name, Unit_Name_Code__c, DLP_Start_Date__c, DLP_End_Date__c, DLP_Override_Reason__c,
                   (SELECT Name, StageName FROM Opportunities__r WHERE StageName != :Case_DlpIssue.STAGE_CANCELLED
                    ORDER BY CreatedDate DESC LIMIT 5)
            FROM Unit__c WHERE Id = :unitId WITH SYSTEM_MODE LIMIT 1
        ];
        if (found.isEmpty()) {
            throw problem('This unit could not be found.');
        }
        Unit__c unit = found[0];
        UnitDates view = new UnitDates();
        view.unitId = unit.Id;
        view.unitName = String.isNotBlank(unit.Unit_Name_Code__c) ? unit.Unit_Name_Code__c : unit.Name;
        view.startDate = unit.DLP_Start_Date__c;
        view.endDate = unit.DLP_End_Date__c;
        view.lastReason = unit.DLP_Override_Reason__c;
        view.firstTime = unit.DLP_Start_Date__c == null && unit.DLP_End_Date__c == null;
        view.canChange = mayChange();
        if (!view.canChange) {
            view.whyNot = 'Only the QC team or the CS Manager can change a unit\'s DLP dates.';
        }
        for (Opportunity booking : unit.Opportunities__r) {
            view.bookings.add(booking.Name + ' (' + booking.StageName + ')');
        }
        return view;
    }

    @AuraEnabled
    public static UnitDates save(Id unitId, Date startDate, Date endDate, String reason) {
        if (!mayChange()) {
            throw problem('Only the QC team or the CS Manager can change a unit\'s DLP dates.');
        }
        UnitDates before = load(unitId);
        if (startDate == null || endDate == null) {
            throw problem('Enter both the DLP Start Date and the DLP End Date.');
        }
        if (endDate <= startDate) {
            throw problem('The DLP End Date must be after the DLP Start Date.');
        }
        if (startDate == before.startDate && endDate == before.endDate) {
            throw problem('These are the dates the unit already has, so there is nothing to change.');
        }
        String why = reason == null ? '' : reason.normalizeSpace();
        if (!before.firstTime && why.length() < 5) {
            throw problem('Write the reason for this change. Changing dates already set is an override and is '
                + 'kept with the unit\'s history.');
        }
        Unit__c change = new Unit__c(Id = unitId, DLP_Start_Date__c = startDate, DLP_End_Date__c = endDate);
        if (String.isNotBlank(why)) {
            change.DLP_Override_Reason__c = why.left(255);
        }
        try {
            Database.update(change, AccessLevel.SYSTEM_MODE);
        } catch (DmlException e) {
            throw problem(e.getDmlMessage(0));
        }
        return load(unitId);
    }

    private static Boolean mayChange() {
        for (User me : [SELECT Profile.Name, UserRole.Name FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE LIMIT 1]) {
            return (me.Profile != null && ALLOWED_PROFILES.contains(me.Profile.Name))
                || (me.UserRole != null && me.UserRole.Name == CS_MANAGER_ROLE);
        }
        return false;
    }

    private static AuraHandledException problem(String message) {
        AuraHandledException e = new AuraHandledException(message);
        e.setMessage(message);
        return e;
    }
}