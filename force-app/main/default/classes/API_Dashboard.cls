@RestResource(urlMapping='/api/v1/dashboard')
global without sharing class API_Dashboard {

    private static final String PROJECT_IMAGES_DOCUMENT_NAME = 'Project Images';

    private static final String SUPPORT_KEY      = 'support';
    private static final String SUPPORT_TITLE    = 'Support';
    private static final String SUPPORT_UNIT     = 'count';
    private static final String SUPPORT_LABEL    = 'Pending';
    private static final String SUPPORT_PENDING  = 'Pending';

    private static final String HANDOVER_KEY                 = 'handover';
    private static final String HANDOVER_TITLE               = 'Handover';
    private static final String HANDOVER_UNIT                = 'percent';
    private static final String HANDOVER_LABEL               = 'Complete';
    private static final String HANDOVER_STATUS_COMPLETED    = 'Completed';
    private static final String HANDOVER_STATUS_RECTIFICATION = 'In Rectification';

    @HttpGet
    global static void getDashboard() {
        RestResponse response = RestContext.response;
        response.addHeader('Content-Type', 'application/json');

        try {
            DashboardData data = buildDashboard(UserInfo.getUserId());
            response.statusCode   = 200;
            response.responseBody = Blob.valueOf(JSON.serialize(wrap(200, true, 'Dashboard retrieved successfully', data)));
        } catch (Exception e) {
            System.debug('Error in API_Dashboard.getDashboard ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_Dashboard', 'getDashboard', e, null, 'SFA - SFDC');
            response.statusCode   = 500;
            response.responseBody = Blob.valueOf(JSON.serialize(wrap(500, false, 'Failed to retrieve dashboard', null)));
        }
    }

    private static DashboardData buildDashboard(Id userId) {
        List<User> users = [SELECT Id, Name, Contact.AccountId , Contact.Account.SAP_Customer_Code__c FROM User WHERE Id = :userId WITH SYSTEM_MODE LIMIT 1];
        Id accountId = (users.isEmpty() || users[0].Contact == null) ? null : users[0].Contact.AccountId;

        DashboardData data = new DashboardData();
        data.customer = new CustomerWrapper();
        data.customer.name  = users.isEmpty() ? null : users[0].Name;
        data.customer.asOf  = String.valueOf(Date.today());
        data.customer.customerId = !users.isEmpty() && users[0].Contact.Account.SAP_Customer_Code__c != null ? users[0].Contact.Account.SAP_Customer_Code__c : null ;
        data.carousel       = new List<CarouselItem>();
        data.progress       = new List<ProgressSection>();

        Map<Id, String> projectNameById        = new Map<Id, String>();
        Map<Id, Set<Id>> unitIdsByProject      = new Map<Id, Set<Id>>();
        Map<Id, Id> projectIdByUnit            = new Map<Id, Id>();
        Map<Id, String> unitCodeById           = new Map<Id, String>();
        Set<Id> allOppIds                     = new Set<Id>();

        if (accountId != null) {
            for (Opportunity opp : [SELECT Id, Unit__c, Unit__r.Unit_Name_Code__c, Unit__r.Floor__r.Block__r.Project__c, Unit__r.Floor__r.Block__r.Project__r.Name FROM Opportunity WHERE AccountId = :accountId AND Unit__c != null WITH SYSTEM_MODE ORDER BY Unit__c ASC, Id ASC]) {
                Id projectId = opp.Unit__r?.Floor__r?.Block__r?.Project__c;
                if (projectId == null) {
                    continue;
                }
                projectNameById.put(projectId, opp.Unit__r.Floor__r.Block__r.Project__r?.Name);
                if (!unitIdsByProject.containsKey(projectId)) {
                    unitIdsByProject.put(projectId, new Set<Id>());
                }
                unitIdsByProject.get(projectId).add(opp.Unit__c);
                projectIdByUnit.put(opp.Unit__c, projectId);
                unitCodeById.put(opp.Unit__c, opp.Unit__r.Unit_Name_Code__c);
                allOppIds.add(opp.Id);
            }
        }

        // Projects ordered by name (carousel order, and the order units are grouped in)
        List<String> sortKeys = new List<String>();
        Map<String, Id> projectIdBySortKey = new Map<String, Id>();
        for (Id projectId : projectNameById.keySet()) {
            String name = projectNameById.get(projectId);
            String sortKey = (name == null ? '' : name.toLowerCase()) + '|' + projectId;
            sortKeys.add(sortKey);
            projectIdBySortKey.put(sortKey, projectId);
        }
        sortKeys.sort();
        List<Id> orderedProjectIds = new List<Id>();
        for (String sortKey : sortKeys) {
            orderedProjectIds.add(projectIdBySortKey.get(sortKey));
        }

        // Units ordered by project (name), then by unit name code
        List<Id> orderedUnitIds = new List<Id>();
        for (Id projectId : orderedProjectIds) {
            List<String> unitSortKeys = new List<String>();
            Map<String, Id> unitIdBySortKey = new Map<String, Id>();
            for (Id unitId : unitIdsByProject.get(projectId)) {
                String code = unitCodeById.get(unitId);
                String unitSortKey = (code == null ? '' : code.toLowerCase()) + '|' + unitId;
                unitSortKeys.add(unitSortKey);
                unitIdBySortKey.put(unitSortKey, unitId);
            }
            unitSortKeys.sort();
            for (String unitSortKey : unitSortKeys) {
                orderedUnitIds.add(unitIdBySortKey.get(unitSortKey));
            }
        }

        Map<Id, String> imageByProject = new Map<Id, String>();
        if (!orderedProjectIds.isEmpty()) {
            Map<Id, Sub_Document__c> coverByProject = new Map<Id, Sub_Document__c>();
            for (Sub_Document__c image : [SELECT Id, Name, Item_Id__c, Document__r.Project__c  FROM Sub_Document__c WHERE Document__r.Project__c IN :orderedProjectIds AND Document__r.Name = :PROJECT_IMAGES_DOCUMENT_NAME AND Item_Id__c != null WITH SYSTEM_MODE ORDER BY Name ASC, Id ASC]) {
                if (!coverByProject.containsKey(image.Document__r.Project__c )) {
                    coverByProject.put(image.Document__r.Project__c , image);
                }
            }
            Map<Id, String> freshUrlById = SharePointLinks.urlsFor(coverByProject.values());
            for (Id projectId : coverByProject.keySet()) {
                imageByProject.put(projectId, freshUrlById.get(coverByProject.get(projectId).Id));
            }
        }

        // Support: cases counted per unit. Cases not tied to one of the customer's units cannot be shown unit-wise.
        Map<Id, Integer> openCasesByUnit  = new Map<Id, Integer>();
        Map<Id, Integer> totalCasesByUnit = new Map<Id, Integer>();

        if (accountId != null && !allOppIds.isEmpty()) {
            for (AggregateResult row : [SELECT Unit__c unitKey, IsClosed closedFlag, COUNT(Id) caseCount FROM Case WHERE Opportunity__c IN :allOppIds WITH SYSTEM_MODE GROUP BY Unit__c, IsClosed]) {
                Id unitId = (Id) row.get('unitKey');
                if (unitId == null || !unitCodeById.containsKey(unitId)) {
                    continue;
                }
                Boolean isClosed = (Boolean) row.get('closedFlag');
                Integer count    = (Integer) row.get('caseCount');

                totalCasesByUnit.put(unitId, getCount(totalCasesByUnit, unitId) + count);
                if (!isClosed) {
                    openCasesByUnit.put(unitId, getCount(openCasesByUnit, unitId) + count);
                }
            }
        }

        // Handover: checklist responses of each unit's latest QC request
        Map<Id, Integer> handoverTotalByUnit = new Map<Id, Integer>();
        Map<Id, Integer> handoverDoneByUnit  = new Map<Id, Integer>();

        if (!allOppIds.isEmpty()) {
            Map<Id, Id> latestQcByUnit = new Map<Id, Id>();
            for (QC_Request__c qc : [SELECT Id, Unit__c FROM QC_Request__c WHERE Opportunity__c IN :allOppIds WITH SYSTEM_MODE ORDER BY Opportunity__c ASC, CreatedDate DESC, Id DESC]) {
                if (!latestQcByUnit.containsKey(qc.Unit__c)) {
                    latestQcByUnit.put(qc.Unit__c, qc.Id);
                }
            }
            Map<Id, Id> unitIdByQc = new Map<Id, Id>();
            for (Id unitId : latestQcByUnit.keySet()) {
                unitIdByQc.put(latestQcByUnit.get(unitId), unitId);
            }

            if (!unitIdByQc.isEmpty()) {
                Map<String, QC_Checklist_Responses__c> responseByKey = new Map<String, QC_Checklist_Responses__c>();
                for (QC_Checklist_Responses__c r : [SELECT Id, QC_Request__c, QC_Checklist_Questionnaire__c, External_Completed__c FROM QC_Checklist_Responses__c WHERE QC_Request__c IN :unitIdByQc.keySet() AND QC_Checklist_Questionnaire__c != null AND QC_Checklist_Questionnaire__r.Is_Active__c = true WITH SYSTEM_MODE ORDER BY LastModifiedDate ASC, Id ASC]) {
                    responseByKey.put(r.QC_Request__c + '|' + r.QC_Checklist_Questionnaire__c, r);
                }
                for (QC_Checklist_Responses__c r : responseByKey.values()) {
                    Id unitId = unitIdByQc.get(r.QC_Request__c);
                    if (unitId == null || !projectIdByUnit.containsKey(unitId)) {
                        continue;
                    }
                    handoverTotalByUnit.put(unitId, getCount(handoverTotalByUnit, unitId) + 1);
                    if (r.External_Completed__c == true) {
                        handoverDoneByUnit.put(unitId, getCount(handoverDoneByUnit, unitId) + 1);
                    }
                }
            }
        }

        for (Id projectId : orderedProjectIds) {
            CarouselItem item = new CarouselItem();
            item.projectId = String.valueOf(projectId);
            item.name      = projectNameById.get(projectId);
            item.imageUrl  = imageByProject.get(projectId);
            data.carousel.add(item);
        }

        ProgressSection support = new ProgressSection();
        support.key      = SUPPORT_KEY;
        support.title    = SUPPORT_TITLE;
        support.projects = new List<ProgressProject>();

        for (Id unitId : orderedUnitIds) {
            Integer openCases  = getCount(openCasesByUnit, unitId);
            Integer totalCases = getCount(totalCasesByUnit, unitId);

            ProgressProject row = newProgressProject(unitId, projectIdByUnit, projectNameById, unitCodeById);
            row.progress = toPercent(openCases, totalCases);
            row.status   = openCases > 0 ? SUPPORT_PENDING : null;
            row.metric   = newMetric(openCases, SUPPORT_UNIT, SUPPORT_LABEL);
            support.projects.add(row);
        }
        data.progress.add(support);

        ProgressSection handover = new ProgressSection();
        handover.key      = HANDOVER_KEY;
        handover.title    = HANDOVER_TITLE;
        handover.projects = new List<ProgressProject>();
        for (Id unitId : orderedUnitIds) {
            Integer total = getCount(handoverTotalByUnit, unitId);
            Integer done  = getCount(handoverDoneByUnit, unitId);

            ProgressProject row = newProgressProject(unitId, projectIdByUnit, projectNameById, unitCodeById);
            row.progress = toPercent(done, total);   // 0 when total is 0
            row.status   = total == 0 ? null : (done == total ? HANDOVER_STATUS_COMPLETED : HANDOVER_STATUS_RECTIFICATION);
            row.metric   = newMetric(row.progress, HANDOVER_UNIT, HANDOVER_LABEL);
            handover.projects.add(row);
        }
        data.progress.add(handover);

        return data;
    }

    private static Integer toPercent(Integer done, Integer total) {
        return total == 0 ? 0 : ((Decimal) done * 100 / total).setScale(0, RoundingMode.HALF_UP).intValue();
    }

    private static Integer getCount(Map<Id, Integer> counts, Id key) {
        return counts.containsKey(key) ? counts.get(key) : 0;
    }

    private static MetricWrapper newMetric(Integer value, String unit, String label) {
        MetricWrapper metric = new MetricWrapper();
        metric.value = value;
        metric.unit  = unit;
        metric.label = label;
        return metric;
    }

    private static ProgressProject newProgressProject(Id unitId, Map<Id, Id> projectIdByUnit, Map<Id, String> projectNameById, Map<Id, String> unitCodeById) {
        Id projectId = projectIdByUnit.get(unitId);
        ProgressProject row = new ProgressProject();
        row.projectId = String.valueOf(projectId);
        row.name      = projectNameById.get(projectId);
        row.unitId    = String.valueOf(unitId);
        row.units     = unitCodeById.get(unitId);
        return row;
    }

    private static ResponseEnvelope wrap(Integer statusCode, Boolean success, String message, DashboardData data) {
        ResponseBody body = new ResponseBody();
        body.success    = success;
        body.statusCode = statusCode;
        body.message    = message;
        body.data       = data;

        ResponseEnvelope envelope = new ResponseEnvelope();
        envelope.response = body;
        return envelope;
    }

    public class ResponseEnvelope {
        public ResponseBody response;
    }

    public class ResponseBody {
        public Boolean success;
        public Integer statusCode;
        public String message;
        public DashboardData data;
    }

    public class DashboardData {
        public CustomerWrapper customer;
        public List<CarouselItem> carousel;
        public List<ProgressSection> progress;
    }

    public class CustomerWrapper {
        public String name;
        public String asOf;
        public String customerId;
    }

    public class CarouselItem {
        public String projectId;
        public String name;
        public String imageUrl;
    }

    public class ProgressSection {
        public String key;
        public String title;
        public List<ProgressProject> projects;
    }

    public class MetricWrapper {
        public Integer value;
        public String unit;
        public String label;
    }

    public class ProgressProject {
        public String projectId;
        public String name;
        public String unitId;
        public String units;
        public Integer progress;
        public String status;
        public MetricWrapper metric;
    }
}