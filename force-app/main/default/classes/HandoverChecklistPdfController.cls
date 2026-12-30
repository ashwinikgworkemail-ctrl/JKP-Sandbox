public without sharing class HandoverChecklistPdfController {

        public String propertyTitle { get; private set; }
        public String apartmentType { get; private set; }
        public String tower { get; private set; }
        public String level { get; private set; }
        public String apartment { get; private set; }
        public List<PdfLine> lines { get; private set; }

        public HandoverChecklistPdfController() {
            lines = new List<PdfLine>();
            propertyTitle = '';
            apartmentType = '';
            tower = '';
            level = '';
            apartment = '';

            String raw = ApexPages.currentPage().getParameters().get('unitId');
            if (String.isBlank(raw)) {
                return;
            }

            API_HandoverChecklist.ChecklistData data = API_HandoverChecklist.buildData(Id.valueOf(raw));
            propertyTitle = data.property == null ? '' : nz(data.property.name).toUpperCase();
            apartmentType = nz(data.apartmentType);
            tower = nz(data.tower);
            level = nz(data.level);
            apartment = nz(data.apartment);

            for (API_HandoverChecklist.RoomInfo room : data.rooms) {
                Integer start = lines.size();
                addSection('Civil Items', room.civilItems);
                addSection('MEP Items', room.mepItems);
                if (lines.size() > start) {
                    lines[start].room = room.name;
                    lines[start].roomStart = true;
                    lines[lines.size() - 1].roomEnd = true;
                }
            }
        }

        private void addSection(String heading, List<API_HandoverChecklist.LineItemInfo> items) {
            if (items == null || items.isEmpty()) { return; }
            lines.add(new PdfLine('section', heading));
            for (API_HandoverChecklist.LineItemInfo li : items) {
                lines.add(new PdfLine('item', li.title));
                for (API_HandoverChecklist.RowInfo r : li.tables.rows) {
                    PdfLine l = new PdfLine('row', r.label);
                    l.unit = nz(r.unit);
                //    l.requiredQty = nz(r.requiredQty);
                    l.handedQty = nz(r.handedQty);
                    l.remarks = nz(r.remarks);
                    l.indentClass = r.level == 2 ? 'l2' : 'l1';
                    l.qcCompleted = (r.externalCompleted == true);
                    lines.add(l);
                }
            }
        }

        private static String nz(String s) {
            return s == null ? '' : s;
        }

        public class PdfLine {
            public String kind { get; set; }
            public String room { get; set; }
            public Boolean roomStart { get; set; }
            public Boolean roomEnd { get; set; }
            public String text { get; set; }
            public String unit { get; set; }
         //   public String requiredQty { get; set; }
            public Boolean qcCompleted { get; set; }
            public String handedQty { get; set; }
            public String remarks { get; set; }
            public String indentClass { get; set; }

            public PdfLine(String kind, String text) {
                this.kind = kind;
                this.text = text == null ? '' : text;
                this.room = '';
                this.roomStart = false;
                this.roomEnd = false;
                this.unit = '';
              //  this.requiredQty = '';
                this.qcCompleted = false;
                this.handedQty = '';
                this.remarks = '';
                this.indentClass = 'l1';
            }

            public String itemCss {
                get {
                    return 'ci' + (roomStart ? ' rs' : '') + (roomEnd ? ' re' : '');
                }
            }
        }
    }