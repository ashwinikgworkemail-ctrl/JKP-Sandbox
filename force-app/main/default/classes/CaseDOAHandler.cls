/* Author          : Nazir_Patel
   Description     : Dedicated handler for Addendum workflow:
                     - Step 1: Verify & Upload Documents (Created ONLY when Sub_Type__c has a value)
                     - Step 2: Compliance notification & Confirm Addendum (Legal)
                     - Step 3: Customer email & Signing (CS)
                     - Step 4: Finance notification (Senior_Accountant_Financial_Accounting) & Auto-Close Case
                     Owner assigned to Opportunity.CS_Member__c (fallback: Executive Customer Service).
*/   
public without sharing class CaseDOAHandler {

    public static final String TASK_VERIFY_DOCS      = 'Verify & Upload Documents';
    public static final String TASK_CONFIRM_ADDENDUM = 'Confirm Addendum';
    public static final String TASK_SIGNING          = 'Signing';

    // Target Finance Role & Fallback Username
    public static final String ROLE_FINANCE_ACCOUNTANT = 'Senior_Accountant_Financial_Accounting';
    // No fallback username: whoever holds ROLE_FINANCE_ACCOUNTANT is used, so this survives that person leaving

    private static Set<Id> processedVerifyCaseIds = new Set<Id>();
    private static Map<String, Id> cachedRoleUsers = new Map<String, Id>();
    private static Id cachedNotificationTypeId     = null;

    public static Boolean isAddendumCase(String caseType) {
        if (String.isBlank(caseType)) return false;
        return caseType == 'Addendum' || 
               caseType == 'Addendum (Adding Co purchaser)' || 
               caseType == 'Addendum (adding a co-purchaser)' || 
               caseType == 'Other Addendum';
    }

    /**
     * Every Addendum sub type now has a lane of its own - Case_AddingCoPurchaser for adding a
     * co-purchaser (BRD ACP 01-08), Case_OtherAddendum for the other six (BRD OAD 01-07) - each
     * with its own checklist, its own three tasks and its own rules.
     *
     * So this class no longer raises anything for an Addendum whose Sub Type is set, which is
     * every one of them: Sub Type is required on the layout. What is left here is the generic
     * chain for a ticket typed Addendum with NO sub type at all, which the flow does not produce.
     * Without this test two engines would act on one ticket and it would get two of every task.
     */
    private static Boolean belongsToTheCoPurchaserLane(Case record) {
        return Case_AddingCoPurchaser.isCoPurchaserAddendum(record.Type, record.Sub_Type__c)
            || Case_OtherAddendum.isOtherAddendum(record.Type, record.Sub_Type__c);
    }

    public static void handleCases(List<Case> newCases) {
        handleCases(newCases, Trigger.isUpdate ? (Map<Id, Case>)Trigger.oldMap : null);
    }

    // =========================================================================
    // 1. ON CASE CREATION / SUB_TYPE UPDATE: Create Verify Task for Addendum
    // =========================================================================
    public static void handleCases(List<Case> newCases, Map<Id, Case> oldMap) {
        Boolean isUpdate = (oldMap != null || (Trigger.isExecuting && Trigger.isUpdate));
        Boolean isInsert = (!isUpdate && (Trigger.isExecuting ? Trigger.isInsert : true));

        Set<Id> oppIds = new Set<Id>();
        Set<Id> caseIdsToCheck = new Set<Id>();

        for (Case c : newCases) {
            if (isAddendumCase(c.Type) && !belongsToTheCoPurchaserLane(c)) {
                if (c.Opportunity__c != null) oppIds.add(c.Opportunity__c);
                if (c.Id != null) caseIdsToCheck.add(c.Id);
            }
        }

        if (caseIdsToCheck.isEmpty() && oppIds.isEmpty()) return;

        Map<Id, Opportunity> oppMap = new Map<Id, Opportunity>();
        if (!oppIds.isEmpty()) {
            oppMap = new Map<Id, Opportunity>([
                SELECT Id, CS_Member__c 
                FROM Opportunity 
                WHERE Id IN :oppIds WITH SYSTEM_MODE
            ]);
        }

        Set<Id> casesWithExistingVerifyTask = new Set<Id>();
        if (!caseIdsToCheck.isEmpty()) {
            for (Task t : [
                SELECT WhatId FROM Task 
                WHERE WhatId IN :caseIdsToCheck AND Subject = :TASK_VERIFY_DOCS
            ]) {
                casesWithExistingVerifyTask.add(t.WhatId);
            }
        }

        List<Task> taskToInsert = new List<Task>();
        Id defaultCsUserId = getUserByRole('Executive Customer Service');

        for (Case c : newCases) {
            if (!isAddendumCase(c.Type) || c.Id == null) continue;
            if (belongsToTheCoPurchaserLane(c)) continue;
            if (processedVerifyCaseIds.contains(c.Id) || casesWithExistingVerifyTask.contains(c.Id)) continue;

            Case oldCase = (oldMap != null) ? oldMap.get(c.Id) : null;

            Id csOwnerId = (c.Opportunity__c != null && oppMap.containsKey(c.Opportunity__c) && oppMap.get(c.Opportunity__c).CS_Member__c != null)
                           ? oppMap.get(c.Opportunity__c).CS_Member__c
                           : (defaultCsUserId != null ? defaultCsUserId : c.OwnerId);

            // ONLY CREATE TASK WHEN Sub_Type__c HAS A VALUE
            Boolean hasSubType = String.isNotBlank(c.Sub_Type__c);
            Boolean shouldCreateTask = hasSubType && (
                isInsert || 
                (oldCase != null && String.isBlank(oldCase.Sub_Type__c))
            );

            if (shouldCreateTask) {
                Task t = new Task();
                t.Subject      = TASK_VERIFY_DOCS;
                t.Status       = 'New';
                t.Description  = 'Sub-Type: ' + c.Sub_Type__c + '\n'
                               + 'Upload clear scanned copies of:\n'
                               + '• Customer Due Diligence Form\n'
                               + '• National Identity Card\n'
                               + '• Passport (if expired: lost affidavit)\n'
                               + '• Customer Risk Profile\n'
                               + '• Anti Money Laundering\n'
                               + '• If Dual Citizen: Dual Citizenship Certification\n'
                               + '• Power of Attorney (if applicable)';
                t.Priority     = 'Medium';
                t.ActivityDate = Date.today().addDays(3);
                t.WhatId       = c.Id;
                t.OwnerId      = csOwnerId;
                taskToInsert.add(t);

                processedVerifyCaseIds.add(c.Id);
                casesWithExistingVerifyTask.add(c.Id);
            }
        }

        if (!taskToInsert.isEmpty()) {
            insert as system taskToInsert;
            for (Task t : taskToInsert) {
                sendBellNotification('New Task Assigned', 'You have been assigned: ' + t.Subject, t.WhatId, t.OwnerId);
            }
        }
    }

    // =========================================================================
    // 2. TASK COMPLETION PIPELINE FOR ADDENDUM (From TaskTrigger)
    // =========================================================================
    public static void handleTaskCompletion(List<Task> updatedTasks, Map<Id, Task> oldMap) {
        List<Task> nextTasksToInsert = new List<Task>();
        Set<Id> parentCaseIds        = new Set<Id>();

        Id defaultCsUserId  = getUserByRole('Executive Customer Service');
        Id legalUserId      = getUserByRole('Head - Legal');
        Id complianceUserId = getUserByRole('Head - Compliance');
        Id financeUserId    = getFinanceUserId(); // Resolves Senior_Accountant_Financial_Accounting or fallback user

        for (Task t : updatedTasks) {
            Task oldT = oldMap != null ? oldMap.get(t.Id) : null;
            Boolean isJustClosed = (t.Status == 'Closed' || t.Status == 'Completed' || t.IsClosed) &&
                                   (oldT != null && oldT.Status != 'Closed' && oldT.Status != 'Completed' && !oldT.IsClosed);

            if (isJustClosed && t.WhatId != null && t.WhatId.getSObjectType() == Case.sObjectType) {
                parentCaseIds.add(t.WhatId);
            }
        }

        if (parentCaseIds.isEmpty()) return;

        Map<Id, Case> caseMap = new Map<Id, Case>([
            SELECT Id, CaseNumber, Type, Sub_Type__c, Status, ContactEmail, Email__c, OwnerId,
                   Opportunity__c, Opportunity__r.Name, Opportunity__r.CS_Member__c 
            FROM Case 
            WHERE Id IN :parentCaseIds WITH SYSTEM_MODE
        ]);

        Map<Id, Set<String>> caseOpenSubjectsMap = new Map<Id, Set<String>>();
        for (Task ot : [
            SELECT WhatId, Subject FROM Task 
            WHERE WhatId IN :caseMap.keySet() 
              AND Status != 'Closed' AND Status != 'Completed'
            WITH SYSTEM_MODE
        ]) {
            if (!caseOpenSubjectsMap.containsKey(ot.WhatId)) {
                caseOpenSubjectsMap.put(ot.WhatId, new Set<String>());
            }
            caseOpenSubjectsMap.get(ot.WhatId).add(ot.Subject);
        }

        List<Case> casesToClose = new List<Case>();
        List<Messaging.SingleEmailMessage> emailsToSend = new List<Messaging.SingleEmailMessage>();

        for (Task t : updatedTasks) {
            Task oldT = oldMap != null ? oldMap.get(t.Id) : null;
            Boolean isJustClosed = (t.Status == 'Closed' || t.Status == 'Completed' || t.IsClosed) &&
                                   (oldT != null && oldT.Status != 'Closed' && oldT.Status != 'Completed' && !oldT.IsClosed);

            if (!isJustClosed || !caseMap.containsKey(t.WhatId)) continue;

            Case parentCase = caseMap.get(t.WhatId);
            if (!isAddendumCase(parentCase.Type)) continue;
            if (belongsToTheCoPurchaserLane(parentCase)) continue;

            Set<String> openSubjects = caseOpenSubjectsMap.containsKey(parentCase.Id) ? caseOpenSubjectsMap.get(parentCase.Id) : new Set<String>();

            Id csOwnerId = (parentCase.Opportunity__r != null && parentCase.Opportunity__r.CS_Member__c != null)
                           ? parentCase.Opportunity__r.CS_Member__c
                           : (defaultCsUserId != null ? defaultCsUserId : parentCase.OwnerId);

            // Step 1 Completed -> Create Confirm Addendum for Legal + Alert Compliance
            if (t.Subject != null && t.Subject.contains(TASK_VERIFY_DOCS)) {
                if (!openSubjects.contains(TASK_CONFIRM_ADDENDUM)) {
                    Task legalTask = new Task();
                    legalTask.Subject      = TASK_CONFIRM_ADDENDUM;
                    legalTask.Status       = 'New';
                    legalTask.Priority     = 'High';
                    legalTask.ActivityDate = Date.today().addDays(2);
                    legalTask.WhatId       = parentCase.Id;
                    legalTask.OwnerId      = legalUserId != null ? legalUserId : parentCase.OwnerId;
                    legalTask.Description  = 'Documents verified. Please review and confirm the Addendum terms for: ' + parentCase.Sub_Type__c;
                    nextTasksToInsert.add(legalTask);
                    openSubjects.add(TASK_CONFIRM_ADDENDUM);

                    if (complianceUserId != null) {
                        sendBellNotification(
                            'Addendum Review Initiated', 
                            'Case #' + parentCase.CaseNumber + ' (' + parentCase.Sub_Type__c + ') has been verified and moved to Legal for Addendum confirmation.', 
                            parentCase.Id, 
                            complianceUserId
                        );
                    }
                }
            }
            // Step 2 Completed -> Email Customer & Create Signing for CS
            else if (t.Subject != null && t.Subject.contains(TASK_CONFIRM_ADDENDUM)) {
                Messaging.SingleEmailMessage mail = buildAddendumCustomerEmail(parentCase);
                if (mail != null) emailsToSend.add(mail);

                if (!openSubjects.contains(TASK_SIGNING)) {
                    Task signTask = new Task();
                    signTask.Subject      = TASK_SIGNING;
                    signTask.Status       = 'New';
                    signTask.Priority     = 'Medium';
                    signTask.ActivityDate = Date.today().addDays(3);
                    signTask.WhatId       = parentCase.Id;
                    signTask.OwnerId      = csOwnerId;
                    signTask.Description = 'Addendum confirmed by Legal. Please facilitate customer signing.';
                    nextTasksToInsert.add(signTask);
                    openSubjects.add(TASK_SIGNING);
                }
            }
            // Step 3 Completed -> Alert Finance & Auto-Close Case
            else if (t.Subject != null && t.Subject.contains(TASK_SIGNING)) {
                if (financeUserId != null) {
                    sendBellNotification(
                        'Addendum Signed - Action Required', 
                        'Signing completed for Addendum Case #' + parentCase.CaseNumber + ' (' + parentCase.Sub_Type__c + '). Please perform necessary finance adjustments / SAP mapping.', 
                        parentCase.Id, 
                        financeUserId
                    );
                }
                casesToClose.add(new Case(Id = parentCase.Id, Status = 'Closed'));
            }
        }

        if (!nextTasksToInsert.isEmpty()) {
            insert as system nextTasksToInsert;
            for (Task nt : nextTasksToInsert) {
                sendBellNotification('New Task Created', 'You have been assigned: ' + nt.Subject, nt.WhatId, nt.OwnerId);
            }
        }

        if (!emailsToSend.isEmpty()) {
            try {
                Messaging.sendEmail(emailsToSend);
            } catch (Exception ex) {
                System.debug('Email send error: ' + ex.getMessage());
            }
        }

        if (!casesToClose.isEmpty()) update casesToClose;
    }

    // =========================================================================
    // 3. FINANCE USER RESOLUTION (by role)
    // =========================================================================
    public static Id getFinanceUserId() {
        return getUserByRole(ROLE_FINANCE_ACCOUNTANT);
    }

    // =========================================================================
    // 4. SAFE USER ROLE QUERY WITH CACHING
    // =========================================================================
    public static Id getUserByRole(String roleName) {
        if (String.isBlank(roleName)) return null;

        if (cachedRoleUsers.containsKey(roleName)) {
            return cachedRoleUsers.get(roleName);
        }

        Id foundUserId = null;
        try {
            List<UserRole> roles = [
                SELECT Id 
                FROM UserRole 
                WHERE Name = :roleName OR DeveloperName = :roleName WITH SYSTEM_MODE
                LIMIT 1
            ];

            if (!roles.isEmpty()) {
                List<User> users = [
                    SELECT Id 
                    FROM User 
                    WHERE UserRoleId = :roles[0].Id 
                      AND IsActive = true WITH SYSTEM_MODE
                    LIMIT 1
                ];
                if (!users.isEmpty()) {
                    foundUserId = users[0].Id;
                }
            }
        } catch (Exception ex) {
            System.debug(LoggingLevel.WARN, 'Could not resolve user for role ' + roleName + ': ' + ex.getMessage());
        }

        cachedRoleUsers.put(roleName, foundUserId);
        return foundUserId;
    }

    // =========================================================================
    // 5. BELL NOTIFICATION SENDER
    // =========================================================================
    public static void sendBellNotification(String title, String body, Id targetId, Id recipientId) {
        if (recipientId == null) return;
        try {
            if (cachedNotificationTypeId == null) {
                CustomNotificationType notifType = [
                    SELECT Id FROM CustomNotificationType 
                    WHERE DeveloperName = 'CaseTransferbellnotification' WITH SYSTEM_MODE
                    LIMIT 1
                ];
                cachedNotificationTypeId = notifType.Id;
            }
            Messaging.CustomNotification notif = new Messaging.CustomNotification();
            notif.setTitle(title);
            notif.setBody(body);
            notif.setNotificationTypeId(cachedNotificationTypeId);
            notif.setTargetId(targetId);
            notif.send(new Set<String>{ String.valueOf(recipientId) });
        } catch (Exception ex) {
            System.debug('Notification error: ' + ex.getMessage());
        }
    }

    // =========================================================================
    // 6. CUSTOMER DRAFT EMAIL BUILDER
    // =========================================================================
    private static Messaging.SingleEmailMessage buildAddendumCustomerEmail(Case c) {
        String targetEmail = String.isNotBlank(c.Email__c) ? c.Email__c : c.ContactEmail;
        if (String.isBlank(targetEmail)) return null;

        Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
        mail.setToAddresses(new List<String>{ targetEmail });
        mail.setSubject('Addendum Document Draft for Review - Case #' + c.CaseNumber);
        mail.setPlainTextBody('Dear Customer,\n\nYour Addendum document draft has been reviewed and finalized by our Legal Department.\n\nWarm regards,\nJohn Keells Properties');
        mail.setSaveAsActivity(false);
        return mail;
    }
}