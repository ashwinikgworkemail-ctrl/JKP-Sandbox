// The Dashboard of the partner portal. Every figure covers what the logged-in partner may see (PartnerPortalAccess): a
// channel head's own records and their executives', an executive's own records in their projects. The same records
// the Leads, Site Visits and My Team pages show. Partners cannot see their executives' records, so this runs without
// sharing and in system mode, and every query is limited by PartnerPortalAccess.
public without sharing class PartnerPortalDashboard {

    private static final String SETTINGS_RECORD = 'Default';

    // The Partner Portal Setting and the Leads page filters it names; tests set their own
    @TestVisible
    private static Partner_Portal_Setting__mdt setting = Partner_Portal_Setting__mdt.getInstance(SETTINGS_RECORD);
    @TestVisible
    private static Map<String, Partner_Portal_Lead_Filter__mdt> leadFilters = Partner_Portal_Lead_Filter__mdt.getAll();

    // The logged-in user for the portal's shell: their name, whether they are an executive (no My Team for them), and
    // whether their access has ended, in which case the shell shows only its Access Ended screen (Access Terminated when
    // the partner, or an executive's channel head, was terminated). That stops a partner who got in some other way than
    // the portal's login page, or whose session outlived the access.
    public class PortalUser {
        @AuraEnabled public String name;
        @AuraEnabled public Boolean isExecutive = false;
        @AuraEnabled public Boolean accessEnded = false;
        @AuraEnabled public Boolean terminated = false;
        // For the shell to ask, once Salesforce refuses its requests, what became of this session
        // (partnerPortalLoginController.sessionState); only a partner has one
        @AuraEnabled public String sessionKey;
    }

    @AuraEnabled(cacheable=true)
    public static PortalUser getPortalUser() {
        PortalUser portalUser = new PortalUser();
        portalUser.name = getCurrentUser();
        Account partner = partnerAccount();
        portalUser.accessEnded = partner != null && PartnerTemporaryAccess.isDenied(partner);
        portalUser.terminated = portalUser.accessEnded && PartnerTemporaryAccess.isTerminated(partner);
        portalUser.sessionKey = partner == null ? null : partnerPortalLoginController.sessionKeyOf(UserInfo.getUserId());
        // Only worked out while the access lasts: once it has ended the shell shows no pages to choose from
        portalUser.isExecutive = !portalUser.accessEnded && PartnerPortalAccess.current().isExecutive;
        return portalUser;
    }

    // The logged-in partner's account with what decides whether their access has ended (PartnerTemporaryAccess): the
    // account, or an executive's channel head, is Access Denied or Terminated, or its temporary access ended without its
    // conditions met. Null for a user without a partner account (an internal user previewing the site), who has no
    // partner access to end.
    private static Account partnerAccount() {
        User me = [
            SELECT Contact.AccountId, Contact.Account.Id, Contact.Account.Partner_Type__c, Contact.Account.Temporary_Access_Start_Date__c,
                Contact.Account.Temporary_Access_End_Date__c, Contact.Account.Channel_Head__c, Contact.Account.Channel_Head__r.Id,
                Contact.Account.Channel_Head__r.Partner_Type__c, Contact.Account.Channel_Head__r.Temporary_Access_Start_Date__c,
                Contact.Account.Channel_Head__r.Temporary_Access_End_Date__c
            FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE
        ];
        return me.Contact == null || me.Contact.AccountId == null ? null : me.Contact.Account;
    }

    public class DashboardFigures {
        @AuraEnabled public Integer totalLeads = 0;
        @AuraEnabled public Integer activePipeline = 0;
        @AuraEnabled public Integer siteVisits = 0;
        @AuraEnabled public Integer bookings = 0;
        @AuraEnabled public Integer sales = 0;
        @AuraEnabled public Integer conversionRate = 0;
        @AuraEnabled public Decimal salesRevenue = 0;
        @AuraEnabled public String currencyCode;
        // How long a temporary partner has left to earn their exclusive contract. Null once they
        // have earned it, so the countdown disappears rather than nagging an exclusive partner.
        @AuraEnabled public Integer accessDaysLeft;
        @AuraEnabled public Date accessEndDate;
        // The banner uploaded on the Salesforce home page, shown behind the heading and the commission cards.
        // Null when none has been uploaded, and the banner then stays plain navy (PortalBannerController).
        @AuraEnabled public String bannerUrl;
    }

    // =====================================================================================================
    // SALES PIPELINE CHART
    // =====================================================================================================

    // How many periods the chart draws, as the design does
    private static final Integer BUCKETS = 6;
    public static final String PERIOD_WEEKLY = 'Weekly';
    public static final String PERIOD_MONTHLY = 'Monthly';
    public static final String PERIOD_YEARLY = 'Yearly';
    public static final String PERIOD_CUSTOM = 'Custom';
    public static final String MEASURE_UNITS = 'Units';
    private static final List<String> MONTHS = new List<String>{
        'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'
    };

    public class ChartPoint {
        @AuraEnabled public String label;
        @AuraEnabled public Decimal value = 0;
    }

    public class PipelineChart {
        @AuraEnabled public List<ChartPoint> points = new List<ChartPoint>();
        @AuraEnabled public String currencyCode;
        // The projects of this partner, for the chart's own filter
        @AuraEnabled public List<Map<String, String>> projects = new List<Map<String, String>>();
        // False when the partner has no sale in the window at all, so the chart can say so instead of drawing a flat line
        @AuraEnabled public Boolean hasData = false;
    }

    // The team's sales over the last BUCKETS periods: their value, or the number of units. One project only when one is
    // chosen. Scoped exactly as the Sales tile is, so the chart and the tile can never disagree.
    @AuraEnabled
    public static PipelineChart getSalesPipeline(String projectId, String period, String measure,
            Date fromDate, Date toDate) {
        PipelineChart chart = new PipelineChart();
        chart.currencyCode = UserInfo.getDefaultCurrency();
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null) {
            return chart;
        }
        chart.projects = partnerProjects();

        String bucketOf = String.isBlank(period) ? PERIOD_MONTHLY : period.trim();
        Boolean units = MEASURE_UNITS.equalsIgnoreCase(String.isBlank(measure) ? '' : measure.trim());

        // A custom range needs both ends, and the right way round; without them the chart falls back to Monthly
        Boolean custom = PERIOD_CUSTOM.equalsIgnoreCase(bucketOf)
            && fromDate != null && toDate != null && toDate >= fromDate;
        if (PERIOD_CUSTOM.equalsIgnoreCase(bucketOf) && !custom) {
            bucketOf = PERIOD_MONTHLY;
        }

        // The first day of each period, oldest first, and the day the window opens
        List<Date> starts = custom ? customStarts(fromDate, toDate) : bucketStarts(bucketOf);
        for (Date start : starts) {
            ChartPoint point = new ChartPoint();
            point.label = custom ? dayLabel(start) : labelOf(start, bucketOf);
            chart.points.add(point);
        }

        Map<String, Object> binds = new Map<String, Object>{
            'lostStages' => valuesOf(filterNamed(setting == null ? null : setting.Lost_Lead_Filter__c), 'Opportunity_Stages__c'),
            'bookingStages' => partnerWebPortalMyTeamController.bookingStages(),
            'pipelineStatuses' => new List<String>(),
            'windowOpens' => starts[0]
        };
        String condition = access.opportunities(binds) + ' AND StageName NOT IN :lostStages AND CloseDate >= :windowOpens';
        if (custom) {
            // A custom range has an end as well as a beginning
            binds.put('windowCloses', toDate);
            condition += ' AND CloseDate <= :windowCloses';
        }
        if (String.isNotBlank(projectId)) {
            binds.put('projectId', (Id) projectId);
            condition += ' AND Project__c = :projectId';
        }
        List<Opportunity> sales = (List<Opportunity>) Database.queryWithBinds(
            'SELECT CloseDate, Total_Amount_Including_Tax__c FROM Opportunity WHERE ' + condition
                + ' ORDER BY CloseDate ASC LIMIT 5000',
            binds, AccessLevel.SYSTEM_MODE);

        for (Opportunity sale : sales) {
            Integer slot = slotOf(sale.CloseDate, starts, bucketOf);
            if (custom && sale.CloseDate > toDate) {
                continue;
            }
            if (slot < 0) {
                continue;
            }
            chart.hasData = true;
            chart.points[slot].value += units ? 1
                : (sale.Total_Amount_Including_Tax__c == null ? 0 : sale.Total_Amount_Including_Tax__c);
        }
        return chart;
    }

    // The first day of each period the chart draws, oldest first and ending with the one we are in
    private static List<Date> bucketStarts(String period) {
        List<Date> starts = new List<Date>();
        Date today = Date.today();
        for (Integer back = BUCKETS - 1; back >= 0; back--) {
            if (PERIOD_WEEKLY.equalsIgnoreCase(period)) {
                starts.add(today.toStartOfWeek().addDays(-7 * back));
            } else if (PERIOD_YEARLY.equalsIgnoreCase(period)) {
                starts.add(Date.newInstance(today.year() - back, 1, 1));
            } else {
                Date firstOfMonth = Date.newInstance(today.year(), today.month(), 1);
                starts.add(firstOfMonth.addMonths(-back));
            }
        }
        return starts;
    }

    // A custom range is cut into BUCKETS equal stretches, so the chart keeps its six points whatever the span
    private static List<Date> customStarts(Date fromDate, Date toDate) {
        List<Date> starts = new List<Date>();
        Integer days = fromDate.daysBetween(toDate) + 1;
        Integer step = Math.max(1, Integer.valueOf(Math.ceil(days / Double.valueOf(BUCKETS))));
        for (Integer i = 0; i < BUCKETS; i++) {
            Date start = fromDate.addDays(i * step);
            if (start > toDate) {
                break;
            }
            starts.add(start);
        }
        return starts;
    }

    private static String dayLabel(Date day) {
        return String.valueOf(day.day()) + ' ' + MONTHS[day.month() - 1];
    }

    private static String labelOf(Date start, String period) {
        if (PERIOD_WEEKLY.equalsIgnoreCase(period)) {
            return String.valueOf(start.day()) + ' ' + MONTHS[start.month() - 1];
        }
        if (PERIOD_YEARLY.equalsIgnoreCase(period)) {
            return String.valueOf(start.year());
        }
        return MONTHS[start.month() - 1];
    }

    // Which period a sale falls in, or -1 when it is past the end of the window
    private static Integer slotOf(Date closed, List<Date> starts, String period) {
        if (closed == null) {
            return -1;
        }
        Integer slot = -1;
        for (Integer i = 0; i < starts.size(); i++) {
            if (closed >= starts[i]) {
                slot = i;
            }
        }
        return slot;
    }

    // The partner's active projects, as the Projects page lists them, for the chart's filter
    private static List<Map<String, String>> partnerProjects() {
        List<Map<String, String>> options = new List<Map<String, String>>();
        for (partnerWebPortalProjectController.ProjectTile tile : partnerWebPortalProjectController.getProjects()) {
            options.add(new Map<String, String>{ 'id' => String.valueOf(tile.id), 'name' => tile.name });
        }
        return options;
    }

    // Not cacheable, so the figures are current each time the Dashboard opens
    @AuraEnabled
    public static DashboardFigures getDashboard() {
        DashboardFigures figures = new DashboardFigures();
        figures.currencyCode = UserInfo.getDefaultCurrency();
        // The banner is the same for every partner, so it is read before anything about this one
        figures.bannerUrl = PortalBannerController.bannerUrlForPortal();
        PartnerPortalAccess access = PartnerPortalAccess.current();
        if (access.accountId == null) {
            return figures;
        }

        Map<String, Object> binds = new Map<String, Object>{
            'pipelineStatuses' => valuesOf(filterNamed(setting == null ? null : setting.Pipeline_Lead_Filter__c), 'Lead_Statuses__c'),
            'lostStages' => valuesOf(filterNamed(setting == null ? null : setting.Lost_Lead_Filter__c), 'Opportunity_Stages__c'),
            'bookingStages' => partnerWebPortalMyTeamController.bookingStages()
        };
        String leads = access.leads(binds);
        String opportunities = access.opportunities(binds);

        // Leads the team generated, and the share of them that were converted
        figures.totalLeads = count('Lead', leads, binds);
        Integer converted = count('Lead', leads + ' AND IsConverted = true', binds);
        figures.conversionRate = figures.totalLeads == 0 ? 0
            : (Decimal.valueOf(converted * 100) / figures.totalLeads).setScale(0, System.RoundingMode.HALF_UP).intValue();

        // The Leads page's pipeline filter, plus converted leads whose opportunity is not lost
        figures.activePipeline = count('Lead', leads + ' AND ((IsConverted = false AND Status IN :pipelineStatuses)'
            + ' OR (IsConverted = true AND ConvertedOpportunityId != null AND ConvertedOpportunity.StageName NOT IN :lostStages))', binds);

        // Site visits, not the requests waiting for approval or rejected, nor visits the customer did not come to
        String visits = access.visits(binds);
        List<String> notVisits = notVisitStatuses();
        if (!notVisits.isEmpty()) {
            binds.put('notVisits', notVisits);
            visits += ' AND (Status__c = null OR Status__c NOT IN :notVisits)';
        }
        figures.siteVisits = count('Visit__c', visits, binds);

        // Bookings are past SPA Signing, as on My Team; Sales are all the team's opportunities that are not lost
        figures.bookings = count('Opportunity', opportunities + ' AND StageName IN :bookingStages', binds);
        String sales = opportunities + ' AND StageName NOT IN :lostStages';
        figures.sales = count('Opportunity', sales, binds);
        // The sale value with taxes, from the finalised cost sheet, as the commission engine also treats it
        List<AggregateResult> revenue = (List<AggregateResult>) Database.queryWithBinds(
            'SELECT SUM(Total_Amount_Including_Tax__c) revenue FROM Opportunity WHERE ' + sales, binds, AccessLevel.SYSTEM_MODE);
        Decimal total = revenue.isEmpty() ? null : (Decimal) revenue[0].get('revenue');
        figures.salesRevenue = total == null ? 0 : total;
        setAccessCountdown(figures, access.accountId);
        return figures;
    }

    /**
     * The temporary access window, as a countdown.
     *
     * A partner starts on a temporary agreement with a start and an end date, and has that long to
     * sell enough to be made exclusive. The dashboard shows the time remaining so they can see it
     * running down. An exclusive partner has no deadline, so they get nothing - and neither does a
     * partner whose dates have not been set.
     */
    private static void setAccessCountdown(DashboardFigures figures, Id accountId) {
        List<Account> partners = [
            SELECT Partner_Type__c, Temporary_Access_Start_Date__c, Temporary_Access_End_Date__c
            FROM Account WHERE Id = :accountId WITH SYSTEM_MODE LIMIT 1
        ];
        if (partners.isEmpty()) {
            return;
        }
        Account partner = partners[0];
        // Only a partner still on temporary terms is counting down to anything.
        if (partner.Partner_Type__c != 'Temporary' || partner.Temporary_Access_End_Date__c == null) {
            return;
        }
        figures.accessEndDate = partner.Temporary_Access_End_Date__c;
        Integer left = Date.today().daysBetween(partner.Temporary_Access_End_Date__c);
        figures.accessDaysLeft = left < 0 ? 0 : left;
    }

    @AuraEnabled(cacheable=true)
    public static String getCurrentUser() {
        return [SELECT Name FROM User WHERE Id = :UserInfo.getUserId() WITH SYSTEM_MODE].Name;
    }

    private static Integer count(String objectName, String condition, Map<String, Object> binds) {
        return Database.countQueryWithBinds('SELECT COUNT() FROM ' + objectName + ' WHERE ' + condition, binds, AccessLevel.SYSTEM_MODE);
    }

    // The visit statuses that are not site visits: requests (the Visit Request Status, the Visit Rejected Status) and
    // visits the customer did not come to (the Not Visited Status) of the Partner Portal Setting
    private static List<String> notVisitStatuses() {
        List<String> statuses = new List<String>();
        for (String status : new List<String>{
                setting == null ? null : setting.Visit_Request_Status__c, setting == null ? null : setting.Visit_Rejected_Status__c,
                setting == null ? null : setting.Not_Visited_Status__c }) {
            if (String.isNotBlank(status)) {
                statuses.add(status.trim());
            }
        }
        return statuses;
    }

    private static Partner_Portal_Lead_Filter__mdt filterNamed(String name) {
        return String.isBlank(name) ? null : leadFilters.get(name.trim());
    }

    // The comma-separated values of one of the filter's fields; none without the filter
    private static List<String> valuesOf(Partner_Portal_Lead_Filter__mdt filter, String fieldName) {
        List<String> values = new List<String>();
        String text = filter == null ? null : (String) filter.get(fieldName);
        if (String.isNotBlank(text)) {
            for (String value : text.split(',')) {
                if (String.isNotBlank(value)) {
                    values.add(value.trim());
                }
            }
        }
        return values;
    }
}