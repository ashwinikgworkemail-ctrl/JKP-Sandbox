// The team member page of the partner portal (My Team, then one of the cards). A channel head opens one of their own
// executives and sees that executive's own record: the leads they brought and how many converted, their site visits
// and bookings, their converted leads project by project, their latest portal notifications, and where they stand
// against the channel partner commission target of the projects they work in.
//
// The figures are the ones the My Team card already shows, counted the same way, so the two never disagree.
//
// Partners cannot read their executives' records, their users' notifications or the commission configuration at all,
// so this runs without sharing and in system mode. The executive is first proved to be on the logged-in head's team;
// an account that is not gives nothing back, so one head can never open another's team member.
public without sharing class partnerWebPortalTeamMember {

    // Every executive is shown as an Executive: the partner portal has no other role below a channel head
    private static final String EXECUTIVE_ROLE = 'Executive';
    // The commission designation a channel partner is paid under (CommissionEngine)
    private static final String CP_EXTERNAL = 'CP_External';
    private static final String CONFIG_APPROVED = 'Approved';
    private static final String CONTRACT_COMPLETED = 'Completed';
    private static final String BASIS_UNITS = 'Units';
    private static final Integer ACTIVITY_LIMIT = 5;
    // The picture travels inline, so an oversized file is left out rather than spending the page's heap on it
    private static final Integer MAX_PHOTO_BYTES = 1536 * 1024;
    private static final Map<String, String> PHOTO_TYPES = new Map<String, String>{
        'JPG' => 'image/jpeg', 'JPEG' => 'image/jpeg', 'PNG' => 'image/png', 'GIF' => 'image/gif'
    };
    // The My Team cards' avatar colours, so a member keeps the colour their card had
    private static final List<String> AVATAR_COLORS = new List<String>{ 'avatar-blue', 'avatar-yellow', 'avatar-green', 'avatar-purple' };

    @TestVisible
    private static final String NO_PROJECTS = 'This executive has not been given any projects yet.';
    @TestVisible
    private static final String NO_TARGET = 'No commission target is set for the projects this executive works in.';

    // Busiest project first, then by name, so the order never shifts between two projects with the same figure
    public class ProjectRow implements Comparable {
        @AuraEnabled public String name     { get; set; }
        @AuraEnabled public Integer converted { get; set; }
        // The share of the executive's converted leads this project is, which the bar under the row draws
        @AuraEnabled public Integer share   { get; set; }
        @AuraEnabled public String shareText { get; set; }

        public Integer compareTo(Object other) {
            ProjectRow row = (ProjectRow) other;
            if (converted != row.converted) {
                return row.converted - converted;
            }
            return name == null ? 1 : (row.name == null ? -1 : name.compareTo(row.name));
        }
    }

    public class ActivityRow {
        @AuraEnabled public String key   { get; set; }
        @AuraEnabled public String title { get; set; }
        @AuraEnabled public String body  { get; set; }
        @AuraEnabled public String ago   { get; set; }
    }

    // Where the executive stands on the two rates of a project's channel partner commission: the current rate up to
    // the target, the exceed rate beyond it (Commission Setup). There is no third rate, so the ladder is always of 2.
    public class Incentive {
        @AuraEnabled public Boolean available = false;
        @AuraEnabled public String message        { get; set; }
        @AuraEnabled public Integer bookings      { get; set; }
        @AuraEnabled public String headline       { get; set; }
        @AuraEnabled public String projectName    { get; set; }
        @AuraEnabled public String rateText       { get; set; }
        @AuraEnabled public String progressLabel  { get; set; }
        @AuraEnabled public Integer progress      { get; set; }
        @AuraEnabled public String footer         { get; set; }
    }

    public class MemberDetail {
        @AuraEnabled public Id accountId      { get; set; }
        @AuraEnabled public String name       { get; set; }
        @AuraEnabled public String role       { get; set; }
        @AuraEnabled public String initials   { get; set; }
        @AuraEnabled public String avatarColorClass { get; set; }
        // The picture the executive uploaded, as a data URL; null when they have none and the initials show instead
        @AuraEnabled public String photoUrl   { get; set; }
        @AuraEnabled public Integer totalLeads   { get; set; }
        @AuraEnabled public Integer converted    { get; set; }
        @AuraEnabled public Integer siteVisits   { get; set; }
        @AuraEnabled public Integer totalBookings { get; set; }
        @AuraEnabled public List<ProjectRow> projects = new List<ProjectRow>();
        @AuraEnabled public List<ActivityRow> activity = new List<ActivityRow>();
        @AuraEnabled public Incentive incentive = new Incentive();
    }

    // One of the channel head's own executives. Anyone else — an executive opening the page, a member of another
    // team, an account that is not an executive — gets null, which the page shows as no longer available.
    @AuraEnabled
    public static MemberDetail getTeamMember(Id accountId) {
        PartnerPortalAccess me = PartnerPortalAccess.current();
        // Only a channel head has a team; an executive has no executives of their own
        if (me.accountId == null || me.isExecutive || accountId == null) {
            return null;
        }
        Account executive = teamMemberOf(me.accountId, accountId);
        if (executive == null) {
            return null;
        }

        MemberDetail view = new MemberDetail();
        view.accountId = executive.Id;
        view.name = executive.Name;
        view.role = EXECUTIVE_ROLE;
        view.initials = initialsOf(executive.Name);
        view.avatarColorClass = AVATAR_COLORS[Math.mod(Math.abs(String.valueOf(executive.Id).hashCode()), AVATAR_COLORS.size())];
        view.photoUrl = photoUrlOf(executive.Id);

        // Everything the executive brought in, counted as the My Team card counts it: a lead the managers rejected is
        // another partner's customer, so it is nobody's lead here
        view.totalLeads = [
            SELECT COUNT() FROM Lead
            WHERE Channel_Partner__c = :executive.Id AND CP_Approval_Status__c != 'Rejected'
            WITH SYSTEM_MODE
        ];
        view.converted = [
            SELECT COUNT() FROM Lead
            WHERE Channel_Partner__c = :executive.Id AND CP_Approval_Status__c != 'Rejected' AND IsConverted = true
            WITH SYSTEM_MODE
        ];
        // A site visit is the executive's by the visit's own Channel Partner or by its lead's, as the Site Visits page
        // reads them (PartnerPortalAccess.visits)
        view.siteVisits = [
            SELECT COUNT() FROM Visit__c
            WHERE Channel_Partner__c = :executive.Id OR Lead__r.Channel_Partner__c = :executive.Id
            WITH SYSTEM_MODE
        ];
        Set<String> bookingStages = partnerWebPortalMyTeamController.bookingStages();
        view.totalBookings = [
            SELECT COUNT() FROM Opportunity
            WHERE Channel_Partner__c = :executive.Id AND StageName IN :bookingStages
            WITH SYSTEM_MODE
        ];

        Set<Id> projectIds = projectsOf(executive.Id);
        view.projects = projectPerformanceOf(executive.Id, projectIds);
        view.activity = activityOf(executive.Id);
        view.incentive = incentiveOf(executive.Id, me.accountId, projectIds, view.totalBookings, bookingStages);
        return view;
    }

    // The account, when it is an executive of this channel head's team and not one the JKP CP team rejected (the
    // My Team list leaves a rejected executive out, so its page must not open either)
    private static Account teamMemberOf(Id channelHeadId, Id accountId) {
        Id channelPartnerType = partnerPortalRegistrationController.partnerRecordTypeId();
        if (channelPartnerType == null || accountId.getSObjectType() != Account.SObjectType) {
            return null;
        }
        String rejected = partnerPortalRegistrationController.rejectedStatus();
        // Comparing with null would leave out every account without a status, so a value no account has stands in
        rejected = rejected == null ? '(no rejected status)' : rejected;
        List<Account> found = [
            SELECT Id, Name FROM Account
            WHERE Id = :accountId AND RecordTypeId = :channelPartnerType AND Channel_Head__c = :channelHeadId
                AND Id != :channelHeadId AND Onboarding_Status__c != :rejected
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        return found.isEmpty() ? null : found[0];
    }

    // The projects the channel head gave the executive (their Project Access)
    private static Set<Id> projectsOf(Id executiveId) {
        Set<Id> projectIds = new Set<Id>();
        for (Project_Access__c access : [
            SELECT Project__c FROM Project_Access__c
            WHERE Account__c = :executiveId AND Project__c != null
            WITH SYSTEM_MODE
        ]) {
            projectIds.add(access.Project__c);
        }
        return projectIds;
    }

    // The executive's converted leads, project by project: every project they were given, and any other project they
    // already converted a lead in, so the shares always add up to the whole. Busiest first.
    private static List<ProjectRow> projectPerformanceOf(Id executiveId, Set<Id> projectIds) {
        Map<Id, Integer> convertedByProject = new Map<Id, Integer>();
        Map<Id, String> nameByProject = new Map<Id, String>();
        Integer total = 0;
        for (AggregateResult row : [
            SELECT Project__c projectId, Project__r.Name projectName, COUNT(Id) recordCount FROM Lead
            WHERE Channel_Partner__c = :executiveId AND CP_Approval_Status__c != 'Rejected' AND IsConverted = true
                AND Project__c != null
            WITH SYSTEM_MODE
            GROUP BY Project__c, Project__r.Name
        ]) {
            Id projectId = (Id) row.get('projectId');
            Integer recordCount = (Integer) row.get('recordCount');
            convertedByProject.put(projectId, recordCount);
            nameByProject.put(projectId, (String) row.get('projectName'));
            total += recordCount;
        }
        Set<Id> shown = new Set<Id>(projectIds);
        shown.addAll(convertedByProject.keySet());
        if (shown.isEmpty()) {
            return new List<ProjectRow>();
        }
        for (Project__c project : [SELECT Id, Name FROM Project__c WHERE Id IN :shown WITH SYSTEM_MODE]) {
            nameByProject.put(project.Id, project.Name);
        }

        List<ProjectRow> rows = new List<ProjectRow>();
        for (Id projectId : shown) {
            ProjectRow row = new ProjectRow();
            row.name = nameByProject.get(projectId);
            row.converted = convertedByProject.containsKey(projectId) ? convertedByProject.get(projectId) : 0;
            row.share = total == 0 ? 0
                : (Decimal.valueOf(row.converted * 100) / total).setScale(0, System.RoundingMode.HALF_UP).intValue();
            row.shareText = row.share + '% contribution';
            rows.add(row);
        }
        rows.sort();
        return rows;
    }

    // The executive's latest portal notifications: the ones their own bell shows (PartnerPortalNotifier)
    private static List<ActivityRow> activityOf(Id executiveId) {
        List<ActivityRow> rows = new List<ActivityRow>();
        Set<Id> userIds = new Set<Id>();
        for (User portalUser : [
            SELECT Id FROM User WHERE ContactId != null AND Contact.AccountId = :executiveId WITH SYSTEM_MODE
        ]) {
            userIds.add(portalUser.Id);
        }
        if (userIds.isEmpty()) {
            return rows;
        }
        String channel = PartnerPortalNotifier.CP_WEB;
        for (Notification__c note : [
            SELECT Title__c, Body__c, Notification_Fired_Date_Time__c, CreatedDate FROM Notification__c
            WHERE User__c IN :userIds AND Notification_For__c = :channel
            WITH SYSTEM_MODE
            ORDER BY Notification_Fired_Date_Time__c DESC NULLS LAST, CreatedDate DESC
            LIMIT :ACTIVITY_LIMIT
        ]) {
            ActivityRow row = new ActivityRow();
            row.key = String.valueOf(rows.size());
            row.title = note.Title__c;
            row.body = note.Body__c;
            row.ago = agoText(note.Notification_Fired_Date_Time__c == null ? note.CreatedDate : note.Notification_Fired_Date_Time__c);
            rows.add(row);
        }
        return rows;
    }

    // "2h Ago", as the activity log reads; a notification older than a week shows its date instead
    private static String agoText(Datetime moment) {
        if (moment == null) {
            return '';
        }
        Long minutes = (Datetime.now().getTime() - moment.getTime()) / (1000 * 60);
        if (minutes < 1) {
            return 'Just now';
        }
        if (minutes < 60) {
            return minutes + 'm Ago';
        }
        if (minutes < 60 * 24) {
            return (minutes / 60) + 'h Ago';
        }
        if (minutes < 60 * 24 * 7) {
            return (minutes / (60 * 24)) + 'd Ago';
        }
        return moment.format('d MMM yyyy');
    }

    // ---------------------------------------------------------------------------------------------------
    // THE INCENTIVE BOX
    //
    // A project's channel partner commission is two rates, not a ladder of many: the Current Rate up to the Target,
    // and the Exceed Rate beyond it (Commission Setup, the CP External designation of the project's approved
    // configuration). So the executive is on rung 1 or rung 2 of 2. A channel partner whose own completed contract
    // names both rates is paid on those instead, exactly as the commission engine prices a sale (CommissionEngine).
    //
    // The progress counts the executive's bookings, the same number the box shows and the My Team card shows. The
    // commission engine itself counts the claims it has already written, which lag the bookings, so this box says
    // where the executive is heading, not what Finance will pay.
    // ---------------------------------------------------------------------------------------------------

    // One project's two rates and where the executive stands against its target
    private class Standing {
        private String projectName;
        private Decimal target;
        private Decimal achieved;
        private Decimal currentRate;
        private Decimal exceedRate;
        private Boolean byUnits;
        private Boolean reached { get { return achieved >= target; } }
        private Decimal remaining { get { return reached ? 0 : target - achieved; } }
    }

    private static Incentive incentiveOf(Id executiveId, Id channelHeadId, Set<Id> projectIds, Integer bookings,
            Set<String> bookingStages) {
        Incentive box = new Incentive();
        box.bookings = bookings;
        if (projectIds.isEmpty()) {
            box.message = NO_PROJECTS;
            return box;
        }
        Map<Id, Commission_Config__c> configByProject = currentConfigs(projectIds);
        if (configByProject.isEmpty()) {
            box.message = NO_TARGET;
            return box;
        }
        Map<Id, Contract> agreedByProject = contractRatesOf(new List<Id>{ executiveId, channelHeadId }, configByProject.keySet());
        Map<Id, AggregateResult> soldByProject = soldByProject(executiveId, configByProject.keySet(), bookingStages);

        List<Standing> standings = new List<Standing>();
        Map<Id, Id> projectOfConfig = new Map<Id, Id>();
        for (Id projectId : configByProject.keySet()) {
            projectOfConfig.put(configByProject.get(projectId).Id, projectId);
        }
        for (Commission_Rate__c rate : [
            SELECT Config__c, Target__c, Target_Basis__c, Current_Rate__c, Exceed_Rate__c FROM Commission_Rate__c
            WHERE Config__c IN :projectOfConfig.keySet() AND Designation__c = :CP_EXTERNAL AND Active__c = true
                AND Target__c > 0 AND Exceed_Rate__c != null AND Current_Rate__c != null
            WITH SYSTEM_MODE
        ]) {
            Id projectId = projectOfConfig.get(rate.Config__c);
            Commission_Config__c config = configByProject.get(projectId);
            Standing standing = new Standing();
            standing.projectName = config.Project_Name__c;
            standing.target = rate.Target__c;
            standing.byUnits = rate.Target_Basis__c == BASIS_UNITS;
            standing.achieved = achievedIn(soldByProject.get(projectId), standing.byUnits, config.Price_Excludes_Tax__c == true);
            // The partner's contract for the project outranks the project's rates, as the engine prices it
            Contract agreed = agreedByProject.get(projectId);
            standing.currentRate = agreed == null ? rate.Current_Rate__c : agreed.Commission_Current_Rate__c;
            standing.exceedRate = agreed == null ? rate.Exceed_Rate__c : agreed.Commission_Exceed_Rate__c;
            standings.add(standing);
        }
        if (standings.isEmpty()) {
            box.message = NO_TARGET;
            return box;
        }
        return described(box, nearest(standings));
    }

    // The project to show: the one the executive is closest to unlocking, or, once every target is met, the one they
    // have sold the most in
    private static Standing nearest(List<Standing> standings) {
        Standing best = null;
        for (Standing standing : standings) {
            if (best == null) {
                best = standing;
                continue;
            }
            if (best.reached != standing.reached) {
                best = best.reached ? standing : best;
                continue;
            }
            Boolean better = standing.reached ? standing.achieved > best.achieved : standing.remaining < best.remaining;
            best = better ? standing : best;
        }
        return best;
    }

    private static Incentive described(Incentive box, Standing standing) {
        box.available = true;
        box.projectName = standing.projectName;
        String currentText = rateText(standing.currentRate);
        String exceedText = rateText(standing.exceedRate);
        String counted = standing.byUnits ? 'bookings' : 'in sales';
        if (standing.reached) {
            box.headline = 'Slab 2 of 2 reached';
            box.rateText = exceedText + ' exceed commission';
            box.progressLabel = 'TARGET OF ' + amountText(standing.target, standing.byUnits) + ' MET';
            box.progress = 100;
            box.footer = 'Every sale from here earns ' + exceedText;
            return box;
        }
        box.headline = 'Slab 1 of 2 reached';
        box.rateText = currentText + ' base commission';
        box.progressLabel = 'PROGRESS TO ' + exceedText;
        box.progress = standing.target == 0 ? 0
            : (standing.achieved * 100).divide(standing.target, 0, System.RoundingMode.HALF_UP).intValue();
        // Short of the target never draws as a full bar, however it rounds
        box.progress = Math.min(box.progress, 99);
        box.footer = amountText(standing.remaining, standing.byUnits) + ' more ' + counted + ' to reach ' + exceedText;
        return box;
    }

    // The approved commission configuration each project is running on today (CommissionEngine reads it the same way)
    private static Map<Id, Commission_Config__c> currentConfigs(Set<Id> projectIds) {
        Map<Id, Commission_Config__c> byProject = new Map<Id, Commission_Config__c>();
        Date today = Date.today();
        for (Commission_Config__c config : [
            SELECT Id, Project__c, Project_Name__c, Price_Excludes_Tax__c FROM Commission_Config__c
            WHERE Project__c IN :projectIds AND Status__c = :CONFIG_APPROVED
                AND Start_Date__c <= :today AND End_Date__c >= :today
            WITH SYSTEM_MODE
            ORDER BY Start_Date__c DESC
        ]) {
            // Two versions can overlap on a day; the one that started last is the one in force
            if (!byProject.containsKey(config.Project__c)) {
                byProject.put(config.Project__c, config);
            }
        }
        return byProject;
    }

    // The executive's bookings per project, both as a count of units and as their value
    private static Map<Id, AggregateResult> soldByProject(Id executiveId, Set<Id> projectIds, Set<String> bookingStages) {
        Map<Id, AggregateResult> byProject = new Map<Id, AggregateResult>();
        if (bookingStages.isEmpty()) {
            return byProject;
        }
        for (AggregateResult row : [
            SELECT Project__c projectId, COUNT(Id) units, SUM(Total_Amount_Excluding_Tax__c) exTax,
                SUM(Total_Amount_Including_Tax__c) incTax
            FROM Opportunity
            WHERE Channel_Partner__c = :executiveId AND StageName IN :bookingStages AND Project__c IN :projectIds
            WITH SYSTEM_MODE
            GROUP BY Project__c
        ]) {
            byProject.put((Id) row.get('projectId'), row);
        }
        return byProject;
    }

    private static Decimal achievedIn(AggregateResult sold, Boolean byUnits, Boolean excludesTax) {
        if (sold == null) {
            return 0;
        }
        if (byUnits) {
            return (Integer) sold.get('units');
        }
        Decimal value = (Decimal) sold.get(excludesTax ? 'exTax' : 'incTax');
        return value == null ? 0 : value;
    }

    // The completed contract of each project that names both of its commission rates, which outranks the project's own
    // pair (CommissionEngine.contractRates): the executive's own, else their channel partner's (contracts are the
    // channel partner's); the one in force today, else the newest signed. A contract without a project prices nothing.
    private static Map<Id, Contract> contractRatesOf(List<Id> holderIds, Set<Id> projectIds) {
        Map<Id, Contract> byProject = new Map<Id, Contract>();
        if (projectIds == null || projectIds.isEmpty()) {
            return byProject;
        }
        Date today = Date.today();
        // One query for every holder (this page runs close to the query limit); picked holder by holder below
        Map<Id, Map<Id, Contract>> newestByHolder = new Map<Id, Map<Id, Contract>>();
        Map<Id, Map<Id, Contract>> inForceByHolder = new Map<Id, Map<Id, Contract>>();
        for (Contract agreed : [
            SELECT AccountId, Project__c, Commission_Current_Rate__c, Commission_Exceed_Rate__c, Contract_Start__c,
                Contract_End__c
            FROM Contract
            WHERE AccountId IN :holderIds AND Project__c IN :projectIds AND Contract_Stage__c = :CONTRACT_COMPLETED
                AND Commission_Current_Rate__c != null AND Commission_Exceed_Rate__c != null
            WITH SYSTEM_MODE
            ORDER BY Signed_On__c DESC NULLS LAST, CreatedDate DESC
            LIMIT 500
        ]) {
            if (!newestByHolder.containsKey(agreed.AccountId)) {
                newestByHolder.put(agreed.AccountId, new Map<Id, Contract>());
                inForceByHolder.put(agreed.AccountId, new Map<Id, Contract>());
            }
            Map<Id, Contract> newest = newestByHolder.get(agreed.AccountId);
            Map<Id, Contract> inForce = inForceByHolder.get(agreed.AccountId);
            if (!newest.containsKey(agreed.Project__c)) {
                newest.put(agreed.Project__c, agreed);
            }
            Boolean current = agreed.Contract_Start__c != null && agreed.Contract_Start__c <= today
                && (agreed.Contract_End__c == null || agreed.Contract_End__c >= today);
            if (current && !inForce.containsKey(agreed.Project__c)) {
                inForce.put(agreed.Project__c, agreed);
            }
        }
        for (Id holderId : holderIds) {
            if (holderId == null || !newestByHolder.containsKey(holderId)) {
                continue;
            }
            Map<Id, Contract> picked = new Map<Id, Contract>(newestByHolder.get(holderId));
            picked.putAll(inForceByHolder.get(holderId));
            // The executive's own contracts come first; their channel partner's fill only the projects left
            for (Id projectId : picked.keySet()) {
                if (!byProject.containsKey(projectId)) {
                    byProject.put(projectId, picked.get(projectId));
                }
            }
        }
        return byProject;
    }

    private static String rateText(Decimal rate) {
        return CommissionFormat.numberText(rate) + '%';
    }

    // A target in units is a whole number of bookings; one in value keeps the money as it is written
    private static String amountText(Decimal value, Boolean byUnits) {
        Decimal shown = byUnits ? value.setScale(0, System.RoundingMode.CEILING) : value.setScale(0, System.RoundingMode.HALF_UP);
        return CommissionFormat.numberText(shown);
    }

    // The executive's picture as a data: URL of its latest version, or null when the account has none, the file is
    // gone, is too large or is not an image. Read here rather than from the Customer Portal's controller: the two
    // portals are deployed apart, and the partner pages must not wait on the customer ones.
    private static String photoUrlOf(Id accountId) {
        if (accountId == null) {
            return null;
        }
        try {
            List<Account> accounts = [
                SELECT Profile_Picture_Document_Id__c FROM Account WHERE Id = :accountId WITH SYSTEM_MODE LIMIT 1
            ];
            Id documentId = accounts.isEmpty() ? null : documentIdOf(accounts[0].Profile_Picture_Document_Id__c);
            // Only a file of this account: an Id typed into the field by mistake never shows another partner's file
            if (documentId == null || !isOnAccount(documentId, accountId)) {
                return null;
            }
            List<ContentVersion> latest = [
                SELECT Id, FileType, ContentSize FROM ContentVersion
                WHERE ContentDocumentId = :documentId AND IsLatest = true
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            if (latest.isEmpty() || latest[0].ContentSize == null || latest[0].ContentSize > MAX_PHOTO_BYTES) {
                return null;
            }
            String mimeType = latest[0].FileType == null ? null : PHOTO_TYPES.get(latest[0].FileType.trim().toUpperCase());
            if (mimeType == null) {
                return null;
            }
            // The bytes are let go before the URL is put together
            Blob bytes = [SELECT VersionData FROM ContentVersion WHERE Id = :latest[0].Id WITH SYSTEM_MODE LIMIT 1].VersionData;
            String encoded = EncodingUtil.base64Encode(bytes);
            bytes = null;
            return 'data:' + mimeType + ';base64,' + encoded;
        } catch (Exception e) {
            // The page shows the initials avatar rather than fail
            System.debug(LoggingLevel.ERROR, 'Team member picture not read: ' + e.getTypeName() + ' ' + e.getMessage());
            return null;
        }
    }

    // The ContentDocument Id in the account's field, or null for anything else
    private static Id documentIdOf(String value) {
        if (String.isBlank(value)) {
            return null;
        }
        try {
            Id documentId = Id.valueOf(value.trim());
            return documentId.getSObjectType() == ContentDocument.SObjectType ? documentId : null;
        } catch (Exception e) {
            return null;
        }
    }

    // Whether the file is linked to the account (a deleted file has no links)
    private static Boolean isOnAccount(Id documentId, Id accountId) {
        return [
            SELECT COUNT() FROM ContentDocumentLink
            WHERE ContentDocumentId = :documentId AND LinkedEntityId = :accountId
            WITH SYSTEM_MODE
        ] > 0;
    }

    // The first letters of the first two words, as the My Team card shows the member
    private static String initialsOf(String name) {
        if (String.isBlank(name)) {
            return '';
        }
        List<String> words = name.trim().split('\\s+');
        String initials = words[0].substring(0, 1);
        if (words.size() > 1) {
            initials += words[1].substring(0, 1);
        }
        return initials.toUpperCase();
    }
}