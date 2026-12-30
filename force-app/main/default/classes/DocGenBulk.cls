public with sharing class DocGenBulk {
    public static Boolean isRunning = false;
    private static final Integer MAX_ITEMS = 200;
    private static final Integer MAX_WAITS = 10;               // about 10 minutes of waiting per document
    private static final Integer CHUNK_SIZE = 10;              // documents delivered per execution
    private static final Integer CHUNK_BYTES = 2500000;        // PDF bytes per execution (heap limit)

    public class Item {
        public Id recordId;
        public String configKey;
        public Id lawyerId;                    // deeds, SPA, addendum, attestation
        public String deedNumber;
        public Id signatoryId;                 // attestation
        public Id costSheetId;                 // cost sheet
        public Id projectId;                   // referral agreement
        public String paymentFrequency;        // referral agreement
        public String interestSelectionJson;   // tranche calling letter
        public String dgpId;                   // set by the job
        public Integer waits;
        public String paymentScheduleId;
    }

    @AuraEnabled
    public static Id sendTrancheLetters(List<Id> paymentScheduleIds) {
        Map<Id, Map<String, Boolean>> byOpportunity = new Map<Id, Map<String, Boolean>>();
        for (Payment_Schedule__c ps : [
            SELECT Id, Opportunity__c, Send_Interest__c FROM Payment_Schedule__c
            WHERE Id IN :paymentScheduleIds WITH SYSTEM_MODE
        ]) {
            if (!byOpportunity.containsKey(ps.Opportunity__c)) {
                byOpportunity.put(ps.Opportunity__c, new Map<String, Boolean>());
            }
            byOpportunity.get(ps.Opportunity__c).put(String.valueOf(ps.Id), ps.Send_Interest__c);
        }

        List<Item> items = new List<Item>();
        for (Id oppId : byOpportunity.keySet()) {
            Item item = new Item();
            item.recordId = oppId;
            item.configKey = 'Tranche_Calling_Letter';
            item.interestSelectionJson = JSON.serialize(byOpportunity.get(oppId));
            items.add(item);
        }
        return generateAndSend(JSON.serialize(items));
    }

    @TestVisible private static Boolean runReceiptJobInTests = false;

    // Called by ReceiptTriggerHandler with the receipts that need an acknowledgement
    public static void sendReceiptAcknowledgements(List<Id> receiptIds) {
        if (receiptIds.isEmpty() || (Test.isRunningTest() && !runReceiptJobInTests)) {
            return;
        }
        if (Limits.getQueueableJobs() >= Limits.getLimitQueueableJobs()) {
            System.debug(LoggingLevel.ERROR, 'Receipt acknowledgements not queued (queueable limit): ' + receiptIds.size());
            return;
        }
        List<Item> items = new List<Item>();
        for (Id receiptId : receiptIds) {
            Item item = new Item();
            item.recordId = receiptId;
            item.configKey = 'Payment_Acknowledgement';
            items.add(item);
        }
        System.enqueueJob(new Job(items));
    }

    // One entry point for 1 or many documents
    @AuraEnabled
    public static Id generateAndSend(String requestsJson) {
        List<Item> items = (List<Item>) JSON.deserialize(requestsJson, List<Item>.class);
        if (items == null || items.isEmpty() || items.size() > MAX_ITEMS) {
            String message = 'Select between 1 and ' + MAX_ITEMS + ' documents.';
            AuraHandledException ex = new AuraHandledException(message);
            ex.setMessage(message);
            throw ex;
        }
        return System.enqueueJob(new Job(items));
    }

    // Phase 1: generate, ONE document per execution (limits reset every time).
    // Phase 2: when all of them are ready, upload + email + delete in batches.
    public class Job implements Queueable, Database.AllowsCallouts {
        private List<Item> toGenerate;
        private List<Item> toDeliver = new List<Item>();
        private List<String> results = new List<String>();
        private Boolean delivering = false;

        public Job(List<Item> items) {
            toGenerate = items;
        }

        public void execute(QueueableContext ctx) {
            DocGenBulk.isRunning = true;
            Integer delayMinutes = 0;

            Integer next = delivering ? null : nextToGenerate();
            if (next != null) {
                generate(toGenerate.remove(next));
            } else if (!toDeliver.isEmpty()) {
                if (delivering || allReady()) {
                    delivering = true;
                    deliverChunk();
                } else if (!toDeliver.isEmpty()) {
                    delayMinutes = 1;
                }
            }

            if (toDeliver.isEmpty()) {
                delivering = false;
            }
            if (toGenerate.isEmpty() && toDeliver.isEmpty()) {
                sendSummary();
                return;
            }
            System.enqueueJob(this, delayMinutes);
        }

        // A cost sheet number is only saved on send, so only one cost sheet can be waiting to be sent.
        // Any further cost sheets get their own generate + send round afterwards.
        private Integer nextToGenerate() {
            Boolean costSheetPending = false;
            for (Item d : toDeliver) {
                if (d.configKey == 'Cost_Sheet_Letter') { costSheetPending = true; }
            }
            for (Integer i = 0; i < toGenerate.size(); i++) {
                if (!(costSheetPending && toGenerate[i].configKey == 'Cost_Sheet_Letter')) {
                    return i;
                }
            }
            return null;
        }

        private void generate(Item item) {
            try {
                DocGenController.GenerateResult r;
                if (item.configKey == 'Payment_Acknowledgement') {
                    r = DocGenController.generateReceiptAcknowledgement(item.recordId);
                } else if (item.configKey == 'Tranche_Calling_Letter') {
                    r = DocGenController.generateTrancheLetter(item.recordId, item.interestSelectionJson, item.paymentScheduleId);
                } else if (item.configKey == 'Cost_Sheet_Letter') {
                    r = DocGenController.generateCostSheetLetter(item.recordId, item.costSheetId);
                } else if (item.configKey == 'Attestation') {
                    r = DocGenController.generateAttestation(item.recordId, item.lawyerId, item.signatoryId);
                }else if (item.configKey == 'Tranche_Call_1_Reminder') {
                    if (item.paymentScheduleId == null) {
                        log(item, 'FAILED: Payment Schedule Id is required for First Reminder.');
                        return;
                    }
                    r = DocGenController.generateFirstReminderLetter(
                        String.valueOf(item.recordId), item.interestSelectionJson, item.paymentScheduleId );
                } else if (item.configKey == 'Tranche_Call_1_Reminder' && item.paymentScheduleId != null) {
                     r = DocGenController.generateFirstReminderLetter(item.recordId, item.interestSelectionJson, item.paymentScheduleId);
                }
                else {
                    r = DocGenController.generateDocument(item.recordId, item.configKey, item.lawyerId, item.deedNumber);
                }

                if (r.isSuccess != true) {
                    log(item, 'FAILED: ' + r.errorMessage);
                    return;
                }
                item.dgpId = r.dgpId;
                item.waits = 0;
                toDeliver.add(item);
            } catch (Exception e) {
                log(item, 'FAILED: ' + e.getMessage());
            }
        }

        // True when no document is still generating. Failed and timed-out ones are logged and dropped.
        private Boolean allReady() {
            Set<String> ids = new Set<String>();
            for (Item item : toDeliver) { ids.add(item.dgpId); }
            Map<Id, DocumentGenerationProcess> dgps = new Map<Id, DocumentGenerationProcess>([
                SELECT Status, ResponseText FROM DocumentGenerationProcess
                WHERE Id IN :ids WITH SYSTEM_MODE
            ]);

            Boolean pending = false;
            List<Item> remaining = new List<Item>();
            for (Item item : toDeliver) {
                DocumentGenerationProcess dgp = dgps.get((Id) item.dgpId);
                if (dgp == null) {
                    log(item, 'FAILED: the generation record was not found');
                } else if (dgp.Status == 'Failure') {
                    log(item, 'FAILED: ' + dgp.ResponseText);
                } else if (dgp.Status == 'Success') {
                    if (item.configKey == 'Attestation') {
                        log(item, 'GENERATED, not sent (no delivery is configured)');
                    } else {
                        remaining.add(item);
                    }
                } else if (item.waits >= MAX_WAITS) {
                    log(item, 'FAILED: generation timed out');
                } else {
                    item.waits++;
                    pending = true;
                    remaining.add(item);
                }
            }
            toDeliver = remaining;
            return !pending && !toDeliver.isEmpty();
        }

        private void deliverChunk() {
            List<Item> chunk = takeChunk();
            List<DocGenDelivery.Delivery> deliveries = new List<DocGenDelivery.Delivery>();
            for (Item item : chunk) {
                deliveries.add(new DocGenDelivery.Delivery(item.recordId, item.dgpId, item.configKey, item.interestSelectionJson));
            }
            try {
                DocGenDelivery.deliverBulk(deliveries);
                for (Integer i = 0; i < chunk.size(); i++) {
                    log(chunk[i], deliveries[i].outcome);
                }
            } catch (Exception e) {
                for (Item item : chunk) { log(item, 'FAILED: ' + e.getMessage()); }
            }
        }

        // Up to CHUNK_SIZE documents and CHUNK_BYTES of PDF (always at least one)
        private List<Item> takeChunk() {
            List<String> dgpIds = new List<String>();
            for (Integer i = 0; i < Math.min(CHUNK_SIZE, toDeliver.size()); i++) {
                dgpIds.add(toDeliver[i].dgpId);
            }
            Map<Id, Id> versionByDgp = new Map<Id, Id>();
            for (DocumentGenerationProcess dgp : [
                SELECT ResponseText FROM DocumentGenerationProcess WHERE Id IN :dgpIds WITH SYSTEM_MODE
            ]) {
                if (dgp.ResponseText != null && dgp.ResponseText.trim().startsWith('068')) {
                    versionByDgp.put(dgp.Id, (Id) dgp.ResponseText.trim());
                }
            }
            Map<Id, ContentVersion> versions = new Map<Id, ContentVersion>([
                SELECT ContentSize FROM ContentVersion WHERE Id IN :versionByDgp.values() WITH SYSTEM_MODE
            ]);

            List<Item> chunk = new List<Item>();
            Integer bytes = 0;
            while (!toDeliver.isEmpty() && chunk.size() < CHUNK_SIZE) {
                ContentVersion cv = versions.get(versionByDgp.get((Id) toDeliver[0].dgpId));
                Integer size = cv == null || cv.ContentSize == null ? 0 : cv.ContentSize;
                if (!chunk.isEmpty() && bytes + size > CHUNK_BYTES) { break; }
                bytes += size;
                chunk.add(toDeliver.remove(0));
            }
            return chunk;
        }

        private void log(Item item, String outcome) {
            results.add(item.configKey + ' / ' + item.recordId + ' - ' + outcome);
        }

        private void sendSummary() {
            // Automatic receipts that all went through need no summary email
            Boolean needed = false;
            for (String line : results) {
                if (!line.startsWith('Payment_Acknowledgement') || !line.endsWith(' - SENT')) { needed = true; }
            }
            if (!needed) { return; }
            Messaging.SingleEmailMessage mail = new Messaging.SingleEmailMessage();
            mail.setTargetObjectId(UserInfo.getUserId());
            mail.setSaveAsActivity(false);
            mail.setSubject('Bulk document results');
            mail.setPlainTextBody(String.join(results, '\n'));
            try {
                mail.setOrgWideEmailAddressId(DocGenDelivery.defaultSender().Id);
            } catch (Exception e) {
                // still send the summary, so the missing address is reported
                System.debug(LoggingLevel.ERROR, e.getMessage());
            }
            Messaging.sendEmail(new List<Messaging.SingleEmailMessage>{ mail }, false);
        }
    }
}