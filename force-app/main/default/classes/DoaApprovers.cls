/**
 * Works out who a Deed of Assignment approval should go to.
 *
 * BRD DOA 05 sends the approval to Finance and to the CFO. Which people that means is a question
 * about the org chart, not about this code, so the two roles are named in Case Settings and the
 * users are looked up from them when the approval is raised. Someone changing job is then a change
 * of role, not a deployment.
 *
 * Where a role has more than one holder - the CFO role currently has two in the dev sandbox - the
 * one on a John Keells business profile wins over an internal administrator login, so the approval
 * reaches the person who actually does the job rather than whichever test account is oldest.
 *
 * Without sharing because it reads User and UserRole, which the Customer Service officer raising
 * the approval has no reason to be able to see.
 */
public without sharing class DoaApprovers {

    @TestVisible
    private static final String SETTING = 'Default';
    // A business profile, as opposed to System Administrator and the other internal logins.
    private static final String BUSINESS_PROFILE_PREFIX = 'JKP';

    public class Pair {
        public Id finance;
        public Id cfo;
        public Boolean complete {
            get { return finance != null && cfo != null; }
        }
        /** What is missing, for a message someone has to act on. Empty when both were found. */
        public String missing {
            get {
                List<String> gaps = new List<String>();
                if (finance == null) { gaps.add('Finance'); }
                if (cfo == null) { gaps.add('the CFO'); }
                return String.join(gaps, ' and ');
            }
        }
    }

    /** The Finance and CFO approvers named by the roles in Case Settings. */
    public static Pair resolve() {
        Pair found = new Pair();
        Case_Setting__mdt setting = settings();
        if (setting == null) {
            return found;
        }
        Map<String, Id> byRole = holdersOf(new Set<String>{
            setting.Finance_Approver_Role__c, setting.CFO_Approver_Role__c
        });
        found.finance = byRole.get(key(setting.Finance_Approver_Role__c));
        found.cfo = byRole.get(key(setting.CFO_Approver_Role__c));
        return found;
    }

    /**
     * Puts the approvers on the case, so the approval process can route to them and the approval
     * history still names the right people long after somebody changes role.
     * Returns who was found, so the caller can decide whether to submit.
     */
    public static Pair stampOn(Case record) {
        Pair found = resolve();
        record.Finance_Approver__c = found.finance;
        record.CFO_Approver__c = found.cfo;
        return found;
    }

    // One holder per role: a business profile in preference to an internal login, and the
    // longest-standing of those, so the same role always resolves to the same person.
    private static Map<String, Id> holdersOf(Set<String> roles) {
        Map<String, Id> chosen = new Map<String, Id>();
        Set<String> wanted = new Set<String>();
        for (String role : roles) {
            if (String.isNotBlank(role)) {
                wanted.add(role.trim());
            }
        }
        if (wanted.isEmpty()) {
            return chosen;
        }
        // SOQL matches these case-insensitively, so the in-memory check has to as well, or a role
        // spelled differently in the setting would match the query and then be thrown away.
        Set<String> wantedKeys = new Set<String>();
        for (String role : wanted) {
            wantedKeys.add(key(role));
        }
        Map<String, Boolean> chosenIsBusiness = new Map<String, Boolean>();
        for (User person : [
            SELECT Id, UserRole.Name, UserRole.DeveloperName, Profile.Name
            FROM User
            WHERE IsActive = true
              AND (UserRole.Name IN :wanted OR UserRole.DeveloperName IN :wanted)
            WITH SYSTEM_MODE
            ORDER BY CreatedDate ASC
        ]) {
            Boolean isBusiness = person.Profile.Name != null
                && person.Profile.Name.startsWith(BUSINESS_PROFILE_PREFIX);
            // The role may have been named either way round in the setting, so register both.
            for (String name : new List<String>{ person.UserRole.Name, person.UserRole.DeveloperName }) {
                String roleKey = key(name);
                if (roleKey == null || !wantedKeys.contains(roleKey)) {
                    continue;
                }
                Boolean haveBusiness = chosenIsBusiness.get(roleKey) == true;
                if (!chosen.containsKey(roleKey) || (isBusiness && !haveBusiness)) {
                    chosen.put(roleKey, person.Id);
                    chosenIsBusiness.put(roleKey, isBusiness);
                }
            }
        }
        return chosen;
    }

    private static String key(String role) {
        return String.isBlank(role) ? null : role.trim().toLowerCase();
    }

    @TestVisible
    private static Case_Setting__mdt settingForTest;

    private static Case_Setting__mdt settings() {
        if (settingForTest != null) {
            return settingForTest;
        }
        return Case_Setting__mdt.getInstance(SETTING);
    }
}