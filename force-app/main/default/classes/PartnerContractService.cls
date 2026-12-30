// The agent contracts of a channel partner (master agent), the onboarding chart's "Condition met in 30 days? Yes"
// branch, and the additional contracts of an Exclusive partner (the client's change of December 2026: a partner may
// hold any number of contracts, one per project, several for the same project too). The Contract's Contract Stage
// follows each contract:
//  1. Draft: the CP Manager generates the contract with ReferralAgreementLetter on the partner account, which makes the
//     contract document in CLM (Document Generation, DocGenController) and saves the contract with it (nothing generates
//     a contract automatically: the nightly check, PartnerExclusiveCheckBatch, only tells the CP Manager that a partner
//     qualifies; a contract saved without its document, from the standard New button for example, is refused).
//     The contract is for a project: a partner's first contract for the project of their first lead converted to a
//     customer, or without one, of their first completed site visit (PartnerTemporaryAccess.qualifyingProject); an
//     additional contract, which only an Exclusive partner gets, for the project the CP Manager chooses. Its commission
//     % is the project's channel partner rate in its approved Commission Setup, copied and never edited (the document
//     prints the same %). The document is moved to SharePoint, into the contract's own folder, by
//     ContractDocumentService, and verification and approval tasks go to the CP Manager (the partner account owner's
//     manager) and the Head of Sales. Once both have closed their task (in any order; only the CP Manager's when no
//     Head of Sales is set up), the contract is
//  2. Sent for Signature: the partner gets an email, downloads the contract on the portal (My Contract) and signs it
//     offline. The CP Executive (the contract's owner) then records
//  3. Signed (with the date): the CP Executive gets a task to upload the signed scan; or Not Signed (with the reason):
//     the contract goes back to Draft as its next version and the CP Manager is asked to generate that draft with
//     ReferralAgreementLetter; once it is saved, it goes to verification again;
//  4. Completed: the signed scan is in the contract's Signed Document folder (Documents) and its start and end dates
//     are entered; the contract is Activated and the partner becomes Exclusive (only now: signing alone is not enough).
// Making the partner Exclusive and activating the contract need an administrator (approved partner accounts stay locked
// for other users, and only some profiles may activate contracts): the CP Executive's change publishes a Partner
// Contract Change event, which PartnerContractChangeTrigger applies as the user of its subscriber configuration.
// The email template and term are in the Partner Portal Setting; the people are found by their roles (RoleUsers).
public without sharing class PartnerContractService {
    // Messages this class shows or sends
    @TestVisible private static final String PARTNER_CONTRACT_DRAFT_FILE_TITLE = 'Agent Contract - {0} - Draft {1}';
    @TestVisible private static final String PARTNER_CONTRACT_HEAD_OF_SALES_TEXT = 'The CP Manager verifies this draft too: the contract goes to the partner once you have both closed your tasks.';
    @TestVisible private static final String PARTNER_CONTRACT_ALERT_TITLE = 'Agent contract to verify: {0}';
    @TestVisible private static final String PARTNER_CONTRACT_ALERT_BODY = 'Contract {0} for {1} is ready for your verification. Your task has the details.';
    @TestVisible private static final String PARTNER_CONTRACT_NOT_SIGNED_TEXT = 'The partner did not sign the previous draft: {0}';
    @TestVisible private static final String PARTNER_CONTRACT_SIGNED_COPY_NEEDED = 'Upload the signed and scanned contract to the Signed Document folder of this contract (Documents) before setting it to Completed.';
    @TestVisible private static final String PARTNER_CONTRACT_STAGE_ORDER = 'This contract cannot move from {0} to {1}. After Sent for Signature it becomes Signed or Not Signed, and a Signed contract becomes Completed.';
    @TestVisible private static final String PARTNER_CONTRACT_UPLOAD_SUBJECT = 'Upload the signed agent contract – {0}';
    @TestVisible private static final String PARTNER_CONTRACT_UPLOAD_TEXT = '{0} signed the agent contract on {1}. Upload the signed and scanned copy to the Signed Document folder of contract {2} (Documents), enter the Contract Start Date and Contract End Date, and set the Contract Stage to Completed.';
    @TestVisible private static final String PARTNER_CONTRACT_VERIFICATION_SUBJECT = 'Verify and approve the agent contract – {0}';
    @TestVisible private static final String PARTNER_CONTRACT_NEXT_DRAFT_SUBJECT = 'Generate draft {1} of the agent contract – {0}';
    @TestVisible private static final String PARTNER_CONTRACT_NEXT_DRAFT_TEXT = '{0} did not sign draft {2} of contract {3}: {4}\n\nOpen the partner\'s account, use ReferralAgreementLetter for {5} and save draft {1} with Create Contract. It then goes to you and the Head of Sales for verification again.';
    @TestVisible private static final String PARTNER_CONTRACT_VERIFICATION_TEXT = 'Draft {1} of the exclusive agent contract of {0} ({2}) is in the Contract Generated Document folder of the contract (Documents). Verify it, and close this task when it is approved. The contract goes to the partner for signature on the Partner Portal once every verification task of this draft is closed.';
    // Why a contract cannot be generated (ReferralAgreementLetter), or a generated one cannot be changed
    @TestVisible private static final String PARTNER_CONTRACT_USE_REFERRAL = 'Generate agent contracts with the ReferralAgreementLetter button on the partner\'s account: it makes the contract document and saves the contract with it.';
    @TestVisible private static final String PARTNER_CONTRACT_ONLY_PARTNERS = 'Agent contracts are generated for channel partner accounts only.';
    @TestVisible private static final String PARTNER_CONTRACT_ONLY_CP_MANAGER = 'Only the CP Manager can generate a contract for a channel partner.';
    @TestVisible private static final String PARTNER_CONTRACT_FOR_THE_HEAD = '{0} is an executive of {1}. Contracts are generated for the channel partner, {1}.';
    @TestVisible private static final String PARTNER_CONTRACT_NO_ACCESS = '{0} is {1}, so no contract can be generated.';
    @TestVisible private static final String PARTNER_CONTRACT_NOT_APPROVED = '{0} is not an approved channel partner yet, so no contract can be generated.';
    @TestVisible private static final String PARTNER_CONTRACT_NOT_ELIGIBLE = '{0} cannot get a contract yet. The first contract is generated once the partner has met the conditions of their temporary access (a lead converted to a customer, or the site visits).';
    @TestVisible private static final String PARTNER_CONTRACT_ADDITIONAL_NEEDS_EXCLUSIVE = '{0} already has a contract. Additional contracts can be generated only once the partner is Exclusive, that is once their first contract is signed and the signed copy is uploaded.';
    @TestVisible private static final String PARTNER_CONTRACT_CHOOSE_PROJECT = 'Choose the project this contract is for.';
    @TestVisible private static final String PARTNER_CONTRACT_FIRST_PROJECT = 'The first contract of {0} is for {1}, the project of their first {2}. Leave Project empty, or choose {1}.';
    @TestVisible private static final String PARTNER_CONTRACT_NO_COMMISSION = '{0} has no approved channel partner commission in force today (Commission Setup: the CP External rate, as a percentage), so the contract\'s commission % cannot be filled in. Set it up before generating the contract.';
    @TestVisible private static final String PARTNER_CONTRACT_PROJECT_LOCKED = 'The project is set when the contract is generated and cannot be changed. Generate a new contract for another project.';
    @TestVisible private static final String PARTNER_CONTRACT_COMMISSION_LOCKED = 'The commission % is taken from the project\'s Commission Setup when the contract is generated and cannot be changed.';


    public static final String DRAFT = 'Draft';
    public static final String SENT = 'Sent for Signature';
    public static final String SIGNED = 'Signed';
    public static final String NOT_SIGNED = 'Not Signed';
    public static final String COMPLETED = 'Completed';

    // The standard Contract Status for each step
    private static final String STATUS_DRAFT = 'Draft';
    private static final String STATUS_IN_APPROVAL = 'In Approval Process';
    private static final String STATUS_ACTIVATED = 'Activated';

    // The stages the CP Executive may move a contract to, from each stage
    private static final Map<String, Set<String>> NEXT_STAGES = new Map<String, Set<String>>{
        SENT => new Set<String>{ SIGNED, NOT_SIGNED },
        SIGNED => new Set<String>{ COMPLETED }
    };

    // Set while this class moves contracts itself (a new draft, sending for signature)
    private static Boolean movingContracts = false;

    @TestVisible
    private static Partner_Portal_Setting__mdt setting {
        get {
            if (setting == null) {
                setting = Partner_Portal_Setting__mdt.getInstance('Default');
            }
            return setting;
        }
        set;
    }

    public class ContractException extends Exception {}

    // =====================================================================================================
    // 1. DRAFT
    // =====================================================================================================

    // The commission designation of a channel partner, and the values the commission configuration uses
    private static final String CP_EXTERNAL = 'CP_External';
    private static final String CONFIG_APPROVED = 'Approved';
    private static final String RATE_FLAT = 'Flat';

    // Whether each contract of the insert being saved was generated here (in the order of Trigger.new): set before the
    // insert, read after it. A partial insert that Salesforce retries runs the before trigger again, which sets it anew.
    private static List<Boolean> generatedInInsert;

    // A generated contract (ReferralAgreementLetter, saveGeneratedDraft): a new contract on a channel partner account that
    // is a draft (Contract Stage Draft, its default, or blank) without a draft version yet is a new agent contract, made by
    // the rules of the client's change (December 2026):
    //  - it carries its contract document from CLM (Draft_Document_Id__c, the generated file); one saved without it (the
    //    standard New button) is refused, as the document is only made by ReferralAgreementLetter;
    //  - only the CP Manager (the role, or the partner account owner's manager) or an administrator generates one, for a
    //    channel head (not an executive) whose access is open;
    //  - a partner's first contract once they met the conditions of their temporary access (or are Exclusive), for the
    //    project of their first conversion, else of their first site visit; any further contract only once they are
    //    Exclusive, for the project the CP Manager chooses (any number, the same project again too);
    //  - the commission % is the project's channel partner rate in force today, copied and never edited.
    // A contract entered as it is (signed or completed already, or a draft with its version) is saved as it is, as before.
    public static void beforeInsert(List<Contract> contracts) {
        generatedInInsert = new List<Boolean>();
        Set<Id> accountIds = new Set<Id>();
        for (Contract record : contracts) {
            generatedInInsert.add(false);
            if (isGeneration(record)) {
                accountIds.add(record.AccountId);
            }
        }
        if (accountIds.isEmpty()) {
            return;
        }
        Id partnerType = partnerRecordTypeId();
        Map<Id, Account> partners = partnerType == null ? new Map<Id, Account>() : new Map<Id, Account>([
            SELECT Id, Name, OwnerId, Owner.ManagerId, Partner_Type__c, Channel_Head__c, Channel_Head__r.Name,
                Temporary_Access_Start_Date__c, Temporary_Access_End_Date__c
            FROM Account WHERE Id IN :accountIds AND RecordTypeId = :partnerType WITH SYSTEM_MODE
        ]);
        if (partners.isEmpty()) {
            return;
        }
        Set<Id> withContract = new Set<Id>();
        for (Contract existing : [SELECT AccountId FROM Contract WHERE AccountId IN :partners.keySet() WITH SYSTEM_MODE]) {
            withContract.add(existing.AccountId);
        }
        Boolean administrator = runningUserIsAdministrator();
        Boolean cpManager = RoleUsers.CP_MANAGER.equalsIgnoreCase(runningUserRole());

        // The project of each contract, and why it could not be generated
        Map<Integer, Id> projectByIndex = new Map<Integer, Id>();
        Map<Integer, String> errorByIndex = new Map<Integer, String>();
        // A temporary partner's first contract chosen for another project than the rule's: named once projects are read
        Map<Integer, PartnerTemporaryAccess.QualifyingProject> wrongFirstProject = new Map<Integer, PartnerTemporaryAccess.QualifyingProject>();
        Map<Id, PartnerTemporaryAccess.QualifyingProject> firstProjects = new Map<Id, PartnerTemporaryAccess.QualifyingProject>();
        Set<Id> projectIds = new Set<Id>();
        for (Integer i = 0; i < contracts.size(); i++) {
            Contract record = contracts[i];
            Account partner = isGeneration(record) ? partners.get(record.AccountId) : null;
            if (partner == null) {
                continue;
            }
            generatedInInsert[i] = true;
            String error;
            Id projectId = record.Project__c;
            if (!checkingOnly && String.isBlank(record.Draft_Document_Id__c)) {
                error = PARTNER_CONTRACT_USE_REFERRAL;
            } else if (!administrator && !cpManager && partner.Owner.ManagerId != UserInfo.getUserId()) {
                error = PARTNER_CONTRACT_ONLY_CP_MANAGER;
            } else if (partner.Channel_Head__c != null) {
                error = String.format(PARTNER_CONTRACT_FOR_THE_HEAD, new List<Object>{ partner.Name, partner.Channel_Head__r.Name });
            } else if (PartnerTemporaryAccess.isClosed(partner.Partner_Type__c)) {
                error = String.format(PARTNER_CONTRACT_NO_ACCESS, new List<Object>{ partner.Name, partner.Partner_Type__c });
            } else if (partner.Partner_Type__c != PartnerTemporaryAccess.TEMPORARY && partner.Partner_Type__c != PartnerTemporaryAccess.EXCLUSIVE) {
                error = String.format(PARTNER_CONTRACT_NOT_APPROVED, new List<Object>{ partner.Name });
            } else if (withContract.contains(partner.Id)) {
                // An additional contract
                if (partner.Partner_Type__c != PartnerTemporaryAccess.EXCLUSIVE) {
                    error = String.format(PARTNER_CONTRACT_ADDITIONAL_NEEDS_EXCLUSIVE, new List<Object>{ partner.Name });
                } else if (projectId == null) {
                    error = PARTNER_CONTRACT_CHOOSE_PROJECT;
                }
            } else {
                // The first contract
                Boolean exclusive = partner.Partner_Type__c == PartnerTemporaryAccess.EXCLUSIVE;
                if (!exclusive && !PartnerTemporaryAccess.metConditions(partner)) {
                    error = String.format(PARTNER_CONTRACT_NOT_ELIGIBLE, new List<Object>{ partner.Name });
                } else {
                    if (!firstProjects.containsKey(partner.Id)) {
                        firstProjects.put(partner.Id, PartnerTemporaryAccess.qualifyingProject(partner));
                    }
                    PartnerTemporaryAccess.QualifyingProject first = firstProjects.get(partner.Id);
                    if (first != null && projectId == null) {
                        projectId = first.projectId;
                    } else if (first != null && projectId != first.projectId && !exclusive) {
                        // The rule decides the project of a temporary partner's first contract; an Exclusive partner
                        // without any contract yet (made Exclusive before contracts had projects) may get any project
                        wrongFirstProject.put(i, first);
                        error = PARTNER_CONTRACT_FIRST_PROJECT;
                    } else if (projectId == null) {
                        error = PARTNER_CONTRACT_CHOOSE_PROJECT;
                    }
                }
            }
            if (error == null) {
                // A second contract in the same save is an additional one
                withContract.add(partner.Id);
                projectByIndex.put(i, projectId);
                projectIds.add(projectId);
            } else {
                errorByIndex.put(i, error);
                if (wrongFirstProject.containsKey(i)) {
                    projectIds.add(wrongFirstProject.get(i).projectId);
                }
            }
        }

        Map<Id, Project__c> projects = new Map<Id, Project__c>([SELECT Id, Name FROM Project__c WHERE Id IN :projectIds WITH SYSTEM_MODE]);
        Map<Id, Commission_Rate__c> commissionByProject = partnerCommissionOf(projectIds, PartnerTemporaryAccess.today());
        Map<Id, Id> contactByAccount = primaryContacts(partners.keySet());
        Id executive = userByRole(roleCpExecutive);
        Integer term = setting == null || setting.Contract_Term_Months__c == null ? null : setting.Contract_Term_Months__c.intValue();
        for (Integer i = 0; i < contracts.size(); i++) {
            Contract record = contracts[i];
            String error = errorByIndex.get(i);
            if (wrongFirstProject.containsKey(i)) {
                PartnerTemporaryAccess.QualifyingProject first = wrongFirstProject.get(i);
                Project__c project = projects.get(first.projectId);
                error = String.format(PARTNER_CONTRACT_FIRST_PROJECT, new List<Object>{
                    partners.get(record.AccountId).Name, project == null ? String.valueOf(first.projectId) : project.Name, first.reason
                });
            }
            if (error != null) {
                record.addError(error);
                continue;
            }
            if (!projectByIndex.containsKey(i)) {
                continue;
            }
            Id projectId = projectByIndex.get(i);
            Commission_Rate__c rate = commissionByProject.get(projectId);
            if (rate == null) {
                Project__c project = projects.get(projectId);
                record.addError(String.format(PARTNER_CONTRACT_NO_COMMISSION, new List<Object>{ project == null ? String.valueOf(projectId) : project.Name }));
                continue;
            }
            Account partner = partners.get(record.AccountId);
            record.Project__c = projectId;
            record.Commission_Current_Rate__c = rate.Current_Rate__c;
            record.Commission_Exceed_Rate__c = rate.Exceed_Rate__c;
            record.Status = STATUS_DRAFT;
            record.Contract_Stage__c = DRAFT;
            record.Draft_Version__c = 1;
            record.OwnerId = executive != null ? executive : partner.OwnerId;
            if (record.StartDate == null) {
                record.StartDate = Date.today();
            }
            if (record.ContractTerm == null) {
                record.ContractTerm = term;
            }
            if (record.CustomerSignedId == null) {
                record.CustomerSignedId = contactByAccount.get(partner.Id);
            }
        }
    }

    // A new draft without a version: what ReferralAgreementLetter (and the standard New button) saves
    private static Boolean isGeneration(Contract record) {
        return record.AccountId != null && record.Draft_Version__c == null
            && (String.isBlank(record.Contract_Stage__c) || record.Contract_Stage__c == DRAFT);
    }

    // The contracts generated by this insert get their verification tasks (and the CP Manager and the Head of Sales
    // their alerts); their folders and draft PDF follow (ContractDocumentService)
    public static void afterInsert(List<Contract> contracts) {
        List<Boolean> generated = generatedInInsert;
        generatedInInsert = null;
        if (generated == null || generated.size() != contracts.size()) {
            return;
        }
        List<Contract> drafts = new List<Contract>();
        for (Integer i = 0; i < contracts.size(); i++) {
            if (generated[i] && contracts[i].Contract_Stage__c == DRAFT) {
                drafts.add(new Contract(Id = contracts[i].Id));
            }
        }
        if (drafts.isEmpty()) {
            return;
        }
        prepareForVerification(drafts, new Map<Id, String>());
    }

    // The channel partner (CP External) rate of each project's approved commission configuration in force on the day,
    // when it is a percentage: the commission % a contract for the project gets. The newest configuration when more
    // than one is in force.
    public static Map<Id, Commission_Rate__c> partnerCommissionOf(Set<Id> projectIds, Date onDay) {
        Map<Id, Commission_Rate__c> byProject = new Map<Id, Commission_Rate__c>();
        if (projectIds == null || projectIds.isEmpty()) {
            return byProject;
        }
        for (Commission_Rate__c rate : [
            SELECT Config__r.Project__c, Rate_Type__c, Current_Rate__c, Exceed_Rate__c
            FROM Commission_Rate__c
            WHERE Config__r.Project__c IN :projectIds AND Config__r.Status__c = :CONFIG_APPROVED
                AND Config__r.Start_Date__c <= :onDay AND (Config__r.End_Date__c = null OR Config__r.End_Date__c >= :onDay)
                AND Designation__c = :CP_EXTERNAL AND Active__c = true
            WITH SYSTEM_MODE
            ORDER BY Config__r.Start_Date__c DESC, Config__r.CreatedDate DESC, CreatedDate DESC
        ]) {
            Id projectId = rate.Config__r.Project__c;
            if (!byProject.containsKey(projectId) && rate.Rate_Type__c != RATE_FLAT && rate.Current_Rate__c != null) {
                byProject.put(projectId, rate);
            }
        }
        return byProject;
    }

    // The record type of channel partner accounts (the Partner Registration Setting's, else Channel Partner)
    private static Id partnerRecordTypeId() {
        Id recordTypeId = partnerPortalRegistrationController.partnerRecordTypeId();
        if (recordTypeId == null) {
            Schema.RecordTypeInfo info = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName().get('Channel_Partner');
            recordTypeId = info == null ? null : info.getRecordTypeId();
        }
        return recordTypeId;
    }

    private static Boolean runningUserIsAdministrator() {
        return [
            SELECT COUNT() FROM PermissionSetAssignment
            WHERE AssigneeId = :UserInfo.getUserId() AND PermissionSet.PermissionsModifyAllData = true
            WITH SYSTEM_MODE
        ] > 0;
    }

    private static String runningUserRole() {
        List<User> users = [SELECT UserRole.DeveloperName FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE];
        return users.isEmpty() || users[0].UserRole == null ? '' : users[0].UserRole.DeveloperName;
    }

    // The verification tasks of each contract's draft; reasons: why the partner did not sign the last draft
    private static void prepareForVerification(List<Contract> contracts, Map<Id, String> reasons) {
        Map<Id, Contract> current = new Map<Id, Contract>([
            SELECT Id, ContractNumber, AccountId, Account.Name, Account.OwnerId, OwnerId, Draft_Version__c, CustomerSignedId
            FROM Contract WHERE Id IN :new Map<Id, Contract>(contracts).keySet() WITH SYSTEM_MODE
        ]);
        Map<Id, Id> managerByOwner = activeManagersOf(current.values());
        Id headOfSales = userByRole(roleHeadOfSales);

        List<Task> tasks = new List<Task>();
        List<Contract> withTasks = new List<Contract>();
        // Who is told about each draft: the same people its tasks go to
        Map<Id, Set<Id>> verifiersByContract = new Map<Id, Set<Id>>();
        for (Contract record : current.values()) {
            String draftText = String.format(PARTNER_CONTRACT_VERIFICATION_TEXT, new List<Object>{
                record.Account.Name, String.valueOf(record.Draft_Version__c == null ? 1 : record.Draft_Version__c.intValue()), record.ContractNumber
            });
            if (String.isNotBlank(reasons.get(record.Id))) {
                draftText += '\n\n' + String.format(PARTNER_CONTRACT_NOT_SIGNED_TEXT, new List<Object>{ reasons.get(record.Id) });
            }
            Id manager = managerByOwner.get(record.Account.OwnerId);
            Id verifier = manager != null ? manager : record.Account.OwnerId;
            tasks.add(verificationTask(record, verifier, draftText));
            Set<Id> verifiers = new Set<Id>{ verifier };
            if (headOfSales != null) {
                tasks.add(verificationTask(record, headOfSales, draftText + '\n\n' + PARTNER_CONTRACT_HEAD_OF_SALES_TEXT));
                verifiers.add(headOfSales);
            }
            verifiersByContract.put(record.Id, verifiers);
            withTasks.add(record);
        }
        Database.insert(tasks, AccessLevel.SYSTEM_MODE);
        notifyVerifiers(current, verifiersByContract);

        List<Contract> updates = new List<Contract>();
        Integer next = 0;
        for (Contract record : withTasks) {
            Contract change = new Contract(Id = record.Id);
            change.Verification_Task_Id__c = tasks[next++].Id;
            change.Head_Of_Sales_Task_Id__c = headOfSales != null ? tasks[next++].Id : null;
            updates.add(change);
        }
        move(updates);
    }

    // The notifications written and sent (for tests)
    @TestVisible private static Integer notificationsSent = 0;

    // The Custom Notification Type the alerts go out on. It is an API name, not something the business changes, so it
    // lives here rather than in a setting.
    @TestVisible private static final String CONTRACT_NOTIFICATION_TYPE = 'Partner_Contract_Alert';

    // The roles the contract's people hold. No named user is pinned anywhere: whoever holds the role today gets the
    // contract, the task and the alert, so none of it breaks when somebody leaves or their username changes.
    @TestVisible private static String roleCpExecutive = RoleUsers.CP_EXECUTIVE;
    @TestVisible private static String roleHeadOfSales = RoleUsers.HEAD_OF_SALES;

    // The CP Manager and the Head of Sales are told in Salesforce that a draft is waiting for them; their tasks carry
    // the detail. They are internal users, so the platform's own bell reaches them. A notification that cannot be sent
    // is logged: it must never undo the contract or its tasks.
    private static void notifyVerifiers(Map<Id, Contract> byId, Map<Id, Set<Id>> verifiersByContract) {
        if (verifiersByContract.isEmpty()) {
            return;
        }
        List<CustomNotificationType> types = [
            SELECT Id FROM CustomNotificationType WHERE DeveloperName = :CONTRACT_NOTIFICATION_TYPE WITH SYSTEM_MODE LIMIT 1
        ];
        if (types.isEmpty()) {
            System.debug(LoggingLevel.ERROR, 'Contract notification type not found: ' + CONTRACT_NOTIFICATION_TYPE);
            return;
        }
        for (Id contractId : verifiersByContract.keySet()) {
            Contract record = byId.get(contractId);
            Set<String> recipients = new Set<String>();
            for (Id userId : verifiersByContract.get(contractId)) {
                if (userId != null) {
                    recipients.add(String.valueOf(userId));
                }
            }
            if (record == null || recipients.isEmpty()) {
                continue;
            }
            try {
                Messaging.CustomNotification notification = new Messaging.CustomNotification();
                notification.setNotificationTypeId(types[0].Id);
                notification.setTargetId(contractId);
                notification.setTitle(String.format(PARTNER_CONTRACT_ALERT_TITLE, new List<Object>{ record.Account.Name }));
                notification.setBody(String.format(PARTNER_CONTRACT_ALERT_BODY,
                    new List<Object>{ record.ContractNumber, record.Account.Name }));
                notification.send(recipients);
                notificationsSent += recipients.size();
            } catch (Exception e) {
                System.debug(LoggingLevel.ERROR, 'Contract verification notification not sent for ' + contractId + ': ' + e.getMessage());
            }
        }
    }

    private static Task verificationTask(Contract record, Id ownerId, String description) {
        return new Task(
            WhatId = record.Id,
            OwnerId = ownerId,
            Subject = String.format(PARTNER_CONTRACT_VERIFICATION_SUBJECT, new List<Object>{ record.Account.Name }),
            Description = description,
            Status = 'Not Started',
            Priority = 'High',
            ActivityDate = Date.today().addDays(2)
        );
    }

    // The name a draft gets in the contract's Contract Generated Document folder: "Agent Contract - <Partner> - Draft 2.pdf"
    public static String draftFileName(String accountName, Decimal version) {
        return String.format(PARTNER_CONTRACT_DRAFT_FILE_TITLE, new List<Object>{
            accountName, String.valueOf(version == null ? 1 : version.intValue())
        }) + '.pdf';
    }

    // =====================================================================================================
    // GENERATING: ReferralAgreementLetter on the partner account (DocGenController)
    // =====================================================================================================

    // What generating a contract document for this account and project leads to: a new contract (by the rules of
    // beforeInsert, which give its project and commission %), or the next draft of the partner's contract for the project
    // that was not signed (contractId). The document prints this commission %.
    public class Generation {
        public Id contractId;
        public Id projectId;
        public Decimal commission;
        public Integer version;
    }

    // Set while checkGeneration tries the rules on a contract that is not saved: its document is not made yet
    private static Boolean checkingOnly = false;

    // Refuses (ContractException, with the reason the CP Manager sees) what cannot be generated, before the document is made
    public static Generation checkGeneration(Id accountId, Id projectId) {
        Generation generation = new Generation();
        Contract waiting = waitingForNextDraft(accountId, projectId);
        if (waiting != null) {
            String error = nextDraftError(waiting);
            if (error != null) {
                throw new ContractException(error);
            }
            generation.contractId = waiting.Id;
            generation.projectId = waiting.Project__c;
            generation.commission = waiting.Commission_Current_Rate__c;
            generation.version = waiting.Draft_Version__c.intValue();
            return generation;
        }
        Contract probe = new Contract(AccountId = accountId, Project__c = projectId, Status = STATUS_DRAFT);
        Boolean wasChecking = checkingOnly;
        List<Boolean> generated;
        checkingOnly = true;
        try {
            beforeInsert(new List<Contract>{ probe });
            generated = generatedInInsert;
        } finally {
            checkingOnly = wasChecking;
            generatedInInsert = null;
        }
        if (probe.hasErrors()) {
            throw new ContractException(probe.getErrors()[0].getMessage());
        }
        if (generated == null || generated.isEmpty() || !generated[0]) {
            throw new ContractException(PARTNER_CONTRACT_ONLY_PARTNERS);
        }
        generation.projectId = probe.Project__c;
        generation.commission = probe.Commission_Current_Rate__c;
        generation.version = 1;
        return generation;
    }

    // Saves the generated document (the ContentDocument of the CLM file): a new contract with it as its first draft, or
    // the next draft of the contract waiting for one. Either goes to verification; ContractDocumentService moves the file
    // to the contract's Contract Generated Document folder in SharePoint.
    public static Contract saveGeneratedDraft(Id accountId, Id projectId, Id documentId) {
        if (documentId == null) {
            throw new ContractException(PARTNER_CONTRACT_USE_REFERRAL);
        }
        Generation generation = checkGeneration(accountId, projectId);
        Id contractId = generation.contractId;
        if (contractId != null) {
            attachNextDraft(contractId, documentId);
        } else {
            Contract record = new Contract(AccountId = accountId, Project__c = generation.projectId, Status = STATUS_DRAFT,
                Draft_Document_Id__c = documentId);
            Database.insert(record, AccessLevel.SYSTEM_MODE);
            contractId = record.Id;
        }
        return [
            SELECT Id, ContractNumber, Draft_Version__c, Project__r.Name FROM Contract WHERE Id = :contractId WITH SYSTEM_MODE
        ];
    }

    // The partner's contract for the project that is back in Draft after Not Signed and waits for its next draft
    private static Contract waitingForNextDraft(Id accountId, Id projectId) {
        if (accountId == null) {
            return null;
        }
        List<Contract> waiting = [
            SELECT Id, Project__c, Commission_Current_Rate__c, Draft_Version__c, Account.OwnerId, Account.Owner.ManagerId,
                Account.Partner_Type__c, Account.Name
            FROM Contract
            WHERE AccountId = :accountId AND Project__c = :projectId AND Contract_Stage__c = :DRAFT AND Draft_Version__c > 1
                AND Draft_Document_Id__c = null
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC
            LIMIT 1
        ];
        return waiting.isEmpty() ? null : waiting[0];
    }

    // Who may generate the next draft: the CP Manager (the role, or the partner account owner's manager) or an
    // administrator, while the partner's access is open
    private static String nextDraftError(Contract waiting) {
        if (!runningUserIsAdministrator() && !RoleUsers.CP_MANAGER.equalsIgnoreCase(runningUserRole())
                && waiting.Account.Owner.ManagerId != UserInfo.getUserId()) {
            return PARTNER_CONTRACT_ONLY_CP_MANAGER;
        }
        if (PartnerTemporaryAccess.isClosed(waiting.Account.Partner_Type__c)) {
            return String.format(PARTNER_CONTRACT_NO_ACCESS, new List<Object>{ waiting.Account.Name, waiting.Account.Partner_Type__c });
        }
        return null;
    }

    // The next draft is saved: it goes to verification (with why the partner did not sign the last one), the CP
    // Manager's task to generate it is closed, and the file moves to SharePoint
    private static void attachNextDraft(Id contractId, Id documentId) {
        Contract record = [SELECT Id, Not_Signed_Reason__c FROM Contract WHERE Id = :contractId WITH SYSTEM_MODE];
        move(new List<Contract>{ new Contract(Id = contractId, Draft_Document_Id__c = documentId) });
        prepareForVerification(new List<Contract>{ new Contract(Id = contractId) },
            new Map<Id, String>{ contractId => record.Not_Signed_Reason__c });
        List<Task> asked = [
            SELECT Id FROM Task WHERE WhatId = :contractId AND IsClosed = false AND Subject LIKE 'Generate draft %' WITH SYSTEM_MODE
        ];
        for (Task task : asked) {
            task.Status = 'Completed';
        }
        Database.update(asked, false, AccessLevel.SYSTEM_MODE);
        ContractDocumentService.startJob(new Set<Id>{ contractId });
    }

    // =====================================================================================================
    // 2. VERIFIED: SENT FOR SIGNATURE (PartnerContractTaskTrigger)
    // =====================================================================================================

    // A verification task of a draft was closed: once the CP Manager's and the Head of Sales' tasks are both closed (in
    // any order), the contract is Sent for Signature and the partner is told it is on the portal
    public static void verificationTasksClosed(List<Task> tasks, Map<Id, Task> oldTasks) {
        Set<String> closedIds = new Set<String>();
        for (Task record : tasks) {
            Task before = oldTasks == null ? null : oldTasks.get(record.Id);
            if (record.Status == 'Completed' && (before == null || before.Status != 'Completed') && record.WhatId != null
                    && record.WhatId.getSObjectType() == Contract.SObjectType) {
                closedIds.add(record.Id);
            }
        }
        if (closedIds.isEmpty()) {
            return;
        }
        List<Contract> drafts = [
            SELECT Id, CustomerSignedId, Verification_Task_Id__c, Head_Of_Sales_Task_Id__c, Draft_Document_Id__c FROM Contract
            WHERE (Verification_Task_Id__c IN :closedIds OR Head_Of_Sales_Task_Id__c IN :closedIds) AND Contract_Stage__c = :DRAFT
            WITH SYSTEM_MODE
        ];
        sendWhenReady(drafts);
    }

    // Draft contracts whose draft PDF has just been saved (ContractDocumentService): sent for signature when their
    // verification tasks are already closed
    public static void sendVerifiedForSignature(Set<Id> contractIds) {
        if (contractIds == null || contractIds.isEmpty()) {
            return;
        }
        sendWhenReady([
            SELECT Id, CustomerSignedId, Verification_Task_Id__c, Head_Of_Sales_Task_Id__c, Draft_Document_Id__c FROM Contract
            WHERE Id IN :contractIds AND Contract_Stage__c = :DRAFT AND Verification_Task_Id__c != null
            WITH SYSTEM_MODE
        ]);
    }

    // A draft contract goes to Sent for Signature once its verification tasks are all closed and its draft is in
    // SharePoint (Draft_Document_Id__c names its Sub Document). While the generated document is still in Salesforce Files
    // (a ContentDocument Id) it waits in Draft: the job that moves it is started again, and sends it once it is moved.
    private static void sendWhenReady(List<Contract> drafts) {
        if (drafts.isEmpty()) {
            return;
        }
        Set<String> taskIds = new Set<String>();
        for (Contract record : drafts) {
            taskIds.add(record.Verification_Task_Id__c);
            taskIds.add(record.Head_Of_Sales_Task_Id__c);
        }
        Set<String> completedIds = new Set<String>();
        for (Task record : [SELECT Id FROM Task WHERE Id IN :taskIds AND Status = 'Completed' WITH SYSTEM_MODE]) {
            completedIds.add(record.Id);
        }
        List<Contract> verified = new List<Contract>();
        List<Contract> forSignature = new List<Contract>();
        Set<Id> waitingForPdf = new Set<Id>();
        for (Contract record : drafts) {
            Boolean managerDone = completedIds.contains(record.Verification_Task_Id__c);
            Boolean headOfSalesDone = String.isBlank(record.Head_Of_Sales_Task_Id__c) || completedIds.contains(record.Head_Of_Sales_Task_Id__c);
            if (managerDone && headOfSalesDone) {
                if (String.isBlank(record.Draft_Document_Id__c) || record.Draft_Document_Id__c.startsWith('069')) {
                    waitingForPdf.add(record.Id);
                    continue;
                }
                verified.add(record);
                forSignature.add(new Contract(Id = record.Id, Contract_Stage__c = SENT, Status = STATUS_IN_APPROVAL));
            }
        }
        if (!waitingForPdf.isEmpty()) {
            ContractDocumentService.startJob(waitingForPdf);
        }
        if (verified.isEmpty()) {
            return;
        }
        move(forSignature);
        emailPartners(verified);
    }

    // The Contract Ready email to each contract's partner contact
    private static void emailPartners(List<Contract> contracts) {
        String templateName = setting == null ? null : setting.Contract_Ready_Email_Template__c;
        if (String.isBlank(templateName)) {
            return;
        }
        List<EmailTemplate> templates = [SELECT Id FROM EmailTemplate WHERE DeveloperName = :templateName.trim() WITH SYSTEM_MODE LIMIT 1];
        if (templates.isEmpty()) {
            System.debug(LoggingLevel.ERROR, 'Contract Ready Email Template not found: ' + templateName);
            return;
        }
        List<Messaging.SingleEmailMessage> emails = new List<Messaging.SingleEmailMessage>();
        for (Contract record : contracts) {
            if (record.CustomerSignedId == null) {
                continue;
            }
            Messaging.SingleEmailMessage email = new Messaging.SingleEmailMessage();
            email.setTemplateId(templates[0].Id);
            email.setTargetObjectId(record.CustomerSignedId);
            email.setWhatId(record.Id);
            email.setSaveAsActivity(false);
            emails.add(email);
        }
        if (emails.isEmpty()) {
            return;
        }
        for (Messaging.SendEmailResult result : PartnerEmailSender.send(emails)) {
            if (!result.isSuccess()) {
                System.debug(LoggingLevel.ERROR, 'Contract Ready email not sent: ' + result.getErrors());
            }
        }
    }

    // =====================================================================================================
    // 3 AND 4. SIGNED, NOT SIGNED, COMPLETED (ContractTrigger)
    // =====================================================================================================

    // The CP Executive's steps: in order (Sent for Signature → Signed or Not Signed; Signed → Completed); Completed needs
    // the signed scan on the contract, which becomes the Signed Document, and activates the contract
    public static void beforeUpdate(List<Contract> contracts, Map<Id, Contract> oldContracts) {
        // The term follows the dates whoever sets them and whatever the stage, so it runs before the recursion guard
        syncTerm(contracts, oldContracts);
        if (movingContracts) {
            return;
        }
        keepProjectAndCommission(contracts, oldContracts);
        List<Contract> completing = new List<Contract>();
        for (Contract record : contracts) {
            String fromStage = oldContracts.get(record.Id).Contract_Stage__c;
            String toStage = record.Contract_Stage__c;
            if (toStage == fromStage) {
                continue;
            }
            Set<String> allowed = NEXT_STAGES.get(fromStage);
            if (allowed == null || !allowed.contains(toStage)) {
                record.Contract_Stage__c.addError(String.format(PARTNER_CONTRACT_STAGE_ORDER, new List<Object>{ fromStage, toStage }));
                continue;
            }
            if (toStage == SIGNED) {
                record.CustomerSignedDate = record.Signed_On__c;
            } else if (toStage == COMPLETED) {
                completing.add(record);
            }
        }
        if (completing.isEmpty()) {
            return;
        }
        Map<Id, Id> signedByContract = signedScans(completing);
        for (Contract record : completing) {
            Id scan = signedByContract.get(record.Id);
            if (scan == null) {
                record.addError(PARTNER_CONTRACT_SIGNED_COPY_NEEDED);
                continue;
            }
            record.Signed_Document_Id__c = scan;
            record.StartDate = record.Contract_Start__c;
        }
    }

    // A generated contract keeps its project and commission %. A contract made before contracts had a project may be
    // given its project once; one without a commission % then takes that project's commission % in force today, when
    // there is one (a % it already has is kept).
    private static void keepProjectAndCommission(List<Contract> contracts, Map<Id, Contract> oldContracts) {
        List<Contract> gettingProject = new List<Contract>();
        Set<Id> projectIds = new Set<Id>();
        for (Contract record : contracts) {
            Contract before = oldContracts.get(record.Id);
            if (record.Project__c != before.Project__c) {
                if (before.Project__c != null) {
                    record.Project__c.addError(PARTNER_CONTRACT_PROJECT_LOCKED);
                } else if (record.Project__c != null && record.Commission_Current_Rate__c == null) {
                    gettingProject.add(record);
                    projectIds.add(record.Project__c);
                }
                continue;
            }
            if (record.Project__c != null && (record.Commission_Current_Rate__c != before.Commission_Current_Rate__c
                    || record.Commission_Exceed_Rate__c != before.Commission_Exceed_Rate__c)) {
                record.addError(PARTNER_CONTRACT_COMMISSION_LOCKED);
            }
        }
        if (gettingProject.isEmpty()) {
            return;
        }
        Map<Id, Commission_Rate__c> commissionByProject = partnerCommissionOf(projectIds, PartnerTemporaryAccess.today());
        for (Contract record : gettingProject) {
            Commission_Rate__c rate = commissionByProject.get(record.Project__c);
            if (rate != null) {
                record.Commission_Current_Rate__c = rate.Current_Rate__c;
                record.Commission_Exceed_Rate__c = rate.Exceed_Rate__c;
            }
        }
    }

    // The standard Contract Term follows Contract Start and Contract End once both are chosen, instead of keeping the
    // Contract Term Months the draft started with. It is the same arithmetic as the Term (Months) formula, so the term
    // on the record, the term the portal shows and the dates beneath them can never disagree. Dates that give no term
    // (one missing, or the end before the start) leave the term as it was.
    private static void syncTerm(List<Contract> contracts, Map<Id, Contract> oldContracts) {
        for (Contract record : contracts) {
            Contract before = oldContracts == null ? null : oldContracts.get(record.Id);
            if (before != null && record.Contract_Start__c == before.Contract_Start__c
                    && record.Contract_End__c == before.Contract_End__c) {
                continue;
            }
            Integer months = termMonths(record.Contract_Start__c, record.Contract_End__c);
            if (months != null) {
                // Salesforce refuses a Contract Term below 1 ("must be a positive value"), so a range shorter than a
                // whole month is held at 1 rather than blocking the save; Term (Months) still shows the exact figure
                record.ContractTerm = Math.max(months, 1);
            }
        }
    }

    // The whole months between two dates, as the Term (Months) formula counts them: the day after the end date is
    // compared with the start, so 1 Jan to 31 Dec reads as 12 months and not 11. Null when the dates give no term.
    @TestVisible
    private static Integer termMonths(Date startOn, Date endOn) {
        if (startOn == null || endOn == null || endOn < startOn) {
            return null;
        }
        Date dayAfter = endOn.addDays(1);
        Integer months = (dayAfter.year() - startOn.year()) * 12 + (dayAfter.month() - startOn.month());
        return dayAfter.day() < startOn.day() ? months - 1 : months;
    }

    // Signed: the CP Executive gets the upload task. Completed: the contract is activated and the partner becomes
    // Exclusive. Not Signed: a new draft goes to verification again.
    public static void afterUpdate(List<Contract> contracts, Map<Id, Contract> oldContracts) {
        if (movingContracts) {
            return;
        }
        List<Contract> signedContracts = new List<Contract>();
        List<Contract> notSignedContracts = new List<Contract>();
        List<Partner_Contract_Change__e> changes = new List<Partner_Contract_Change__e>();
        for (Contract record : contracts) {
            String fromStage = oldContracts.get(record.Id).Contract_Stage__c;
            if (record.Contract_Stage__c == fromStage) {
                continue;
            }
            if (record.Contract_Stage__c == SIGNED) {
                signedContracts.add(record);
            } else if (record.Contract_Stage__c == COMPLETED) {
                changes.add(new Partner_Contract_Change__e(Contract_Id__c = record.Id, Change__c = COMPLETED));
            } else if (record.Contract_Stage__c == NOT_SIGNED) {
                notSignedContracts.add(record);
            }
        }
        if (!changes.isEmpty()) {
            for (Database.SaveResult result : EventBus.publish(changes)) {
                if (!result.isSuccess()) {
                    throw new ContractException('The contract step could not be passed on: ' + result.getErrors());
                }
            }
        }
        if (!signedContracts.isEmpty()) {
            createUploadTasks(signedContracts);
        }
        if (!notSignedContracts.isEmpty()) {
            redraft(notSignedContracts);
        }
    }

    // The newest file in each contract's Signed Document folder (the Contract Signed Category of the Partner Portal
    // Setting): the signed and scanned contract, as its Sub Document
    private static Map<Id, Id> signedScans(List<Contract> contracts) {
        Map<Id, Id> scanByContract = new Map<Id, Id>();
        String category = setting == null ? null : setting.Contract_Signed_Category__c;
        if (String.isBlank(category)) {
            return scanByContract;
        }
        for (Sub_Document__c file : [
            SELECT Id, Document__r.Contract__c FROM Sub_Document__c
            WHERE Document__r.Contract__c IN :new Map<Id, Contract>(contracts).keySet() AND Document__r.Name = :category.trim()
            WITH SYSTEM_MODE
            ORDER BY CreatedDate DESC, Id DESC
        ]) {
            if (!scanByContract.containsKey(file.Document__r.Contract__c)) {
                scanByContract.put(file.Document__r.Contract__c, file.Id);
            }
        }
        return scanByContract;
    }

    // The Partner Contract Change events, as an administrator: Completed activates the contract and makes the partner
    // Exclusive ("Master Agent confirmed to Exclusive": only once the signed copy is uploaded, not at signing). Should an
    // update still fail, the nightly check makes a partner with a completed contract Exclusive. A Signed event (sent
    // before December 2026) changes nothing.
    public static void applyChanges(List<Partner_Contract_Change__e> changes) {
        Set<Id> completedIds = new Set<Id>();
        for (Partner_Contract_Change__e change : changes) {
            if (String.isNotBlank(change.Contract_Id__c) && change.Change__c == COMPLETED) {
                completedIds.add(change.Contract_Id__c);
            }
        }
        Map<Id, Account> exclusive = new Map<Id, Account>();
        List<Contract> activated = new List<Contract>();
        for (Contract record : [
            SELECT Id, AccountId, Account.Partner_Type__c, Contract_Stage__c, Status FROM Contract WHERE Id IN :completedIds WITH SYSTEM_MODE
        ]) {
            if (record.Contract_Stage__c != COMPLETED) {
                continue;
            }
            // A partner on temporary access becomes Exclusive; an Exclusive one already is (an additional contract),
            // and a partner whose access was closed stays closed
            if (record.Account.Partner_Type__c == PartnerTemporaryAccess.TEMPORARY) {
                exclusive.put(record.AccountId, new Account(Id = record.AccountId, Partner_Type__c = PartnerTemporaryAccess.EXCLUSIVE));
            }
            if (record.Status != STATUS_ACTIVATED) {
                activated.add(new Contract(Id = record.Id, Status = STATUS_ACTIVATED));
            }
        }
        for (Database.SaveResult result : Database.update(exclusive.values(), false, AccessLevel.SYSTEM_MODE)) {
            if (!result.isSuccess()) {
                System.debug(LoggingLevel.ERROR, 'Partner not made Exclusive (the nightly check retries): ' + result.getErrors());
            }
        }
        Boolean wasMoving = movingContracts;
        movingContracts = true;
        try {
            for (Database.SaveResult result : Database.update(activated, false, AccessLevel.SYSTEM_MODE)) {
                if (!result.isSuccess()) {
                    System.debug(LoggingLevel.ERROR, 'Contract not activated: ' + result.getErrors());
                }
            }
        } finally {
            movingContracts = wasMoving;
        }
    }

    // The CP Executive's task to upload the signed scan and enter the contract dates
    private static void createUploadTasks(List<Contract> contracts) {
        List<Task> tasks = new List<Task>();
        for (Contract record : [
            SELECT Id, OwnerId, ContractNumber, Account.Name, Signed_On__c FROM Contract
            WHERE Id IN :new Map<Id, Contract>(contracts).keySet() WITH SYSTEM_MODE
        ]) {
            tasks.add(new Task(
                WhatId = record.Id,
                OwnerId = record.OwnerId,
                Subject = String.format(PARTNER_CONTRACT_UPLOAD_SUBJECT, new List<Object>{ record.Account.Name }),
                Description = String.format(PARTNER_CONTRACT_UPLOAD_TEXT, new List<Object>{
                    record.Account.Name, record.Signed_On__c == null ? '' : record.Signed_On__c.format(), record.ContractNumber
                }),
                Status = 'Not Started',
                Priority = 'High',
                ActivityDate = Date.today().addDays(3)
            ));
        }
        Database.insert(tasks, AccessLevel.SYSTEM_MODE);
    }

    // "Signed by CP? No": the contract goes back to Draft as its next version, without a document, and the CP Manager is
    // asked to generate that draft with ReferralAgreementLetter (the document comes from CLM); saving it there sends it
    // to verification again, with the reason (attachNextDraft)
    private static void redraft(List<Contract> contracts) {
        List<Contract> drafts = new List<Contract>();
        for (Contract record : contracts) {
            drafts.add(new Contract(
                Id = record.Id,
                Contract_Stage__c = DRAFT,
                Status = STATUS_DRAFT,
                Draft_Version__c = (record.Draft_Version__c == null ? 1 : record.Draft_Version__c) + 1,
                Signed_On__c = null,
                Draft_Document_Id__c = null,
                // The last draft's verification is over; the next draft gets its own tasks
                Verification_Task_Id__c = null,
                Head_Of_Sales_Task_Id__c = null
            ));
        }
        move(drafts);
        askForNextDraft(new Map<Id, Contract>(drafts).keySet());
    }

    // The CP Manager's task to generate the next draft (the partner account owner's manager, else the owner)
    private static void askForNextDraft(Set<Id> contractIds) {
        List<Contract> current = [
            SELECT Id, ContractNumber, Account.Name, Account.OwnerId, Draft_Version__c, Not_Signed_Reason__c, Project__r.Name
            FROM Contract WHERE Id IN :contractIds WITH SYSTEM_MODE
        ];
        Map<Id, Id> managerByOwner = activeManagersOf(current);
        List<Task> tasks = new List<Task>();
        for (Contract record : current) {
            Integer version = record.Draft_Version__c == null ? 2 : record.Draft_Version__c.intValue();
            Id manager = managerByOwner.get(record.Account.OwnerId);
            tasks.add(new Task(
                WhatId = record.Id,
                OwnerId = manager != null ? manager : record.Account.OwnerId,
                Subject = String.format(PARTNER_CONTRACT_NEXT_DRAFT_SUBJECT, new List<Object>{
                    record.Account.Name, String.valueOf(version)
                }).left(255),
                Description = String.format(PARTNER_CONTRACT_NEXT_DRAFT_TEXT, new List<Object>{
                    record.Account.Name, String.valueOf(version), String.valueOf(version - 1), record.ContractNumber,
                    String.valueOf(record.Not_Signed_Reason__c), record.Project__r == null ? 'its project' : record.Project__r.Name
                }),
                Status = 'Not Started',
                Priority = 'High',
                ActivityDate = Date.today().addDays(2)
            ));
        }
        Database.insert(tasks, AccessLevel.SYSTEM_MODE);
    }

    // =====================================================================================================
    // HELPERS
    // =====================================================================================================

    // Contract updates of this class, which skip the CP Executive's stage rules
    private static void move(List<Contract> contracts) {
        if (contracts.isEmpty()) {
            return;
        }
        Boolean wasMoving = movingContracts;
        movingContracts = true;
        try {
            Database.update(contracts, AccessLevel.SYSTEM_MODE);
        } finally {
            movingContracts = wasMoving;
        }
    }

    // The first contact of each account (the partner who signs)
    private static Map<Id, Id> primaryContacts(Set<Id> accountIds) {
        Map<Id, Id> contactByAccount = new Map<Id, Id>();
        for (Contact person : [
            SELECT Id, AccountId FROM Contact WHERE AccountId IN :accountIds WITH SYSTEM_MODE ORDER BY CreatedDate ASC, Id ASC
        ]) {
            if (!contactByAccount.containsKey(person.AccountId)) {
                contactByAccount.put(person.AccountId, person.Id);
            }
        }
        return contactByAccount;
    }

    // By account owner, their manager when the manager is an active user (the CP Manager)
    private static Map<Id, Id> activeManagersOf(List<Contract> contracts) {
        Set<Id> ownerIds = new Set<Id>();
        for (Contract record : contracts) {
            ownerIds.add(record.Account.OwnerId);
        }
        Map<Id, Id> managers = new Map<Id, Id>();
        for (User owner : [
            SELECT Id, ManagerId FROM User WHERE Id IN :ownerIds AND ManagerId != null AND Manager.IsActive = true WITH SYSTEM_MODE
        ]) {
            managers.put(owner.Id, owner.ManagerId);
        }
        return managers;
    }

    private static Id userByRole(String roleName) {
        return RoleUsers.idOf(roleName);
    }
}