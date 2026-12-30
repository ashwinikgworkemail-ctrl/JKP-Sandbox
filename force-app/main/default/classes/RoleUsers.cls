// Who holds a role, so that no named user is pinned anywhere in code or in a setting. People leave, change username or
// are deactivated; the role stays, and the work keeps reaching whoever holds it.
//
// Queries run without sharing on purpose: a partner portal user cannot see internal users, yet the approvals, tasks and
// alerts that depend on this must still find them. Nobody holding a role gives null, which every caller copes with
// rather than failing.
public without sharing class RoleUsers {

    // The roles this org routes work by. Confirmed with the user on 2026-11-10 against the people actually in them.
    public static final String CP_EXECUTIVE = 'Executive_Partnerships';
    public static final String CP_MANAGER = 'Manager_Sales_Partnerships';
    public static final String HEAD_OF_SALES = 'Chief_Commercial_Officer';
    public static final String DIRECT_SALES_MANAGER = 'Senior_Manager_Sales';
    public static final String HEAD_OF_MARKETING = 'Head_of_Marketing_Brand_Strategy';
    public static final String FINANCE_ACCOUNTANT = 'Senior_Accountant_Financial_Accounting';

    // One lookup per role per transaction: the same role is asked for several times in one save
    @TestVisible
    private static final Map<String, User> BY_ROLE = new Map<String, User>();

    // The most recently created active internal user holding the role, by its label or its API name. Manager details
    // come with it, since callers that route approvals need them.
    public static User oneOf(String roleName) {
        if (String.isBlank(roleName)) {
            return null;
        }
        String wanted = roleName.trim();
        String key = wanted.toLowerCase();
        if (!BY_ROLE.containsKey(key)) {
            List<User> found = [
                SELECT Id, Name, Username, Email, ManagerId, Manager.IsActive FROM User
                WHERE (UserRole.Name = :wanted OR UserRole.DeveloperName = :wanted)
                    AND IsActive = true AND UserType = 'Standard'
                WITH SYSTEM_MODE
                ORDER BY CreatedDate DESC
                LIMIT 1
            ];
            BY_ROLE.put(key, found.isEmpty() ? null : found[0]);
        }
        return BY_ROLE.get(key);
    }

    public static Id idOf(String roleName) {
        User holder = oneOf(roleName);
        return holder == null ? null : holder.Id;
    }

    public static String emailOf(String roleName) {
        User holder = oneOf(roleName);
        return holder == null ? null : holder.Email;
    }
}