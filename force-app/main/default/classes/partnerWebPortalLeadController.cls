// The Leads page of the partner portal. A channel head sees the leads of their team: those whose Channel Partner is
// their account or the account of one of their executives (a channel partner account whose Channel Head is theirs). An
// executive sees only their own leads, in the projects their channel head gave them (see PartnerPortalAccess). The
// page's filter chips are the Partner Portal Lead Filter records. Partners cannot see their executives' leads, so this
// runs without sharing and in system mode, and every lead query is limited by PartnerPortalAccess.
public without sharing class partnerWebPortalLeadController {

    // Where a portal lead comes from: the source and its dependent sub-source both read "Channel Partner"
    @TestVisible private static final String CHANNEL_PARTNER_SOURCE = 'Channel Partner';

    private static final String SETTINGS_RECORD = 'Default';
    private static final Integer DEFAULT_PAGE_SIZE = 10;
    private static final Integer MAX_PAGE_SIZE = 200;
    private static final Integer MAX_OFFSET = 2000;
    private static final Integer EXPORT_LIMIT = 10000;
    private static final String LEAD_FIELDS = 'SELECT Id, Name, Lead_Number__c, Phone, MobilePhone, Status, CP_Approval_Status__c, CreatedDate, Channel_Partner__c, '
        + 'Channel_Partner__r.Name, Project__c, Project__r.Name, OwnerId, IsConverted';
    private static final List<String> EXPORT_COLUMNS = new List<String>{
        'Sr.', 'Lead No.', 'Lead Name', 'Channel Partner/Company Name', 'Project Name', 'Lead Mobile No.', 'Lead Created Date', 'Lead Stage'
    };
    // A cell Excel would run as a formula: = @ tab or return first, or + - followed by more than a number
    private static final Pattern FORMULA_START = Pattern.compile('^([=@\\t\\r]|[+-](?![0-9 ()]*$))');

    // What the Leads page shows: refusals of the New Lead form, and the stage of a lead waiting for approval
    @TestVisible
    private static final String CP_LEAD_PHONE_INVALID = 'Please enter a valid Mobile Number: 9 to 15 digits, with an optional + and spaces, brackets or dashes.';
    @TestVisible
    private static final String PARTNER_PORTAL_NO_ACCESS = 'Your Partner Portal access is not active. Please contact the JKP CP team.';
    @TestVisible
    private static final String CP_LEAD_PENDING_STAGE = 'Pending approval';

    // The Leads page's filters and the portal settings; tests set their own
    @TestVisible
    private static List<Partner_Portal_Lead_Filter__mdt> filterOverride;
    @TestVisible
    private static Partner_Portal_Setting__mdt setting = Partner_Portal_Setting__mdt.getInstance(SETTINGS_RECORD);

    // =========================================================
    // WRAPPER CLASSES
    // =========================================================
    public class LeadsResponse {
        @AuraEnabled public List<LeadRow> leads    { get; set; }
        @AuraEnabled public Integer totalRecords   { get; set; }
        @AuraEnabled public Integer pageSize       { get; set; }
        @AuraEnabled public Integer pageNumber     { get; set; }
        @AuraEnabled public Integer totalPages     { get; set; }
    }

    public class LeadRow {
        @AuraEnabled public Integer rowNo       { get; set; }
        @AuraEnabled public String createdDate  { get; set; }
        @AuraEnabled public String leadNo       { get; set; }
        @AuraEnabled public String leadName     { get; set; }
        @AuraEnabled public String partner      { get; set; }
        // The project the lead is for: the same customer (and mobile number) can be a lead in more than one project
        @AuraEnabled public String project      { get; set; }
        @AuraEnabled public String mobile       { get; set; }
        @AuraEnabled public String stage        { get; set; }
        // Whether the partner may update the lead from the Edit popup (their own open lead), and why not
        @AuraEnabled public Id leadId           { get; set; }
        @AuraEnabled public Boolean canEdit     { get; set; }
        @AuraEnabled public String readOnlyReason { get; set; }
        // Whether the partner may upload the customer's documents (their own lead, also after JKP took it over)
        @AuraEnabled public Boolean canUploadDocuments { get; set; }
    }

    // ---------- the Lead Details page ----------

    public class StageStep {
        @AuraEnabled public String label  { get; set; }
        @AuraEnabled public Boolean done  { get; set; }
        @AuraEnabled public Boolean current { get; set; }
        // Only the stage the lead is on carries a line of its own
        @AuraEnabled public String note   { get; set; }
    }

    public class LeadDetail {
        @AuraEnabled public Id leadId        { get; set; }
        @AuraEnabled public String leadNo    { get; set; }
        @AuraEnabled public String leadName  { get; set; }
        @AuraEnabled public String stage     { get; set; }
        // "JK Kingsland - 3BHK": the project the lead is for and the unit type asked for
        @AuraEnabled public String heading   { get; set; }
        @AuraEnabled public String projectName { get; set; }
        @AuraEnabled public String unitType  { get; set; }
        // The project's own figures, not the lead's: its area and the land parcel it sits on
        @AuraEnabled public String projectArea { get; set; }
        @AuraEnabled public String landParcel  { get; set; }
        @AuraEnabled public String mobile    { get; set; }
        @AuraEnabled public String remarks   { get; set; }
        @AuraEnabled public String imageUrl  { get; set; }
        @AuraEnabled public List<StageStep> activity { get; set; }
    }

    // One of the team's leads, for the Lead Details page. Everything on it comes from the lead itself; a lead that is
    // not the team's gives null, so one partner can never open another's.
    @AuraEnabled
    public static LeadDetail getLeadDetail(Id leadId) {
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null || leadId == null) {
            return null;
        }
        Map<String, Object> binds = new Map<String, Object>{ 'detailLeadId' => leadId };
        List<Lead> found = Database.queryWithBinds(
            'SELECT Id, Name, Status, Phone, Description, Unit_Type__c, Unit_Size__c, Budget_Range__c, CreatedDate,'
                + ' Project__c, Project__r.Name, Project__r.Project_Area__c, Project__r.Land_Parcel__c,'
                + ' Lead_Number__c, MobilePhone, CP_Approval_Status__c, IsConverted'
                + ' FROM Lead WHERE Id = :detailLeadId AND ' + access.leads(binds) + ' LIMIT 1',
            binds, AccessLevel.SYSTEM_MODE);
        if (found.isEmpty()) {
            return null;
        }
        Lead record = found[0];

        LeadDetail view = new LeadDetail();
        view.leadId = record.Id;
        view.leadName = record.Name;
        view.leadNo = String.isNotBlank(record.Lead_Number__c) ? record.Lead_Number__c : '-';
        // A lead still waiting for the managers shows that instead of its stage, exactly as the list does
        view.stage = record.CP_Approval_Status__c == LeadLogicController.CP_APPROVAL_PENDING ? CP_LEAD_PENDING_STAGE
            : (String.isNotBlank(record.Status) ? record.Status : '-');
        view.projectName = record.Project__r == null ? null : record.Project__r.Name;
        view.unitType = String.isBlank(record.Unit_Type__c) ? null : record.Unit_Type__c;
        view.heading = headingOf(view.projectName, view.unitType);
        view.projectArea = record.Project__r == null || record.Project__r.Project_Area__c == null ? null
            : record.Project__r.Project_Area__c.setScale(0, System.RoundingMode.HALF_UP).format() + ' Sqft';
        view.landParcel = record.Project__r == null ? null : blankToNull(record.Project__r.Land_Parcel__c);
        view.mobile = maskedPhone(String.isNotBlank(record.Phone) ? record.Phone : record.MobilePhone);
        view.remarks = String.isBlank(record.Description) ? null : record.Description;
        view.imageUrl = projectImageOf(record.Project__c);
        view.activity = activityOf(record);
        return view;
    }

    private static String blankToNull(String value) {
        return String.isBlank(value) ? null : value.trim();
    }

    // The customer's number with its last digits hidden, as the design shows it: the partner calls with the button
    // beside it rather than reading the number out
    private static String maskedPhone(String phone) {
        if (String.isBlank(phone)) {
            return null;
        }
        String trimmed = phone.trim();
        Integer hide = 5;
        if (trimmed.length() <= hide) {
            return '*'.repeat(trimmed.length());
        }
        return trimmed.substring(0, trimmed.length() - hide) + '*'.repeat(hide);
    }

    private static String headingOf(String projectName, String unitType) {
        if (String.isBlank(projectName)) {
            return unitType;
        }
        return String.isBlank(unitType) ? projectName : projectName + ' - ' + unitType;
    }

    // The stages of the portal in their configured order (Partner Portal Lead Status): the one the lead is on is
    // current, everything before it is done, everything after is still to come.
    private static List<StageStep> activityOf(Lead record) {
        List<StageStep> steps = new List<StageStep>();
        // WITH SYSTEM_MODE is not optional here: a partner portal user has no access to the metadata type, and the
        // query is refused outright ("sObject type ... is not supported") without it
        List<Partner_Portal_Lead_Status__mdt> stages = [
            SELECT MasterLabel, Lead_Status__c, Order__c FROM Partner_Portal_Lead_Status__mdt
            WHERE Lead_Status__c != null
            WITH SYSTEM_MODE
            ORDER BY Order__c ASC NULLS LAST
        ];
        Integer at = -1;
        for (Integer i = 0; i < stages.size(); i++) {
            if (stages[i].Lead_Status__c == record.Status) {
                at = i;
            }
        }
        for (Integer i = 0; i < stages.size(); i++) {
            StageStep step = new StageStep();
            step.label = stages[i].MasterLabel;
            step.done = at >= 0 && i < at;
            step.current = i == at;
            if (step.current) {
                step.note = 'Lead captured on ' + record.CreatedDate.format('d MMM yyyy');
            }
            steps.add(step);
        }
        return steps;
    }

    // One picture from the project's own "Project Images" folder, the same source the Marketing page uses. The
    // Projects page still shows a placeholder, which is why the card cannot take its picture from there.
    private static String projectImageOf(Id projectId) {
        if (projectId == null) {
            return null;
        }
        List<Project__c> projects = [
            SELECT Id, Name, Project_Location__c FROM Project__c WHERE Id = :projectId WITH SYSTEM_MODE LIMIT 1
        ];
        if (projects.isEmpty()) {
            return null;
        }
        for (partnerWebPortalMarketingController.ProjectCard card : partnerWebPortalMarketingController.cardsFor(projects)) {
            for (partnerWebPortalMarketingController.MediaFile file : card.images) {
                if (String.isNotBlank(file.mediaUrl)) {
                    return file.mediaUrl;
                }
            }
        }
        return null;
    }

    public class LeadFilter {
        @AuraEnabled public String key          { get; set; }
        @AuraEnabled public String label        { get; set; }
    }

    // What createLead did, from the channel partner lead rules (LeadLogicController, run by LeadTrigger):
    // CREATED, CREATED_WITH_NOTICE (another CP has the customer; message = the notice) or APPROVAL_REQUESTED (Direct
    // Sales has the customer: the lead is saved as Pending approval and sent to the managers; message = the notice). A
    // refused lead is an error instead.
    public class CreateLeadResult {
        @AuraEnabled public String outcome      { get; set; }
        @AuraEnabled public Id leadId           { get; set; }
        @AuraEnabled public String message      { get; set; }
    }

    // The conditions of a lead query with their bind values. It always starts with the leads the partner may see.
    private class LeadQuery {
        private final Map<String, Object> binds = new Map<String, Object>();
        private final List<String> conditions = new List<String>();

        private LeadQuery(PartnerPortalAccess access) {
            conditions.add(access.leads(binds));
        }

        private void add(String condition, String bindName, Object value) {
            binds.put(bindName, value);
            conditions.add(condition);
        }

        private String whereClause() {
            return ' WHERE ' + String.join(conditions, ' AND ');
        }
    }

    // =========================================================
    // FILTER CHIPS (Partner Portal Lead Filter records, in Order)
    // =========================================================
    @AuraEnabled(cacheable=true)
    public static List<LeadFilter> getLeadFilters() {
        List<LeadFilter> chips = new List<LeadFilter>();
        for (Partner_Portal_Lead_Filter__mdt filter : filters()) {
            LeadFilter chip = new LeadFilter();
            chip.key = filter.DeveloperName;
            chip.label = filter.MasterLabel;
            chips.add(chip);
        }
        return chips;
    }

    // =========================================================
    // ADVANCED FILTERS (Executive, Project, Date Range)
    // =========================================================
    public class FilterChoice {
        @AuraEnabled public String value { get; set; }
        @AuraEnabled public String label { get; set; }
    }

    public class FilterOptions {
        // A channel head can narrow the list to one of their executives; an executive only ever
        // sees their own leads, so there is nothing for them to choose between.
        @AuraEnabled public Boolean showExecutives = false;
        @AuraEnabled public List<FilterChoice> executives { get; set; }
        @AuraEnabled public List<FilterChoice> projects   { get; set; }
    }

    /** What the Advanced Filters panel offers this partner. */
    @AuraEnabled(cacheable=true)
    public static FilterOptions getFilterOptions() {
        FilterOptions options = new FilterOptions();
        options.executives = new List<FilterChoice>();
        options.projects = new List<FilterChoice>();
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null) {
            return options;
        }

        options.showExecutives = !access.isExecutive;
        if (options.showExecutives) {
            Id channelPartnerType = Schema.SObjectType.Account.getRecordTypeInfosByDeveloperName()
                .get('Channel_Partner').getRecordTypeId();
            Id head = access.accountId;
            for (Account executive : [
                SELECT Id, Name FROM Account
                WHERE RecordTypeId = :channelPartnerType AND Channel_Head__c = :head AND Id != :head
                WITH SYSTEM_MODE ORDER BY Name
            ]) {
                FilterChoice choice = new FilterChoice();
                choice.value = executive.Id;
                choice.label = executive.Name;
                options.executives.add(choice);
            }
        }

        // Only the projects the partner's own leads are actually in, so the list is never a
        // catalogue of projects they have nothing to do with.
        Map<String, Object> binds = new Map<String, Object>();
        String scope = access.leads(binds);
        List<AggregateResult> projectRows = (List<AggregateResult>) Database.queryWithBinds(
            'SELECT Project__c pid, MAX(Project__r.Name) pname FROM Lead WHERE ' + scope
            + ' AND Project__c != null GROUP BY Project__c ORDER BY MAX(Project__r.Name)',
            binds, AccessLevel.SYSTEM_MODE);
        for (AggregateResult row : projectRows) {
            FilterChoice choice = new FilterChoice();
            choice.value = String.valueOf(row.get('pid'));
            choice.label = String.valueOf(row.get('pname'));
            options.projects.add(choice);
        }
        return options;
    }

    /** The Advanced Filters the panel sends back. Every part is optional. */
    public class AdvancedFilter {
        @AuraEnabled public List<Id> executiveIds { get; set; }
        @AuraEnabled public List<Id> projectIds   { get; set; }
        // today | week | month | custom, or blank for any date
        @AuraEnabled public String dateRange      { get; set; }
        @AuraEnabled public Date fromDate         { get; set; }
        @AuraEnabled public Date toDate           { get; set; }
    }

    // =========================================================
    // GET LEADS (the logged-in partner's team only)
    // =========================================================
    // Not cacheable on purpose: the browser keeps a cacheable answer per page and per filter, so a lead added a
    // moment ago would be missing from the list and from its count until that copy expired.
    @AuraEnabled
    public static LeadsResponse getLeads(String filterKey, String searchKey, Integer pageNumber, Integer pageSize,
            AdvancedFilter advanced) {
        LeadsResponse response = new LeadsResponse();
        response.pageNumber = (pageNumber == null || pageNumber < 1) ? 1 : pageNumber;
        response.pageSize = (pageSize == null || pageSize < 1) ? DEFAULT_PAGE_SIZE : Math.min(pageSize, MAX_PAGE_SIZE);
        response.leads = new List<LeadRow>();
        response.totalRecords = 0;
        response.totalPages = 0;
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null) {
            return response;
        }

        LeadQuery query = queryFor(access, filterKey, searchKey, advanced);
        response.totalRecords = Database.countQueryWithBinds('SELECT COUNT() FROM Lead' + query.whereClause(), query.binds, AccessLevel.SYSTEM_MODE);
        response.totalPages = (Integer) Math.ceil((Decimal) response.totalRecords / response.pageSize);

        Integer offset = Math.min((response.pageNumber - 1) * response.pageSize, MAX_OFFSET);
        query.binds.put('pageSize', response.pageSize);
        query.binds.put('offsetRows', offset);
        Integer rowNo = offset;
        List<Lead> page = (List<Lead>) Database.queryWithBinds(LEAD_FIELDS + ' FROM Lead' + query.whereClause()
            + ' ORDER BY CreatedDate DESC, Id DESC LIMIT :pageSize OFFSET :offsetRows', query.binds, AccessLevel.SYSTEM_MODE);
        loadOwners(page);
        for (Lead record : page) {
            response.leads.add(rowOf(record, ++rowNo, access));
        }
        return response;
    }

    // =========================================================
    // PROJECT OPTIONS (active projects; an executive's own projects only)
    // =========================================================
    @AuraEnabled(cacheable=true)
    public static List<Map<String, String>> getProjectOptions() {
        List<Map<String, String>> options = new List<Map<String, String>>();
        Map<String, Object> binds = new Map<String, Object>();
        String visible = PartnerPortalAccess.current().projects(binds);
        for (Project__c p : (List<Project__c>) Database.queryWithBinds(
                'SELECT Id, Name FROM Project__c WHERE Active__c = true AND ' + visible + ' ORDER BY Name ASC LIMIT 200',
                binds, AccessLevel.SYSTEM_MODE)) {
            options.add(new Map<String, String>{
                'label' => p.Name,
                'value' => String.valueOf(p.Id)
            });
        }
        return options;
    }

    // =========================================================
    // BUDGET OPTIONS
    // =========================================================
    @AuraEnabled(cacheable=true)
    public static List<Map<String, String>> getBudgetOptions() {
        List<Map<String, String>> options = new List<Map<String, String>>();
        for (Schema.PicklistEntry entry : Lead.Budget_Aligned__c.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                options.add(new Map<String, String>{
                    'label' => entry.getLabel(),
                    'value' => entry.getValue()
                });
            }
        }
        return options;
    }

    // =========================================================
    // EXPORT CSV (the chosen filter and search; the page adds the byte-order mark Excel needs)
    // =========================================================
    @AuraEnabled
    public static String exportCSV(String filterKey, String searchKey, AdvancedFilter advanced) {
        List<String> lines = new List<String>{ csvLine(EXPORT_COLUMNS) };
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId != null) {
            LeadQuery query = queryFor(access, filterKey, searchKey, advanced);
            query.binds.put('exportLimit', EXPORT_LIMIT);
            Integer rowNo = 0;
            List<Lead> leads = (List<Lead>) Database.queryWithBinds(LEAD_FIELDS + ' FROM Lead' + query.whereClause()
                + ' ORDER BY CreatedDate DESC, Id DESC LIMIT :exportLimit', query.binds, AccessLevel.SYSTEM_MODE);
            loadOwners(leads);
            for (Lead record : leads) {
                LeadRow row = rowOf(record, ++rowNo, access);
                lines.add(csvLine(new List<String>{ String.valueOf(row.rowNo), row.leadNo, row.leadName, row.partner, row.project, row.mobile, row.createdDate,
                    row.stage }));
            }
        }
        return String.join(lines, '\r\n') + '\r\n';
    }

    // =========================================================
    // CREATE LEAD
    // =========================================================
    // The lead belongs to the logged-in partner's channel partner account and gets the Lead Source of the Partner
    // Portal Setting, which makes it a channel partner lead: LeadTrigger then applies the CP lead rules (mandatory
    // fields, the duplicate check on Phone + Project and its outcomes; see LeadLogicController).
    @AuraEnabled
    public static CreateLeadResult createLead(
        String fullName,
        String company,
        String email,
        String phone,
        String address,
        String project,
        String budget,
        String description
    ) {
        if (String.isBlank(fullName)) throw createHandledException('Full Name is required');
        if (String.isBlank(phone))    throw createHandledException('Mobile Number is required');
        if (String.isBlank(email))    throw createHandledException('Email ID is required');
        if (String.isBlank(project))  throw createHandledException('Please select an Interested Project');
        if (String.isBlank(budget))   throw createHandledException('Please select a valid Budget Aligned');
        if (!LeadLogicController.isPhoneNumber(phone)) throw createHandledException(CP_LEAD_PHONE_INVALID);
        // Only a partner whose portal access is active adds leads (not after Access Denied or Terminated, nor an
        // internal user previewing the site)
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null) {
            throw createHandledException(PARTNER_PORTAL_NO_ACCESS);
        }
        // An executive works only in the projects their channel head gave them
        if (!access.canSeeProject(projectIdOf(project))) {
            throw createHandledException('Please select one of your projects');
        }

        String cleanPhone = phone.trim();

        // =====================================================
        // 1. PREPARE NEW LEAD
        // =====================================================
        Lead newLead = new Lead();
        newLead.LastName    = fullName.trim();
        newLead.Company     = String.isNotBlank(company) ? company.trim() : 'Individual';
        // A lead raised in the Partner Portal came from a channel partner, whoever is logged in and whatever a
        // setting says, so both the source and its sub-source are fixed here. The sub-source is a required
        // dependent picklist of the source: left blank the save is refused and no lead reaches the business.
        newLead.LeadSource         = CHANNEL_PARTNER_SOURCE;
        newLead.Lead_Sub_Source__c = CHANNEL_PARTNER_SOURCE;
        newLead.Email       = String.isNotBlank(email) ? email.trim() : null;
        newLead.Phone       = cleanPhone;
        newLead.Street      = String.isNotBlank(address) ? address.trim() : null;

        // Set OwnerId to the logged-in Partner User, and the Channel Partner to their channel partner account
        newLead.OwnerId = UserInfo.getUserId();
        Account partner = partnerAccount();
        if (partner != null && partner.RecordTypeId == partnerPortalRegistrationController.partnerRecordTypeId()) {
            newLead.Channel_Partner__c = partner.Id;
        }

        if (String.isNotBlank(project)) {
            try { newLead.Project__c = (Id) project.trim(); }
            catch (Exception e) { System.debug('>>> Invalid Project Id: ' + project); }
        }

        if (String.isNotBlank(budget)) {
            newLead.Budget_Aligned__c = budget.trim();
        }

        newLead.Description = String.isNotBlank(description) ? description.trim() : null;

        // =====================================================
        // 2. INSERT LEAD IN SYSTEM MODE (LeadTrigger applies the CP lead rules)
        // =====================================================
        Database.DMLOptions dml = new Database.DMLOptions();
        dml.DuplicateRuleHeader.allowSave = true;
        dml.DuplicateRuleHeader.runAsCurrentUser = true;
        dml.optAllOrNone = true;

        try {
            Database.SaveResult sr = Database.insert(newLead, dml, AccessLevel.SYSTEM_MODE);
            LeadLogicController.ChannelPartnerOutcome outcome = channelPartnerOutcome();
            CreateLeadResult result = new CreateLeadResult();
            result.outcome = outcome == null ? LeadLogicController.CP_CREATED : outcome.status;
            result.leadId = sr.getId();
            result.message = outcome == null ? null : outcome.message;
            return result;
        } catch (DmlException e) {
            throw createHandledException(e.getDmlMessage(0));
        } catch (Exception e) {
            throw createHandledException(e.getMessage());
        }
    }

    // The CP lead rules' outcome for the lead just inserted, the only one of its insert (null when they did not run)
    private static LeadLogicController.ChannelPartnerOutcome channelPartnerOutcome() {
        List<LeadLogicController.ChannelPartnerOutcome> outcomes = LeadLogicController.channelPartnerOutcomes;
        return outcomes == null || outcomes.isEmpty() ? null : outcomes[0];
    }

    // =========================================================
    // HELPERS
    // =========================================================

    // The logged-in partner's account; null for anyone else (such as an internal user previewing the site), who has
    // no leads here
    private static Account partnerAccount() {
        User me = [SELECT ContactId, Contact.AccountId, Contact.Account.RecordTypeId FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE];
        return me.ContactId == null || me.Contact.AccountId == null ? null : me.Contact.Account;
    }

    // The leads the partner may see that match the filter and contain the search text in any column of the table
    /**
     * Narrows the list by the Advanced Filters panel: which executives, which projects, and when
     * the lead came in.
     *
     * The executive filter is only honoured for a channel head. An executive sees their own leads
     * and nothing else, so letting one pass another executive's id would be a way round that - it
     * is ignored rather than trusted.
     */
    private static void applyAdvanced(LeadQuery query, AdvancedFilter advanced) {
        if (advanced == null) {
            return;
        }
        PartnerPortalAccess access = PartnerPortalAccess.current();

        if (advanced.executiveIds != null && !advanced.executiveIds.isEmpty() && !access.isExecutive) {
            query.add('Channel_Partner__c IN :executiveIds', 'executiveIds', advanced.executiveIds);
        }
        if (advanced.projectIds != null && !advanced.projectIds.isEmpty()) {
            query.add('Project__c IN :projectIds', 'projectIds', advanced.projectIds);
        }

        Date today = Date.today();
        Date rangeStart;
        Date rangeEnd;
        String range = advanced.dateRange == null ? '' : advanced.dateRange.trim().toLowerCase();
        if (range == 'today') {
            rangeStart = today;
            rangeEnd = today;
        } else if (range == 'week') {
            // The week the partner is in, Monday to Sunday.
            rangeStart = today.toStartOfWeek();
            rangeEnd = rangeStart.addDays(6);
        } else if (range == 'month') {
            rangeStart = today.toStartOfMonth();
            rangeEnd = rangeStart.addMonths(1).addDays(-1);
        } else if (range == 'custom') {
            rangeStart = advanced.fromDate;
            rangeEnd = advanced.toDate;
            // A range given the wrong way round is read as the range the partner meant.
            if (rangeStart != null && rangeEnd != null && rangeStart > rangeEnd) {
                Date swap = rangeStart;
                rangeStart = rangeEnd;
                rangeEnd = swap;
            }
        }
        if (rangeStart != null) {
            query.add('CreatedDate >= :createdFrom', 'createdFrom', Datetime.newInstance(rangeStart, Time.newInstance(0, 0, 0, 0)));
        }
        if (rangeEnd != null) {
            query.add('CreatedDate <= :createdTo', 'createdTo', Datetime.newInstance(rangeEnd, Time.newInstance(23, 59, 59, 999)));
        }
    }

    private static LeadQuery queryFor(PartnerPortalAccess access, String filterKey, String searchKey,
            AdvancedFilter advanced) {
        LeadQuery query = new LeadQuery(access);
        Partner_Portal_Lead_Filter__mdt filter = filterNamed(filterKey);
        if (filter != null) {
            // A chip shows the open leads at its Lead statuses and the booked leads whose opportunity is at its stages
            List<String> statuses = listOf(filter.Lead_Statuses__c);
            List<String> stages = listOf(filter.Opportunity_Stages__c);
            List<String> either = new List<String>();
            if (!statuses.isEmpty()) {
                query.binds.put('statuses', statuses);
                either.add('Status IN :statuses');
            }
            if (!stages.isEmpty()) {
                query.binds.put('opportunityStages', stages);
                either.add('(IsConverted = true AND ConvertedOpportunity.StageName IN :opportunityStages)');
            }
            if (!either.isEmpty()) {
                query.conditions.add('(' + String.join(either, ' OR ') + ')');
            }
            if (filter.Booked__c) {
                query.add('IsConverted = true AND ConvertedOpportunity.StageName IN :bookingStages', 'bookingStages',
                    partnerWebPortalMyTeamController.bookingStages());
            }
        }

        applyAdvanced(query, advanced);

        String term = searchKey == null ? '' : searchKey.trim();
        if (term.length() > 0) {
            List<String> matches = new List<String>{
                'Name LIKE :term', 'Lead_Number__c LIKE :term', 'Company LIKE :term', 'Email LIKE :term',
                'Phone LIKE :term', 'MobilePhone LIKE :term',
                'Status LIKE :term', 'Channel_Partner__r.Name LIKE :term', 'Project__r.Name LIKE :term'
            };
            query.binds.put('term', '%' + escapeLike(term) + '%');
            // A phone number typed with spaces or dashes still finds the digits stored on the lead
            String digits = term.replaceAll('[^0-9]', '');
            if (digits.length() >= 4 && digits != term) {
                query.binds.put('digits', '%' + digits + '%');
                matches.add('Phone LIKE :digits');
                matches.add('MobilePhone LIKE :digits');
            }
            // The Lead No. column is the lead's Id
            Id leadId = leadIdOf(term);
            if (leadId != null) {
                query.binds.put('leadId', leadId);
                matches.add('Id = :leadId');
            }
            query.conditions.add('(' + String.join(matches, ' OR ') + ')');
        }
        return query;
    }

    private static List<Partner_Portal_Lead_Filter__mdt> filters() {
        if (filterOverride != null) {
            return filterOverride;
        }
        return [
            SELECT DeveloperName, MasterLabel, Order__c, Lead_Statuses__c, Booked__c, Opportunity_Stages__c
            FROM Partner_Portal_Lead_Filter__mdt
            WITH SYSTEM_MODE
            ORDER BY Order__c ASC NULLS LAST, MasterLabel
        ];
    }

    // The filter with this key; none (so all the team's leads) for a blank or unknown key
    private static Partner_Portal_Lead_Filter__mdt filterNamed(String filterKey) {
        if (String.isBlank(filterKey)) {
            return null;
        }
        for (Partner_Portal_Lead_Filter__mdt filter : filters()) {
            if (filter.DeveloperName == filterKey) {
                return filter;
            }
        }
        return null;
    }

    // The values of a comma-separated setting
    private static List<String> listOf(String text) {
        List<String> values = new List<String>();
        if (String.isNotBlank(text)) {
            for (String value : text.split(',')) {
                if (String.isNotBlank(value)) {
                    values.add(value.trim());
                }
            }
        }
        return values;
    }

    private static Id projectIdOf(String projectId) {
        try {
            Id candidate = Id.valueOf(projectId.trim());
            return candidate.getSObjectType() == Project__c.SObjectType ? candidate : null;
        } catch (Exception e) {
            return null;
        }
    }

    // The search text taken literally: % and _ are not wildcards
    private static String escapeLike(String value) {
        return value.replace('\\', '\\\\').replace('%', '\\%').replace('_', '\\_');
    }

    private static Id leadIdOf(String value) {
        if (value.length() != 15 && value.length() != 18) {
            return null;
        }
        try {
            Id candidate = Id.valueOf(value);
            return candidate.getSObjectType() == Lead.SObjectType ? candidate : null;
        } catch (Exception e) {
            return null;
        }
    }

    // Whether the owners of these leads are partner users, in one query (see partnerWebPortalLeadEditController)
    private static void loadOwners(List<Lead> leads) {
        Set<Id> ownerIds = new Set<Id>();
        for (Lead record : leads) {
            ownerIds.add(record.OwnerId);
        }
        partnerWebPortalLeadEditController.loadOwners(ownerIds);
    }

    private static LeadRow rowOf(Lead record, Integer rowNo, PartnerPortalAccess access) {
        LeadRow row = new LeadRow();
        row.leadId      = record.Id;
        row.readOnlyReason = partnerWebPortalLeadEditController.readOnlyReasonOf(record, access);
        row.canEdit     = row.readOnlyReason == null;
        row.canUploadDocuments = partnerWebPortalLeadDocuments.uploadReason(record, access) == null;
        row.rowNo       = rowNo;
        row.createdDate = record.CreatedDate != null ? record.CreatedDate.format('dd MMM yyyy') : '';
        row.leadName    = record.Name;
        row.leadNo      = String.isNotBlank(record.Lead_Number__c) ? record.Lead_Number__c : '-';
        row.partner     = record.Channel_Partner__r != null ? record.Channel_Partner__r.Name : '-';
        row.project     = record.Project__r != null ? record.Project__r.Name : '-';
        row.mobile      = String.isNotBlank(record.Phone) ? record.Phone : (String.isNotBlank(record.MobilePhone) ? record.MobilePhone : '-');
        // A CP lead waiting for the managers' approval shows that instead of its stage
        row.stage       = record.CP_Approval_Status__c == LeadLogicController.CP_APPROVAL_PENDING ? CP_LEAD_PENDING_STAGE
            : (String.isNotBlank(record.Status) ? record.Status : '-');
        return row;
    }

    // A CSV line: every value quoted with its quotes doubled, and a value Excel would run as a formula kept as text
    private static String csvLine(List<String> values) {
        List<String> cells = new List<String>();
        for (String value : values) {
            String cell = value == null ? '' : value;
            if (FORMULA_START.matcher(cell).find()) {
                cell = '\'' + cell;
            }
            cells.add('"' + cell.replace('"', '""') + '"');
        }
        return String.join(cells, ',');
    }

    private static AuraHandledException createHandledException(String message) {
        AuraHandledException ex = new AuraHandledException(message);
        ex.setMessage(message);
        return ex;
    }
}