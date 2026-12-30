/**
 * The PDF attached to the rectification email sent to the project's contractors: every checklist
 * point the inspection engineer left unticked, in a table.
 *
 * It reads the checklist exactly as the inspection screen does (ChecklistFormController
 * .getInspectionData) and applies the screen's own rule for what a point is and whether it is
 * ticked, so the PDF lists the same lines the engineer saw under "Points not ticked":
 *   - a point is any line with question text that is not a Section / Category / Item heading;
 *   - Internal QC reads the internal tick, External QC the external one (the stage follows the
 *     request's status, as on the screen).
 */
public with sharing class QcRectificationPdf {

    private static final Set<String> HEADING_ROW_TYPES = new Set<String>{ 'section', 'category', 'item' };

    public class Result {
        public String fileName;
        public Blob body;
        public Integer openCount;
        public Integer totalCount;
    }

    public static Result build(Id qcRequestId) {
        QC_Request__c qc = [
            SELECT Id, Name, QC_Request_Status__c, QC_Rework_Counter__c, HandOver_Rework_Counter__c,
                   Inspection_Engineer__r.Name
            FROM QC_Request__c
            WHERE Id = :qcRequestId
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        ChecklistFormController.InspectionData data =
            ChecklistFormController.getInspectionData(qcRequestId, null);
        Boolean external = data.qcStage == 'External';

        List<ChecklistFormController.InspectionRow> open = new List<ChecklistFormController.InspectionRow>();
        Integer total = 0;
        for (ChecklistFormController.InspectionRow row : data.rows) {
            if (!isPoint(row)) {
                continue;
            }
            total++;
            Boolean ticked = external ? row.completed == true : row.internalQcCompleted == true;
            if (!ticked) {
                open.add(row);
            }
        }

        Decimal round = external ? qc.HandOver_Rework_Counter__c : qc.QC_Rework_Counter__c;
        String stageLabel = external ? 'External QC' : 'Internal QC';

        Result result = new Result();
        result.openCount = open.size();
        result.totalCount = total;
        result.fileName = qc.Name.replace(' ', '') + ' - ' + stageLabel + ' points to rectify.pdf';
        result.body = Blob.toPdf(html(qc, data, stageLabel, round, open, total));
        return result;
    }

    private static Boolean isPoint(ChecklistFormController.InspectionRow row) {
        String rowType = row.rowType == null ? '' : row.rowType.trim().toLowerCase();
        return String.isNotBlank(row.question) && !HEADING_ROW_TYPES.contains(rowType);
    }

    private static String html(
        QC_Request__c qc, ChecklistFormController.InspectionData data, String stageLabel,
        Decimal round, List<ChecklistFormController.InspectionRow> open, Integer total
    ) {
        String generated = System.now().format('dd MMM yyyy, h:mm a');
        String out = '<html><head><style>'
            + '@page { size: A4 landscape; margin: 14mm 12mm 16mm 12mm;'
            + ' @bottom-left { content: "' + esc(qc.Name) + ' - ' + esc(stageLabel) + ' points to rectify"; font-family: Arial, Helvetica, sans-serif; font-size: 8pt; color: #6b7280; }'
            + ' @bottom-right { content: "Page " counter(page) " of " counter(pages); font-family: Arial, Helvetica, sans-serif; font-size: 8pt; color: #6b7280; } }'
            + 'thead { display: table-header-group; }'
            + 'tr { page-break-inside: avoid; }'
            + 'body { font-family: Arial, Helvetica, sans-serif; font-size: 9.5pt; color: #1f2937; }'
            + '.band { background-color: #17274d; color: #ffffff; padding: 10px 14px; }'
            + '.brand { font-size: 9pt; letter-spacing: 2px; }'
            + '.title { font-size: 16pt; font-weight: bold; margin-top: 2px; }'
            + 'table.facts { width: 100%; border-collapse: collapse; margin: 10px 0 6px 0; }'
            + 'table.facts td { padding: 4px 6px; border: 1px solid #e5e7eb; }'
            + 'td.k { color: #6b7280; width: 12%; background-color: #f9fafb; }'
            + 'td.v { font-weight: bold; width: 21%; }'
            + '.summary { margin: 8px 0 10px 0; padding: 7px 10px; background-color: #fef3f2; border-left: 4px solid #b42318; }'
            + 'table.points { width: 100%; border-collapse: collapse; -fs-table-paginate: paginate; }'
            + 'table.points th { background-color: #17274d; color: #ffffff; text-align: left; padding: 6px; font-size: 9pt; }'
            + 'table.points td { padding: 5px 6px; border-bottom: 1px solid #e5e7eb; vertical-align: top; }'
            + 'tr.alt td { background-color: #f9fafb; }'
            + 'td.n { width: 3%; color: #6b7280; }'
            + '.foot { margin-top: 12px; font-size: 8pt; color: #6b7280; }'
            + '</style></head><body>';

        out += '<div class="band"><div class="brand">JOHN KEELLS PROPERTIES</div>'
            + '<div class="title">' + esc(stageLabel) + ' &#8211; Points to Rectify</div></div>';

        out += '<table class="facts">'
            + '<tr>' + fact('QC Request', qc.Name) + fact('Project', data.projectName) + fact('Unit', data.unitName) + '</tr>'
            + '<tr>' + fact('Tower', data.tower) + fact('Level', data.level) + fact('Unit Type', data.unitType) + '</tr>'
            + '<tr>' + fact('Inspection Engineer', qc.Inspection_Engineer__r?.Name)
            + fact('Rectification round', round == null ? '1' : String.valueOf(round.intValue()))
            + fact('Date', generated) + '</tr>'
            + '</table>';

        out += '<div class="summary"><b>' + open.size() + ' of ' + total + '</b> checklist '
            + (total == 1 ? 'point was' : 'points were')
            + ' not ticked by the inspection engineer. Please rectify each point below and inform the QC Manager once done.</div>';

        if (open.isEmpty()) {
            out += '<p>No open points.</p>';
        } else {
            // The heading row repeats at the top of every page (thead).
            out += '<table class="points"><thead><tr><th>#</th><th style="width:12%">Room / Area</th>'
                + '<th style="width:10%">Type</th><th style="width:18%">Item</th>'
                + '<th>Checklist point</th><th style="width:7%">Qty</th><th style="width:20%">Engineer\'s remarks</th></tr></thead><tbody>';
            Integer i = 0;
            for (ChecklistFormController.InspectionRow row : open) {
                i++;
                String point = (String.isBlank(row.rowNumber) ? '' : row.rowNumber.trim() + ' ') + row.question.trim();
                String qty = row.quantity == null ? ''
                    : (row.quantity.stripTrailingZeros().toPlainString() + (String.isBlank(row.unit) ? '' : ' ' + row.unit));
                out += '<tr' + (Math.mod(i, 2) == 0 ? ' class="alt"' : '') + '>'
                    + '<td class="n">' + i + '</td>'
                    + '<td>' + esc(row.section) + '</td>'
                    + '<td>' + esc(row.questionType) + '</td>'
                    + '<td>' + esc(row.category) + '</td>'
                    + '<td>' + esc(point) + '</td>'
                    + '<td>' + esc(qty) + '</td>'
                    + '<td>' + esc(row.remarks) + '</td>'
                    + '</tr>';
            }
            out += '</tbody></table>';
        }

        out += '<div class="foot">Generated from Salesforce on ' + esc(generated)
            + ' for ' + esc(qc.Name) + '.</div></body></html>';
        return out;
    }

    private static String fact(String label, String value) {
        return '<td class="k">' + esc(label) + '</td><td class="v">' + esc(value) + '</td>';
    }

    private static String esc(String value) {
        return value == null ? '' : value.escapeHtml4();
    }
}