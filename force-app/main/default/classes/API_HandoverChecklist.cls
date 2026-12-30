@RestResource(urlMapping='/api/v1/handover-checklist')
global without sharing class API_HandoverChecklist {

    private static final String PROJECT_IMAGES_DOC_NAME = 'Project Images';
    private static final Set<String> VIDEO_EXTENSIONS = new Set<String>{'mp4', 'mov', 'avi', 'mkv', 'webm', 'm4v'};
    private static final String ST_RECTIFICATION = 'In-Rectification';
    private static final String ST_COMPLETED = 'Completed';
    private static final String ROOM_COMPLETED = 'Completed';
    private static final String ROOM_IN_RECTIFICATION = 'In-Rectification';
    private static final String UNASSIGNED_ROOM = 'Unassigned';
    private static final String PARENT_INDENT = '    ';
    private static final String CHILD_INDENT = '        ';

    @HttpGet
    global static void doGet() {
        RestResponse res = RestContext.response;
        res.addHeader('Content-Type', 'application/json');
        ApiResponse out = new ApiResponse();
        try {
            String rawUnitId = RestContext.request.params.get('unitId');
            if (String.isBlank(rawUnitId)) {
                throw err(400, 'unitId is required');
            }
            Id unitId = parseUnitId(rawUnitId.trim());

            out.data = buildData(unitId);
            out.data.checklistUrl = generateChecklistPdf(unitId);
            out.success = true;
            out.statusCode = 200;
            out.message = 'Handover checklist retrieved successfully';
        } catch (ChecklistException e) {
            out = failure(e.statusCode, e.getMessage());
        } catch (Exception e) {
            System.debug('Error in API_HandoverChecklist.doGet ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_HandoverChecklist', 'doGet', e, null, 'SFA - SFDC');
            out = failure(500, 'An unexpected error occurred');
        }
        res.statusCode = out.statusCode;
        res.responseBody = Blob.valueOf(JSON.serialize(out, false));
    }

    public static ChecklistData buildData(Id unitId) {
        List<Unit__c> units = [SELECT Id, Name, Unit_Type__c, Floor__r.Name, Floor__r.Block__r.Name,Floor__r.Block__r.Project__c, Floor__r.Block__r.Project__r.Name FROM Unit__c WHERE Id = :unitId WITH SYSTEM_MODE LIMIT 1 ];
        if (units.isEmpty()) {
            throw err(404, 'Unit not found');
        }
        Unit__c unit = units[0];
        if (unit.Floor__r.Block__r.Project__c == null) {
            throw err(404, 'Project not found for the requested Unit');
        }
        Id projectId = unit.Floor__r.Block__r.Project__c;

        String imageUrl = null;
        List<Sub_Document__c> mediaFiles = [SELECT Id, Name, Item_Id__c FROM Sub_Document__c WHERE Document__r.Project__c = :projectId AND Document__r.Name = :PROJECT_IMAGES_DOC_NAME AND Item_Id__c != null WITH SYSTEM_MODE ORDER BY CreatedDate ASC, Id ASC];
        for (Sub_Document__c file : mediaFiles) {
            if (!VIDEO_EXTENSIONS.contains(getFileExtension(file.Name))) {
                imageUrl = SharePointLinks.urlsFor(new List<Sub_Document__c>{ file }).get(file.Id);
                break;
            }
        }

        List<QC_Request__c> qcs = [SELECT Id FROM QC_Request__c WHERE Unit__c = :unitId WITH SYSTEM_MODE ORDER BY CreatedDate DESC LIMIT 1];
        if (qcs.isEmpty()) {
            throw err(404, 'QC request not found for the requested Unit');
        }

        Map<Id, QC_Checklist_Responses__c> responseByQuestionnaire = new Map<Id, QC_Checklist_Responses__c>();
        for (QC_Checklist_Responses__c r : [SELECT Id, QC_Checklist_Questionnaire__c, External_Completed__c, External_Handed_Over_Quantity__c, External_Remarks__c FROM QC_Checklist_Responses__c WHERE QC_Request__c = :qcs[0].Id AND QC_Checklist_Questionnaire__c != null WITH SYSTEM_MODE ORDER BY LastModifiedDate ASC]) {
            responseByQuestionnaire.put(r.QC_Checklist_Questionnaire__c, r);
        }

        Set<Id> questionnaireIds = responseByQuestionnaire.keySet();
        Map<Id, QC_Checklist_Questionnaire__c> questionnaireById = new Map<Id, QC_Checklist_Questionnaire__c>([SELECT Id, Name, Parent_Question__c, Question__c, Question_Category__c, Question_Type__c,Row_Number__c, Section__c, Display_Order__c, Item_order__c, Quantity__c, Unit__c FROM QC_Checklist_Questionnaire__c WHERE Id IN :questionnaireIds AND Is_Active__c = true WITH SYSTEM_MODE ]);
        Set<Id> missingParentIds = new Set<Id>();
        for (QC_Checklist_Questionnaire__c q : questionnaireById.values()) {
            if (q.Parent_Question__c != null && !questionnaireById.containsKey(q.Parent_Question__c)) {
                missingParentIds.add(q.Parent_Question__c);
            }
        }
        if (!missingParentIds.isEmpty()) {
            questionnaireById.putAll([SELECT Id, Name, Parent_Question__c, Question__c, Question_Category__c, Question_Type__c,Row_Number__c, Section__c, Display_Order__c, Item_order__c, Quantity__c, Unit__c FROM QC_Checklist_Questionnaire__c WHERE Id IN :missingParentIds AND Is_Active__c = true WITH SYSTEM_MODE]);
        }
        List<QC_Checklist_Questionnaire__c> questionnaires = sortByDisplayOrder(questionnaireById.values());

        ChecklistData data = new ChecklistData();
        data.propertyId = projectId;
        data.unitId = unitId;
        data.property = new PropertyInfo();
        data.property.name = unit.Floor__r.Block__r.Project__r.Name;
        data.property.configuration = null;
        data.property.imageUrl = imageUrl;
        data.checklistUrl = null;
        data.apartmentType = unit.Unit_Type__c;
        data.tower = unit.Floor__r.Block__r.Name;
        data.level = unit.Floor__r.Name;
        data.apartment = unit.Name;
        data.rooms = buildRooms(questionnaires, responseByQuestionnaire);
        return data;
    }

    @TestVisible
    private static List<RoomInfo> buildRooms(List<QC_Checklist_Questionnaire__c> questionnaires, Map<Id, QC_Checklist_Responses__c> responseByQuestionnaire) {
        Set<Id> presentIds = new Set<Id>();
        for (QC_Checklist_Questionnaire__c q : questionnaires) { presentIds.add(q.Id); }

        Map<Id, List<QC_Checklist_Questionnaire__c>> childrenByParent = new Map<Id, List<QC_Checklist_Questionnaire__c>>();
        List<QC_Checklist_Questionnaire__c> topLevel = new List<QC_Checklist_Questionnaire__c>();
        for (QC_Checklist_Questionnaire__c q : questionnaires) {
            if (q.Parent_Question__c != null && presentIds.contains(q.Parent_Question__c)) {
                if (!childrenByParent.containsKey(q.Parent_Question__c)) {
                    childrenByParent.put(q.Parent_Question__c, new List<QC_Checklist_Questionnaire__c>());
                }
                childrenByParent.get(q.Parent_Question__c).add(q);
            } else {
                topLevel.add(q);
            }
        }

        List<RoomInfo> rooms = new List<RoomInfo>();
        Map<String, RoomInfo> roomByName = new Map<String, RoomInfo>();
        Map<String, LineItemInfo> lineItemByKey = new Map<String, LineItemInfo>();
        Map<String, Integer[]> roomCounters = new Map<String, Integer[]>();
        Map<String, List<String>> remarkLinesByKey = new Map<String, List<String>>();
        Map<String, List<String>> civilKeysByRoom = new Map<String, List<String>>();
        Map<String, List<String>> mepKeysByRoom = new Map<String, List<String>>();

        for (QC_Checklist_Questionnaire__c p : topLevel) {
            String roomName = String.isBlank(p.Section__c) ? UNASSIGNED_ROOM : p.Section__c;
            RoomInfo room = roomByName.get(roomName);
            if (room == null) {
                room = new RoomInfo();
                room.id = slug(roomName);
                room.name = roomName;
                room.civilItems = new List<LineItemInfo>();
                room.mepItems = new List<LineItemInfo>();
                roomByName.put(roomName, room);
                roomCounters.put(roomName, new Integer[]{ 0, 0, 0 });
                civilKeysByRoom.put(roomName, new List<String>());
                mepKeysByRoom.put(roomName, new List<String>());
                rooms.add(room);
            }

            String type = p.Question_Type__c == null ? '' : p.Question_Type__c;
            Boolean noCategory = String.isBlank(p.Question_Category__c);
            String key = roomName + '|' + type + '|' + (noCategory ? '~' + p.Id : p.Question_Category__c);
            LineItemInfo li = lineItemByKey.get(key);
            if (li == null) {
                li = new LineItemInfo();
                li.id = p.Id;
                li.title = noCategory ? p.Question__c : p.Question_Category__c;
                li.category = p.Question_Type__c;

                TableInfo t = new TableInfo();
                t.id = p.Id;
                // t.heading = null;
                // t.category = null;
                // t.intro = null;
                t.columnLabel = p.Question_Type__c;
                t.rows = new List<RowInfo>();
                li.tables = t;

                lineItemByKey.put(key, li);
                remarkLinesByKey.put(key, new List<String>());
                if (type.containsIgnoreCase('MEP')) {
                    room.mepItems.add(li);
                    mepKeysByRoom.get(roomName).add(key);
                } else {
                    room.civilItems.add(li);
                    civilKeysByRoom.get(roomName).add(key);
                }
            }

            TableInfo table = li.tables;
            Integer[] counters = roomCounters.get(roomName);
            List<String> remarkLines = remarkLinesByKey.get(key);

            table.rows.add(toRow(p, responseByQuestionnaire, counters, 1));
            addRemarkLine(p, responseByQuestionnaire, PARENT_INDENT, remarkLines);
            List<QC_Checklist_Questionnaire__c> kids = childrenByParent.get(p.Id);
            if (kids != null) {
                for (QC_Checklist_Questionnaire__c c : kids) {
                    table.rows.add(toRow(c, responseByQuestionnaire, counters, 2));
                    addRemarkLine(c, responseByQuestionnaire, CHILD_INDENT, remarkLines);
                }
            }
        }

        for (RoomInfo room : rooms) {
            Integer[] c = roomCounters.get(room.name);
            room.status = roomStatus(c[0], c[1], c[2]);
            room.remarks = buildRemarks(civilKeysByRoom.get(room.name), mepKeysByRoom.get(room.name), lineItemByKey, remarkLinesByKey);
        }
        return rooms;
    }

    private static void addRemarkLine(QC_Checklist_Questionnaire__c q, Map<Id, QC_Checklist_Responses__c> responses, String indent, List<String> lines) {
        QC_Checklist_Responses__c resp = responses.get(q.Id);
        if (resp == null || String.isBlank(resp.External_Remarks__c)) { return; }
        String remark = resp.External_Remarks__c.trim().replaceAll('[\\r\\n]+', ' ');
        if (String.isBlank(q.Row_Number__c)) {
            lines.add(indent + q.Question__c + ': ' + remark);
        } else {
            lines.add(indent + q.Row_Number__c.trim() + ' ' + remark);
        }
    }

    private static String buildRemarks(List<String> civilKeys, List<String> mepKeys, Map<String, LineItemInfo> lineItemByKey, Map<String, List<String>> remarkLinesByKey) {
        List<String> out = new List<String>();
        appendSection('Civil Items', civilKeys, lineItemByKey, remarkLinesByKey, out);
        appendSection('MEP Items', mepKeys, lineItemByKey, remarkLinesByKey, out);
        return out.isEmpty() ? null : String.join(out, '\n');
    }

    private static void appendSection(String heading, List<String> keys, Map<String, LineItemInfo> lineItemByKey, Map<String, List<String>> remarkLinesByKey, List<String> out) {
        Integer n = 0;
        Boolean headed = false;
        for (String k : keys) {
            List<String> lines = remarkLinesByKey.get(k);
            if (lines == null || lines.isEmpty()) { continue; }
            if (!headed) {
                if (!out.isEmpty()) { out.add(''); }
                out.add(heading);
                headed = true;
            }
            n++;
            out.add(n + '. ' + lineItemByKey.get(k).title);
            out.addAll(lines);
        }
    }

    private static String generateChecklistPdf(Id unitId) {
        try {
            PageReference pdfPage = new PageReference('/apex/HandoverChecklistPdf');
            pdfPage.getParameters().put('unitId', String.valueOf(unitId));
            Blob pdf = pdfPage.getContentAsPDF();
            return EncodingUtil.base64Encode(pdf);
        } catch (Exception e) {
            System.debug('Error in API_HandoverChecklist.generateChecklistPdf ===> ' + e.getMessage() + ' | line ' + e.getLineNumber());
            IntegrationLogUtility.captureError('API_HandoverChecklist', 'generateChecklistPdf', e, null, 'SFA - SFDC');
            return null;
        }
    }

    private static RowInfo toRow(QC_Checklist_Questionnaire__c q, Map<Id, QC_Checklist_Responses__c> responses, Integer[] counters, Integer level) {
        RowInfo r = new RowInfo();
        r.id = q.Id;
        r.label = String.isBlank(q.Row_Number__c) ? q.Question__c : (q.Row_Number__c.trim() + ' ' + q.Question__c);
        r.status = statusOf(q, responses);
        QC_Checklist_Responses__c resp = responses.get(q.Id);
        r.qty = (resp == null || resp.External_Handed_Over_Quantity__c == null) ? String.valueOf(0) : String.valueOf(resp.External_Handed_Over_Quantity__c.intValue());
        if (resp != null) { tally(r.status, counters); }
        r.level = level;
        r.unit = q.Unit__c;
      //  r.requiredQty = q.Quantity__c == null ? null : String.valueOf(q.Quantity__c.intValue());
        r.handedQty = (resp == null || resp.External_Handed_Over_Quantity__c == null) ? null : String.valueOf(resp.External_Handed_Over_Quantity__c.intValue());
        r.remarks = resp == null ? null : resp.External_Remarks__c;
        r.externalCompleted = (resp != null && resp.External_Completed__c == true);
        return r;
    }

    @TestVisible
    private static String statusOf(QC_Checklist_Questionnaire__c q, Map<Id, QC_Checklist_Responses__c> responses) {
        QC_Checklist_Responses__c resp = responses.get(q.Id);
        return (resp != null && resp.External_Completed__c == true) ? ST_COMPLETED : ST_RECTIFICATION;
    }

    private static void tally(String status, Integer[] counters) {
        counters[0]++;
        if (status == ST_COMPLETED) { counters[1]++; }
        else { counters[2]++; }
    }

    @TestVisible
    private static String roomStatus(Integer total, Integer completed, Integer rectification) {
        if (rectification > 0) { return ROOM_IN_RECTIFICATION; }
        return ROOM_COMPLETED;
    }

    private class OrderedQuestionnaire implements Comparable {
        QC_Checklist_Questionnaire__c q;
        OrderedQuestionnaire(QC_Checklist_Questionnaire__c q) { this.q = q; }
        public Integer compareTo(Object other) {
            QC_Checklist_Questionnaire__c o = ((OrderedQuestionnaire) other).q;
            Decimal a = q.Display_Order__c == null ? 999999999 : q.Display_Order__c;
            Decimal b = o.Display_Order__c == null ? 999999999 : o.Display_Order__c;
            if (a != b) { return a < b ? -1 : 1; }
            Decimal ia = q.Item_order__c == null ? 999999999 : q.Item_order__c;
            Decimal ib = o.Item_order__c == null ? 999999999 : o.Item_order__c;
            if (ia != ib) { return ia < ib ? -1 : 1; }
            return q.Name.compareTo(o.Name);
        }
    }

    private static List<QC_Checklist_Questionnaire__c> sortByDisplayOrder(List<QC_Checklist_Questionnaire__c> records) {
        List<OrderedQuestionnaire> wrapped = new List<OrderedQuestionnaire>();
        for (QC_Checklist_Questionnaire__c q : records) { wrapped.add(new OrderedQuestionnaire(q)); }
        wrapped.sort();
        List<QC_Checklist_Questionnaire__c> sorted = new List<QC_Checklist_Questionnaire__c>();
        for (OrderedQuestionnaire w : wrapped) { sorted.add(w.q); }
        return sorted;
    }

    private static String getFileExtension(String fileName) {
        if (String.isBlank(fileName)) { return ''; }
        String trimmed = fileName.trim();
        Integer lastDot = trimmed.lastIndexOf('.');
        if (lastDot <= 0 || lastDot == trimmed.length() - 1) { return ''; }
        return trimmed.substring(lastDot + 1).toLowerCase();
    }

    private static Id parseUnitId(String raw) {
        Id parsed;
        try {
            parsed = Id.valueOf(raw);
        } catch (Exception e) {
            throw err(400, 'unitId is not a valid Salesforce Id');
        }
        if (parsed.getSObjectType() != Unit__c.SObjectType) {
            throw err(400, 'unitId is not a valid Unit Id');
        }
        return parsed;
    }

    @TestVisible
    private static String slug(String name) {
        String s = name.toLowerCase().replaceAll('[^a-z0-9]+', '-');
        s = s.replaceAll('^-+|-+$', '');
        return String.isBlank(s) ? 'room' : s;
    }

    private static ChecklistException err(Integer code, String msg) {
        ChecklistException e = new ChecklistException(msg);
        e.statusCode = code;
        return e;
    }

    private static ApiResponse failure(Integer code, String msg) {
        ApiResponse r = new ApiResponse();
        r.success = false;
        r.statusCode = code;
        r.message = msg;
        return r;
    }

    public class ChecklistException extends Exception {
        public Integer statusCode;
    }

    global class ApiResponse {
        public Boolean success;
        public Integer statusCode;
        public String message;
        public ChecklistData data;
    }

    global class ChecklistData {
        public String propertyId;
        public String unitId;
        public PropertyInfo property;
        public String checklistUrl;
        public List<RoomInfo> rooms;
        transient public String apartmentType;
        transient public String tower;
        transient public String level;
        transient public String apartment;
    }

    global class PropertyInfo {
        public String name;
        public String configuration;
        public String imageUrl;
    }

    global class RoomInfo {
        public String id;
        public String name;
        public String status;
        public String remarks;
        public List<LineItemInfo> civilItems;
        public List<LineItemInfo> mepItems;
    }

    global class LineItemInfo {
        public String id;
        public String title;
        public String category;
        public TableInfo tables;
    }

    global class TableInfo {
        public String id;
        public String heading;
        public String category;
        public String intro;
        public String columnLabel;
        public List<RowInfo> rows;
    }

    global class RowInfo {
        public String id;
        public String label;
        public String status;
        public String qty;
        transient public Integer level;
        transient public String unit;
       // transient public String requiredQty;
        transient public String handedQty;
        transient public String remarks;
        public Boolean externalCompleted;
    }
}