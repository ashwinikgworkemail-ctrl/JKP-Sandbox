// The Site Visits page of the partner portal. A channel head sees the site visits of their team: visits whose Channel
// Partner, or whose lead's Channel Partner, is their account or the account of one of their executives (a channel
// partner account whose Channel Head is theirs). An executive sees only their own visits, in the projects their
// channel head gave them (see PartnerPortalAccess). Partners cannot see their executives' records, so this runs
// without sharing and in system mode, and every visit and lead query is limited by PartnerPortalAccess.
// A new site visit is a request, for the project of its lead, that John Keells Properties approves
// (PartnerSiteVisitService).
public without sharing class partnerWebPortalSiteVisit {

    private static final String SETTINGS_RECORD = 'Default';
    private static final String ALL_FILTER = 'All';
    private static final Integer DEFAULT_PAGE_SIZE = 10;
    private static final Integer MAX_PAGE_SIZE = 200;
    private static final Integer MAX_OFFSET = 2000;
    private static final Integer EXPORT_LIMIT = 10000;
    private static final String VISIT_FIELDS = 'SELECT Id, Name, CreatedDate, Status__c, Visit_Date__c, Visit_Time__c, Lead__r.Name,'
        + ' Lead__r.Project__r.Name, Project__r.Name, Channel_Partner__r.Name, Lead__r.Channel_Partner__r.Name';
    private static final List<String> EXPORT_COLUMNS = new List<String>{
        'Sr.', 'Visit Created Date', 'Visit Name', 'Customer (Lead)', 'Channel Partner', 'Project', 'Visit Date', 'Visit Status'
    };
    // A cell Excel would run as a formula: = @ tab or return first, or + - followed by more than a number
    private static final Pattern FORMULA_START = Pattern.compile('^([=@\\t\\r]|[+-](?![0-9 ()]*$))');
    // The portal's message for a lead that cannot have a site visit request
    @TestVisible
    private static final String PARTNER_VISIT_LEAD_NOT_OPEN = 'Site visits can only be requested for your own open leads.';
    // The Partner Portal Setting that gives new visits their status; tests set their own
    @TestVisible
    private static Partner_Portal_Setting__mdt setting = Partner_Portal_Setting__mdt.getInstance(SETTINGS_RECORD);

    public class SiteVisitsResponse {
        @AuraEnabled public List<VisitRow> visits  { get; set; }
        @AuraEnabled public Integer totalRecords   { get; set; }
        @AuraEnabled public Integer pageSize       { get; set; }
        @AuraEnabled public Integer pageNumber     { get; set; }
        @AuraEnabled public Integer totalPages     { get; set; }
    }

    public class VisitRow {
        @AuraEnabled public Id visitId          { get; set; }
        @AuraEnabled public Integer rowNo       { get; set; }
        @AuraEnabled public String createdDate  { get; set; }
        @AuraEnabled public String visitName    { get; set; }
        @AuraEnabled public String leadName     { get; set; }
        @AuraEnabled public String channelPartner { get; set; }
        @AuraEnabled public String projectName  { get; set; }
        @AuraEnabled public String visitDate    { get; set; }
        @AuraEnabled public String status       { get; set; }
    }

    // ---------- the Visit Details page ----------

    public class VisitStep {
        @AuraEnabled public String label   { get; set; }
        // Everything the visit has already passed, so the log reads as a progression rather than one lit dot
        @AuraEnabled public Boolean done   { get; set; }
        @AuraEnabled public Boolean current { get; set; }
        @AuraEnabled public String note    { get; set; }
    }

    public class VisitDetail {
        @AuraEnabled public Id visitId       { get; set; }
        @AuraEnabled public String visitName { get; set; }
        @AuraEnabled public String status    { get; set; }
        // Whoever the visit is for: its lead, or the opportunity it became
        @AuraEnabled public String customer  { get; set; }
        @AuraEnabled public String projectName { get; set; }
        @AuraEnabled public String completedAt { get; set; }
        @AuraEnabled public List<VisitStep> activity { get; set; }
        // Whether the visit is still to happen, so the page offers Cancel Visit and Reschedule Visit
        @AuraEnabled public Boolean canChange { get; set; }
        // The date and time the visit is on now, which the reschedule form starts on
        @AuraEnabled public String visitDate { get; set; }
        @AuraEnabled public String visitTime { get; set; }
    }

    // One of the team's visits, for the Visit Details page. A visit that is not the team's gives null, so one partner
    // can never open another's.
    @AuraEnabled
    public static VisitDetail getVisitDetail(Id visitId) {
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null || visitId == null) {
            return null;
        }
        Map<String, Object> binds = new Map<String, Object>{ 'detailVisitId' => visitId };
        List<Visit__c> found = Database.queryWithBinds(
            'SELECT Id, Name, Status__c, Completed_At_Date_Time__c, Visit_Date__c, Visit_Time__c,'
                + ' Lead__c, Lead__r.Name, Opportunity__c, Opportunity__r.Name, Project__c, Project__r.Name,'
                + ' Lead__r.Project__r.Name'
                + ' FROM Visit__c WHERE Id = :detailVisitId AND ' + access.visits(binds) + ' LIMIT 1',
            binds, AccessLevel.SYSTEM_MODE);
        if (found.isEmpty()) {
            return null;
        }
        Visit__c visit = found[0];

        VisitDetail view = new VisitDetail();
        view.visitId = visit.Id;
        view.visitName = String.isNotBlank(visit.Name) ? visit.Name : null;
        view.status = String.isNotBlank(visit.Status__c) ? visit.Status__c : '-';
        // The lead the visit is for, or the opportunity it became once the lead converted
        view.customer = visit.Lead__r != null && String.isNotBlank(visit.Lead__r.Name) ? visit.Lead__r.Name
            : (visit.Opportunity__r != null ? visit.Opportunity__r.Name : null);
        view.projectName = visit.Project__r != null ? visit.Project__r.Name
            : (visit.Lead__r != null && visit.Lead__r.Project__r != null ? visit.Lead__r.Project__r.Name : null);
        view.completedAt = visit.Completed_At_Date_Time__c == null ? null
            : visit.Completed_At_Date_Time__c.format('d MMM yyyy, h:mm a');
        view.activity = visitActivityOf(visit);
        view.canChange = isStillToHappen(visit);
        view.visitDate = visit.Visit_Date__c == null ? null
            : Datetime.newInstance(visit.Visit_Date__c, Time.newInstance(12, 0, 0, 0)).format('yyyy-MM-dd');
        view.visitTime = visit.Visit_Time__c == null ? null
            : String.valueOf(visit.Visit_Time__c.hour()).leftPad(2, '0') + ':'
                + String.valueOf(visit.Visit_Time__c.minute()).leftPad(2, '0') + ':00.000';
        return view;
    }

    // Every value the Visit Status picklist holds, in its own order, with the one the visit is on marked current.
    // The values come from the field itself, so a status added in Setup appears here without a deploy.
    private static List<VisitStep> visitActivityOf(Visit__c visit) {
        List<Schema.PicklistEntry> entries = new List<Schema.PicklistEntry>();
        for (Schema.PicklistEntry entry : Visit__c.Status__c.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                entries.add(entry);
            }
        }
        Integer at = -1;
        for (Integer i = 0; i < entries.size(); i++) {
            if (entries[i].getValue() == visit.Status__c) {
                at = i;
            }
        }
        List<VisitStep> steps = new List<VisitStep>();
        for (Integer i = 0; i < entries.size(); i++) {
            VisitStep step = new VisitStep();
            step.label = entries[i].getLabel();
            step.current = i == at;
            // Everything above the one the visit is on counts as passed
            step.done = at >= 0 && i < at;
            if (step.current && visit.Completed_At_Date_Time__c != null) {
                step.note = visit.Completed_At_Date_Time__c.format('d MMM yyyy, h:mm a');
            } else if (step.current && visit.Visit_Date__c != null) {
                step.note = 'Visit date ' + Datetime.newInstance(visit.Visit_Date__c, Time.newInstance(0, 0, 0, 0)).format('d MMM yyyy');
            }
            steps.add(step);
        }
        return steps;
    }

    // The conditions of a visit query with their bind values. It always starts with the visits the partner may see.
    private class VisitQuery {
        private final Map<String, Object> binds = new Map<String, Object>();
        private final List<String> conditions = new List<String>();

        private VisitQuery(PartnerPortalAccess access) {
            conditions.add(access.visits(binds));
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
    // 1. GET CUSTOMER OPTIONS (the partner's own open leads, not their executives'; an executive's only in their
    //    projects; not one JKP took over, nor one with a request waiting for approval or a visit scheduled). Each comes
    //    with its project, which the form shows read-only (a lead's site visits are for the project it was created
    //    for), and the reason that project cannot have site visits now, if any
    // =========================================================
    @AuraEnabled(cacheable=true)
    public static List<Map<String, String>> getCustomerOptions() {
        List<Map<String, String>> options = new List<Map<String, String>>();
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null) {
            return options;
        }
        Map<String, Object> binds = new Map<String, Object>();
        List<Lead> leads = (List<Lead>) Database.queryWithBinds(
            'SELECT Id, Name, Project__c, Project__r.Name, Project__r.Active__c, OwnerId FROM Lead WHERE IsConverted = false AND '
                + access.ownLeads(binds)
                + ' AND Id NOT IN (SELECT Lead__c FROM Visit__c WHERE Lead__c != null AND '
                + PartnerSiteVisitService.openVisitCondition(binds) + ') ORDER BY Name ASC LIMIT 500',
            binds, AccessLevel.SYSTEM_MODE
        );
        Set<Id> ownerIds = new Set<Id>();
        for (Lead l : leads) {
            ownerIds.add(l.OwnerId);
        }
        partnerWebPortalLeadEditController.loadOwners(ownerIds);
        for (Lead l : leads) {
            // Not a lead JKP owns: a queue or an internal user (Owner.Type cannot tell: a partner does not see an internal
            // owner through it)
            if (!partnerWebPortalLeadEditController.isPartnerUser(l.OwnerId)) {
                continue;
            }
            String projectReason = PartnerSiteVisitService.projectNotOpenReason(l.Project__r);
            options.add(new Map<String, String>{
                'label'       => l.Name,
                'value'       => String.valueOf(l.Id),
                'projectId'   => l.Project__c != null ? String.valueOf(l.Project__c) : '',
                'projectName' => l.Project__r != null ? l.Project__r.Name : '',
                'projectUnavailableReason' => projectReason != null ? projectReason : ''
            });
        }
        return options;
    }

    // =========================================================
    // 2. GET PROJECT OPTIONS (active projects; an executive's own projects only)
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
    // 2b. GET REQUIREMENT TYPE OPTIONS (the visit's Requirement Type picklist)
    // =========================================================
    @AuraEnabled(cacheable=true)
    public static List<Map<String, String>> getRequirementTypeOptions() {
        return PartnerSiteVisitService.requirementTypes();
    }

    // =========================================================
    // 2c. ADVANCED FILTERS (Executive, Project, Date Range)
    // =========================================================
    public class FilterChoice {
        @AuraEnabled public String value { get; set; }
        @AuraEnabled public String label { get; set; }
    }

    public class FilterOptions {
        // A channel head can narrow the list to one of their executives; an executive only ever sees
        // their own visits, so there is nothing for them to choose between.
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

        // Only the projects the partner's own visits are in, so the list is never a catalogue of
        // projects they have nothing to do with. A visit takes its project from the visit itself, or
        // from its lead when the visit has none - the same two places the table reads it from.
        Map<String, Object> binds = new Map<String, Object>();
        String scope = access.visits(binds);
        Map<Id, String> named = new Map<Id, String>();
        for (AggregateResult row : (List<AggregateResult>) Database.queryWithBinds(
                'SELECT Project__c pid, MAX(Project__r.Name) pname FROM Visit__c WHERE ' + scope
                + ' AND Project__c != null GROUP BY Project__c', binds, AccessLevel.SYSTEM_MODE)) {
            named.put((Id) row.get('pid'), String.valueOf(row.get('pname')));
        }
        for (AggregateResult row : (List<AggregateResult>) Database.queryWithBinds(
                'SELECT Lead__r.Project__c pid, MAX(Lead__r.Project__r.Name) pname FROM Visit__c WHERE ' + scope
                + ' AND Project__c = null AND Lead__r.Project__c != null GROUP BY Lead__r.Project__c',
                binds, AccessLevel.SYSTEM_MODE)) {
            named.put((Id) row.get('pid'), String.valueOf(row.get('pname')));
        }
        // The two queries are sorted separately, so the merged list is put in order here
        List<String> labels = new List<String>(new Set<String>(named.values()));
        labels.sort();
        Map<String, Id> byLabel = new Map<String, Id>();
        for (Id projectId : named.keySet()) {
            byLabel.put(named.get(projectId), projectId);
        }
        for (String label : labels) {
            FilterChoice choice = new FilterChoice();
            choice.value = byLabel.get(label);
            choice.label = label;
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

    /**
     * Narrows the visits by the Advanced Filters panel.
     *
     * Executive and Project each read the visit's own field first and fall back to its lead's, which
     * is how the table decides what to show in those two columns - so what a filter matches is always
     * what the partner can see in the row.
     *
     * The date range is the date the visit is scheduled for (Visit Date), not the date the request was
     * raised. The executive filter is only honoured for a channel head: an executive sees their own
     * visits and nothing else, so an executive id sent by hand is ignored rather than trusted.
     */
    private static void applyAdvanced(VisitQuery query, AdvancedFilter advanced) {
        if (advanced == null) {
            return;
        }
        PartnerPortalAccess access = PartnerPortalAccess.current();

        if (advanced.executiveIds != null && !advanced.executiveIds.isEmpty() && !access.isExecutive) {
            query.add('(Channel_Partner__c IN :executiveIds'
                + ' OR (Channel_Partner__c = null AND Lead__r.Channel_Partner__c IN :executiveIds))',
                'executiveIds', advanced.executiveIds);
        }
        if (advanced.projectIds != null && !advanced.projectIds.isEmpty()) {
            query.add('(Project__c IN :projectIds'
                + ' OR (Project__c = null AND Lead__r.Project__c IN :projectIds))',
                'projectIds', advanced.projectIds);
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
            query.add('Visit_Date__c >= :visitFrom', 'visitFrom', rangeStart);
        }
        if (rangeEnd != null) {
            query.add('Visit_Date__c <= :visitTo', 'visitTo', rangeEnd);
        }
    }

    // =========================================================
    // 3. FETCH VISITS (the logged-in partner's team only)
    // =========================================================
    @AuraEnabled(cacheable=true)
    public static SiteVisitsResponse getSiteVisit(
        String stageFilter,
        String searchKey,
        Integer pageNumber,
        Integer pageSize,
        AdvancedFilter advanced
    ) {
        SiteVisitsResponse response = new SiteVisitsResponse();
        response.pageNumber = (pageNumber == null || pageNumber < 1) ? 1 : pageNumber;
        response.pageSize   = (pageSize   == null || pageSize   < 1) ? DEFAULT_PAGE_SIZE : Math.min(pageSize, MAX_PAGE_SIZE);
        response.visits = new List<VisitRow>();
        response.totalRecords = 0;
        response.totalPages = 0;
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null) {
            return response;
        }

        VisitQuery query = queryFor(access, stageFilter, searchKey, advanced);
        response.totalRecords = Database.countQueryWithBinds('SELECT COUNT() FROM Visit__c' + query.whereClause(), query.binds, AccessLevel.SYSTEM_MODE);
        response.totalPages   = (Integer) Math.ceil((Decimal) response.totalRecords / response.pageSize);

        Integer offset = Math.min((response.pageNumber - 1) * response.pageSize, MAX_OFFSET);
        query.binds.put('pageSize', response.pageSize);
        query.binds.put('offsetRows', offset);
        Integer rowNo = offset;
        for (Visit__c visit : (List<Visit__c>) Database.queryWithBinds(VISIT_FIELDS + ' FROM Visit__c' + query.whereClause()
                + ' ORDER BY CreatedDate DESC, Id DESC LIMIT :pageSize OFFSET :offsetRows', query.binds, AccessLevel.SYSTEM_MODE)) {
            response.visits.add(rowOf(visit, ++rowNo));
        }
        return response;
    }

    // =========================================================
    // 4. STATUS FILTER TABS (All, then the Visit Status picklist)
    // =========================================================
    @AuraEnabled(cacheable=true)
    public static List<String> getStageOptions() {
        List<String> options = new List<String>{ ALL_FILTER };
        for (Schema.PicklistEntry entry : Visit__c.Status__c.getDescribe().getPicklistValues()) {
            if (entry.isActive()) {
                options.add(entry.getValue());
            }
        }
        return options;
    }

    // =========================================================
    // 5. EXPORT CSV (the chosen filter and search; the page adds the byte-order mark Excel needs)
    // =========================================================
    @AuraEnabled
    public static String exportCSV(String stageFilter, String searchKey, AdvancedFilter advanced) {
        List<String> lines = new List<String>{ csvLine(EXPORT_COLUMNS) };
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId != null) {
            VisitQuery query = queryFor(access, stageFilter, searchKey, advanced);
            query.binds.put('exportLimit', EXPORT_LIMIT);
            Integer rowNo = 0;
            for (Visit__c visit : (List<Visit__c>) Database.queryWithBinds(VISIT_FIELDS + ' FROM Visit__c' + query.whereClause()
                    + ' ORDER BY CreatedDate DESC, Id DESC LIMIT :exportLimit', query.binds, AccessLevel.SYSTEM_MODE)) {
                VisitRow row = rowOf(visit, ++rowNo);
                lines.add(csvLine(new List<String>{ String.valueOf(row.rowNo), row.createdDate, row.visitName, row.leadName, row.channelPartner,
                    row.projectName, row.visitDate, row.status }));
            }
        }
        return String.join(lines, '\r\n') + '\r\n';
    }

    // =========================================================
    // 6. REQUEST A SITE VISIT
    // =========================================================
    // For one of the partner's own open leads (not their executives'), for the lead's project; every field of the form is
    // required. The request gets the partner as Channel Partner, the lead's project and the chosen requirement type,
    // date, time and description, and goes to John Keells Properties for approval (PartnerSiteVisitService). Returns
    // the new visit's Id.
    @AuraEnabled
    public static Id createSiteVisit(
        String leadId,
        String projectId,
        String requirementType,
        Date visitDate,
        String visitTime,
        String description
    ) {
        if (String.isBlank(leadId)) {
            throw createHandledException('Choose the customer.');
        }
        PartnerPortalAccess access = PartnerPortalAccess.current();
        Lead customer = ownLead(leadId, access);
        if (customer == null) {
            throw createHandledException('Choose the customer from your own leads.');
        }
        // Not a lead JKP took over, one waiting for the managers' approval, or one another partner won
        String reason = partnerWebPortalLeadEditController.readOnlyReasonOf(customer, access);
        if (reason != null) {
            throw createHandledException(PARTNER_VISIT_LEAD_NOT_OPEN);
        }
        Id chosenProject = projectIdOf(projectId);
        if (chosenProject == null) {
            throw createHandledException('Choose the project.');
        }
        // The lead's project, which the form shows read-only: PartnerSiteVisitService refuses another one, and the lead's
        // project while it is not open for site visits. Only an old lead without a project (from before leads needed
        // one) takes the project the partner chose, as before: an active project the partner works in (an executive
        // only in the projects their channel head gave them)
        if (customer.Project__c == null
                && (!access.canSeeProject(chosenProject) || !offeredProjectIds().contains(String.valueOf(chosenProject)))) {
            throw createHandledException('Choose one of your projects.');
        }
        if (String.isBlank(requirementType)) {
            throw createHandledException('Choose the requirement type.');
        }
        if (visitDate == null) {
            throw createHandledException('Choose the visit date.');
        }
        if (String.isBlank(visitTime)) {
            throw createHandledException('Enter the visit time.');
        }
        Time visitAt = timeOf(visitTime);
        if (visitAt == null) {
            throw createHandledException('Enter a valid visit time, for example 10:30 AM.');
        }
        if (String.isBlank(description)) {
            throw createHandledException('Enter a description.');
        }
        try {
            return PartnerSiteVisitService.request(customer, chosenProject, requirementType, visitDate, visitAt, description).Id;
        } catch (PartnerSiteVisitService.VisitException e) {
            throw createHandledException(e.getMessage());
        }
    }

    // =========================================================
    // 6. CANCEL OR MOVE A VISIT THAT IS STILL TO HAPPEN (the two buttons of the Visit Details page)
    // =========================================================

    // The portal's messages for the two buttons
    @TestVisible
    private static final String PARTNER_VISIT_NOT_OPEN = 'This site visit can no longer be cancelled or moved. Please reload the page.';
    @TestVisible
    private static final String PARTNER_VISIT_NO_CANCEL_STATUS = 'Site visits cannot be cancelled right now. Please contact your CP Executive.';
    @TestVisible
    private static final String PARTNER_VISIT_CANCELLED = 'Your site visit has been cancelled.';
    @TestVisible
    private static final String PARTNER_VISIT_MOVED = 'Your site visit has been moved to {0}, {1}.';
    private static final String PARTNER_VISIT_CANCELLED_TITLE = 'Site visit cancelled: {0}';
    private static final String PARTNER_VISIT_CANCELLED_BODY = '{0} cancelled the site visit for {1} on {2}. Reason: {3}';
    private static final String PARTNER_VISIT_MOVED_TITLE = 'Site visit moved: {0}';
    private static final String PARTNER_VISIT_MOVED_BODY = '{0} moved the site visit for {1} from {2} to {3}, {4}. Reason: {5}';

    // Cancels one of the team's visits that is still to happen, with the partner's reason. The lead is left on the
    // stage it is on: with no visit of its own open any more, the partner can request another one, as after a visit the
    // customer did not come to.
    @AuraEnabled
    public static String cancelVisit(Id visitId, String reason) {
        if (String.isBlank(reason)) {
            throw createHandledException('Please say why you are cancelling the visit.');
        }
        String cancelled = cancelledStatus();
        if (cancelled == null) {
            throw createHandledException(PARTNER_VISIT_NO_CANCEL_STATUS);
        }
        Visit__c visit = openVisit(visitId);
        if (visit == null) {
            throw createHandledException(PARTNER_VISIT_NOT_OPEN);
        }
        try {
            Database.update(new Visit__c(
                Id = visit.Id,
                Status__c = cancelled,
                Reason_of_Cancellation__c = reason.trim(),
                Cancelled_At_Date_Time__c = Datetime.now()
            ), AccessLevel.SYSTEM_MODE);
        } catch (DmlException e) {
            throw createHandledException(e.getDmlMessage(0));
        }
        tellApprovers(visit,
            String.format(PARTNER_VISIT_CANCELLED_TITLE, new List<Object>{ customerOf(visit) }),
            String.format(PARTNER_VISIT_CANCELLED_BODY, new List<Object>{ UserInfo.getName(), customerOf(visit),
                PartnerSiteVisitService.dateText(visit.Visit_Date__c), reason.trim() }));
        return PARTNER_VISIT_CANCELLED;
    }

    // Moves one of the team's visits that is still to happen to another date and time, with the partner's reason. The
    // visit keeps the status it has: it is still a visit to come, so it stays the lead's open visit (no second one can
    // be requested for the lead) and the approval John Keells Properties already gave it stands. Every move is kept on
    // the visit, newest first.
    @AuraEnabled
    public static String rescheduleVisit(Id visitId, Date visitDate, String visitTime, String reason) {
        if (visitDate == null) {
            throw createHandledException('Choose the new visit date.');
        }
        if (String.isBlank(visitTime)) {
            throw createHandledException('Enter the new visit time.');
        }
        Time visitAt = timeOf(visitTime);
        if (visitAt == null) {
            throw createHandledException('Enter a valid visit time, for example 10:30 AM.');
        }
        if (visitDate < Date.today()) {
            throw createHandledException('Choose today or a later date for the visit.');
        }
        if (visitDate == Date.today() && visitAt < Datetime.now().time()) {
            throw createHandledException('Choose a time later than now for a visit today.');
        }
        if (String.isBlank(reason)) {
            throw createHandledException('Please say why you are moving the visit.');
        }
        Visit__c visit = openVisit(visitId);
        if (visit == null) {
            throw createHandledException(PARTNER_VISIT_NOT_OPEN);
        }
        if (visit.Visit_Date__c == visitDate && visit.Visit_Time__c == visitAt) {
            throw createHandledException('Choose a date or time different from the one the visit is on.');
        }
        String movedFrom = (PartnerSiteVisitService.dateText(visit.Visit_Date__c) + ' '
            + PartnerSiteVisitService.timeText(visit.Visit_Time__c)).trim();
        String movedTo = (PartnerSiteVisitService.dateText(visitDate) + ' '
            + PartnerSiteVisitService.timeText(visitAt)).trim();
        try {
            Database.update(new Visit__c(
                Id = visit.Id,
                Visit_Date__c = visitDate,
                Visit_Time__c = visitAt,
                Reason_of_Reschedule__c = movesOf(visit, movedFrom, movedTo, reason.trim())
            ), AccessLevel.SYSTEM_MODE);
        } catch (DmlException e) {
            throw createHandledException(e.getDmlMessage(0));
        }
        tellApprovers(visit,
            String.format(PARTNER_VISIT_MOVED_TITLE, new List<Object>{ customerOf(visit) }),
            String.format(PARTNER_VISIT_MOVED_BODY, new List<Object>{ UserInfo.getName(), customerOf(visit), movedFrom,
                PartnerSiteVisitService.dateText(visitDate), PartnerSiteVisitService.timeText(visitAt), reason.trim() }));
        return String.format(PARTNER_VISIT_MOVED, new List<Object>{ PartnerSiteVisitService.dateText(visitDate),
            PartnerSiteVisitService.timeText(visitAt) });
    }

    // One of the team's visits that is still to happen (one of the Open Visit Statuses). A completed, cancelled or
    // rejected visit, one still waiting for approval (its record is locked by the approval) and a visit that is not the
    // team's all give null, so a partner can never change another's.
    private static Visit__c openVisit(Id visitId) {
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null || visitId == null) {
            return null;
        }
        Map<String, Object> binds = new Map<String, Object>{ 'openVisitId' => visitId };
        List<Visit__c> found = Database.queryWithBinds(
            'SELECT Id, Name, Status__c, Visit_Date__c, Visit_Time__c, Lead__r.Name, Reason_of_Reschedule__c,'
                + ' CP_Executive_Approver__c, CP_Manager_Approver__c'
                + ' FROM Visit__c WHERE Id = :openVisitId AND ' + access.visits(binds)
                + ' AND ' + PartnerSiteVisitService.scheduledCondition(binds) + ' LIMIT 1',
            binds, AccessLevel.SYSTEM_MODE);
        return found.isEmpty() ? null : found[0];
    }

    // Whether the Visit Details page offers the two buttons: the same rule as openVisit, on a visit already read
    private static Boolean isStillToHappen(Visit__c visit) {
        Set<String> open = new Set<String>();
        String configured = setting == null || String.isBlank(setting.Open_Visit_Statuses__c) ? ''
            : setting.Open_Visit_Statuses__c;
        for (String part : configured.split(',')) {
            if (String.isNotBlank(part)) {
                open.add(part.trim());
            }
        }
        String status = String.isNotBlank(visit.Status__c) ? visit.Status__c : defaultStatus();
        return status != null && open.contains(status);
    }

    // The status a cancelled visit takes (the setting's Cancelled Visit Status)
    private static String cancelledStatus() {
        return setting == null || String.isBlank(setting.Cancelled_Visit_Status__c) ? null
            : setting.Cancelled_Visit_Status__c.trim();
    }

    // Every move of the visit, newest first, as much of it as the field holds
    private static String movesOf(Visit__c visit, String movedFrom, String movedTo, String reason) {
        String line = PartnerSiteVisitService.dateText(Date.today()) + ': moved from ' + movedFrom + ' to ' + movedTo
            + ' - ' + reason;
        String moves = line + (String.isBlank(visit.Reason_of_Reschedule__c) ? ''
            : '\n\n' + visit.Reason_of_Reschedule__c);
        Integer room = Visit__c.Reason_of_Reschedule__c.getDescribe().getLength();
        return moves.length() <= room ? moves : moves.substring(0, room);
    }

    private static String customerOf(Visit__c visit) {
        return visit.Lead__r != null && String.isNotBlank(visit.Lead__r.Name) ? visit.Lead__r.Name : 'a customer';
    }

    // Tells the visit's John Keells Properties approvers that the partner cancelled or moved it, on the site visit
    // notification the reminders use. A notification that cannot be sent never undoes what the partner did.
    private static void tellApprovers(Visit__c visit, String title, String body) {
        Set<String> approvers = new Set<String>();
        if (visit.CP_Executive_Approver__c != null) {
            approvers.add(String.valueOf(visit.CP_Executive_Approver__c));
        }
        if (visit.CP_Manager_Approver__c != null) {
            approvers.add(String.valueOf(visit.CP_Manager_Approver__c));
        }
        String typeName = setting == null || String.isBlank(setting.Visit_Reminder_Notification__c) ? null
            : setting.Visit_Reminder_Notification__c.trim();
        if (approvers.isEmpty() || typeName == null) {
            return;
        }
        List<CustomNotificationType> types = [
            SELECT Id FROM CustomNotificationType WHERE DeveloperName = :typeName WITH SYSTEM_MODE LIMIT 1
        ];
        if (types.isEmpty()) {
            return;
        }
        Messaging.CustomNotification alert = new Messaging.CustomNotification();
        alert.setNotificationTypeId(types[0].Id);
        alert.setTargetId(visit.Id);
        alert.setTitle(title);
        alert.setBody(body);
        try {
            alert.send(approvers);
        } catch (Exception e) {
            System.debug(LoggingLevel.ERROR, 'Site visit change not notified for ' + visit.Id + ': ' + e.getMessage());
        }
    }

    // =========================================================
    // HELPERS
    // =========================================================

    // The projects the form offers: active, and the partner's (see getProjectOptions)
    public static Set<String> offeredProjectIds() {
        Set<String> ids = new Set<String>();
        for (Map<String, String> option : getProjectOptions()) {
            ids.add(option.get('value'));
        }
        return ids;
    }

    // The status visits without a status are shown and filtered as (the status of a scheduled visit)
    private static String defaultStatus() {
        return setting == null || String.isBlank(setting.Visit_Status__c) ? null : setting.Visit_Status__c.trim();
    }

    // The visits the partner may see with the chosen status that contain the search text in a column of the table
    private static VisitQuery queryFor(PartnerPortalAccess access, String stageFilter, String searchKey,
            AdvancedFilter advanced) {
        VisitQuery query = new VisitQuery(access);
        String status = stageFilter == null ? '' : stageFilter.trim();
        if (status.length() > 0 && status != ALL_FILTER) {
            if (status.equalsIgnoreCase(defaultStatus())) {
                query.add('(Status__c = :status OR Status__c = null)', 'status', status);
            } else {
                query.add('Status__c = :status', 'status', status);
            }
        }

        String term = searchKey == null ? '' : searchKey.trim();
        if (term.length() > 0) {
            query.add('(Name LIKE :term OR Lead__r.Name LIKE :term OR Project__r.Name LIKE :term OR Lead__r.Project__r.Name LIKE :term'
                + ' OR Status__c LIKE :term OR Channel_Partner__r.Name LIKE :term OR Lead__r.Channel_Partner__r.Name LIKE :term)',
                'term', '%' + escapeLike(term) + '%');
        }
        applyAdvanced(query, advanced);
        return query;
    }

    // The lead, when it is an open lead of the partner's own (an executive works their own leads, in their projects),
    // with its project (PartnerSiteVisitService keeps the visit to it)
    private static Lead ownLead(String leadId, PartnerPortalAccess access) {
        Id requested;
        try {
            requested = Id.valueOf(leadId.trim());
        } catch (Exception e) {
            return null;
        }
        if (access.accountId == null || requested.getSObjectType() != Lead.SObjectType) {
            return null;
        }
        Map<String, Object> binds = new Map<String, Object>{ 'requested' => requested };
        List<Lead> leads = (List<Lead>) Database.queryWithBinds(
            'SELECT Id, Status, OwnerId, IsConverted, CP_Approval_Status__c, Channel_Partner__c, Project__c FROM Lead'
                + ' WHERE Id = :requested AND IsConverted = false AND ' + access.ownLeads(binds) + ' LIMIT 1',
            binds, AccessLevel.SYSTEM_MODE
        );
        return leads.isEmpty() ? null : leads[0];
    }

    private static Id projectIdOf(String projectId) {
        if (String.isBlank(projectId)) {
            return null;
        }
        try {
            Id candidate = Id.valueOf(projectId.trim());
            return candidate.getSObjectType() == Project__c.SObjectType ? candidate : null;
        } catch (Exception e) {
            return null;
        }
    }

    // "10:30 AM" as a Time; null when it is not a time of day
    @TestVisible
    private static Time timeOf(String text) {
        return PartnerSiteVisitService.timeOf(text);
    }

    // The search text taken literally: % and _ are not wildcards
    private static String escapeLike(String value) {
        return value.replace('\\', '\\\\').replace('%', '\\%').replace('_', '\\_');
    }

    private static VisitRow rowOf(Visit__c visit, Integer rowNo) {
        VisitRow row = new VisitRow();
        row.visitId     = visit.Id;
        row.rowNo       = rowNo;
        row.createdDate = visit.CreatedDate != null ? visit.CreatedDate.format('dd MMM yyyy') : '';
        row.visitName   = String.isNotBlank(visit.Name) ? visit.Name : '-';
        row.leadName    = visit.Lead__r != null && String.isNotBlank(visit.Lead__r.Name) ? visit.Lead__r.Name : '-';
        // The visit's channel partner, or its lead's: the partner or the executive whose visit it is
        if (visit.Channel_Partner__r != null && String.isNotBlank(visit.Channel_Partner__r.Name)) {
            row.channelPartner = visit.Channel_Partner__r.Name;
        } else if (visit.Lead__r != null && visit.Lead__r.Channel_Partner__r != null && String.isNotBlank(visit.Lead__r.Channel_Partner__r.Name)) {
            row.channelPartner = visit.Lead__r.Channel_Partner__r.Name;
        } else {
            row.channelPartner = '-';
        }
        // The visit's project, or its lead's
        if (visit.Project__r != null && String.isNotBlank(visit.Project__r.Name)) {
            row.projectName = visit.Project__r.Name;
        } else if (visit.Lead__r != null && visit.Lead__r.Project__r != null && String.isNotBlank(visit.Lead__r.Project__r.Name)) {
            row.projectName = visit.Lead__r.Project__r.Name;
        } else {
            row.projectName = '-';
        }
        row.visitDate = visit.Visit_Date__c == null ? '-' : PartnerSiteVisitService.dateText(visit.Visit_Date__c)
            + (visit.Visit_Time__c == null ? '' : ', ' + PartnerSiteVisitService.timeText(visit.Visit_Time__c));
        String status = String.isNotBlank(visit.Status__c) ? visit.Status__c : defaultStatus();
        row.status = String.isNotBlank(status) ? status : '-';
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