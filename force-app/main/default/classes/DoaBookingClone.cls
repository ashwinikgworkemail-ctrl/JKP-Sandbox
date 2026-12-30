/**
 * Carries a cancelled booking's record set over to the new buyer's booking (BRD DOA 11.6).
 *
 * The transfer is a CLONE, not a move: DOA 11.4 says the cancelled Opportunity keeps its full
 * history, receipts and documents, so nothing is re-parented and nothing is deleted. Payment
 * Schedules could not be moved even if we wanted to - their master-detail to Opportunity has
 * reparenting switched off.
 *
 * Objects are cloned in dependency order and every old-to-new id is remembered, so a child that
 * pointed at another cloned record is re-pointed at the clone rather than left pointing back at the
 * cancelled booking. That is what keeps a receipt's link to its own payment schedule intact.
 *
 * It runs asynchronously because a booking can carry a lot of rows, and the Signing task that
 * triggers it is already doing a great deal in its own transaction.
 *
 * SharePoint ids are deliberately NOT copied. Two Document records pointing at one folder would
 * mean deleting either one reaches into the other booking's files; the new booking gets folders of
 * its own instead.
 */
public without sharing class DoaBookingClone implements Queueable {

    // WHAT CARRIES OVER, and nothing else (settled 13 November).
    //
    //   Cost Sheet                    the FINALISED one only - the drafts are working papers
    //   Cost Sheet Payment Schedules  the finalised sheet's own, found through it
    //   Payment Schedules             all of them
    //   Escrow Account                carried
    //   Documents                     the folder structure, not the files
    //
    // Deliberately NOT carried: Receipt Log, SAP Receipts, Visits and Applicants. Those record what
    // happened to the OUTGOING customer - money they paid, places they visited, who they were - and
    // they stay with the booking being cancelled, which keeps its full history (DOA 11.4). Receipt
    // Payment Schedule Links go with the receipts: without them they would only point back at the
    // old booking's rows.
    private static final List<String> BY_OPPORTUNITY = new List<String>{
        'Payment_Schedule__c',
        'Escrow_Account__c',
        'Document__c'
    };

    // Only the finalised cost sheet travels; the drafts are left behind.
    private static final String FINALISED_COST_SHEET =
        'Opportunity__c = :parentId AND finalize_CostSheet__c = true';

    // Children of a cloned record rather than of the Opportunity, found through their own parent
    // once it exists. The Cost Sheet Payment Schedules follow the finalised sheet, so a draft
    // sheet's schedules are not dragged along.
    //
    // Sub_Document__c is deliberately absent. Those rows ARE the files: each points at a document
    // in SharePoint. The new booking gets the folder STRUCTURE and nothing else.
    private static final Map<String, String> BY_PARENT = new Map<String, String>{
        'Cost_Sheet_Payment_Schedule__c' => 'Cost_Sheet__c'
    };

    // Fields holding a SharePoint item id: copying one would share a folder between two bookings.
    private static final Set<String> SHAREPOINT_IDS = new Set<String>{
        'document_id__c', 'item_id__c', 'folderid__c'
    };

    private final Id sourceOppId;
    private final Id targetOppId;

    public DoaBookingClone(Id sourceOppId, Id targetOppId) {
        this.sourceOppId = sourceOppId;
        this.targetOppId = targetOppId;
    }

    public void execute(QueueableContext context) {
        run(sourceOppId, targetOppId);

        // The folders follow once the records exist, in a job of its own because they are callouts.
        // The outgoing customer's folder is only marked; nothing of theirs is moved or deleted.
        if (!Test.isRunningTest()) {
            System.enqueueJob(new DoaSharePointTransfer(targetOppId, sourceOppId));
        }
    }

    @TestVisible
    private static void run(Id sourceOppId, Id targetOppId) {
        // Every original id mapped to its clone, so later objects re-point at the clones
        Map<Id, Id> cloned = new Map<Id, Id>();

        // Copied receipts are not new money: letting the allocation engine see them would pay the
        // schedules down twice and write links back onto the booking being cancelled.
        ReceiptTriggerHandler.skipAllocation = true;
        try {
            cloneAll(cloned, sourceOppId, targetOppId);
        } finally {
            ReceiptTriggerHandler.skipAllocation = false;
        }
    }

    private static void cloneAll(Map<Id, Id> cloned, Id sourceOppId, Id targetOppId) {
        // The finalised cost sheet first, so its payment schedules can follow it by id.
        cloneWhere('Cost_Sheet__c', FINALISED_COST_SHEET, sourceOppId, targetOppId, cloned);
        for (String typeName : BY_PARENT.keySet()) {
            cloneThroughParent(typeName, BY_PARENT.get(typeName), targetOppId, cloned);
        }
        for (String typeName : BY_OPPORTUNITY) {
            cloneWhere(typeName, 'Opportunity__c = :parentId', sourceOppId, targetOppId, cloned);
        }
    }

    private static void cloneWhere(String typeName, String clause, Id parentId, Id targetOppId,
                                   Map<Id, Id> cloned) {
        List<String> fields = writableFields(typeName);
        if (fields.isEmpty()) {
            return;
        }
        List<SObject> source = Database.query(
            'SELECT Id, ' + String.join(fields, ', ') + ' FROM ' + typeName + ' WHERE ' + clause
            + ' WITH SYSTEM_MODE');
        insertClones(typeName, fields, source, targetOppId, cloned);
    }

    private static void cloneThroughParent(String typeName, String parentField, Id targetOppId,
                                           Map<Id, Id> cloned) {
        if (cloned.isEmpty()) {
            return;
        }
        List<String> fields = writableFields(typeName);
        if (fields.isEmpty() || !fieldsOf(typeName).containsKey(parentField.toLowerCase())) {
            return;
        }
        Set<Id> parents = cloned.keySet();
        List<SObject> source = Database.query(
            'SELECT Id, ' + String.join(fields, ', ') + ' FROM ' + typeName
            + ' WHERE ' + parentField + ' IN :parents WITH SYSTEM_MODE');
        insertClones(typeName, fields, source, targetOppId, cloned);
    }

    private static void insertClones(String typeName, List<String> fields, List<SObject> source,
                                     Id targetOppId, Map<Id, Id> cloned) {
        if (source.isEmpty()) {
            return;
        }
        Map<String, Schema.SObjectField> byName = fieldsOf(typeName);
        List<SObject> copies = new List<SObject>();
        List<Id> originals = new List<Id>();

        for (SObject record : source) {
            SObject copy = Schema.getGlobalDescribe().get(typeName).newSObject();
            for (String field : fields) {
                Object value = record.get(field);
                if (SHAREPOINT_IDS.contains(field.toLowerCase())) {
                    continue;                      // the new booking gets its own folders
                }
                if (field.equalsIgnoreCase('Opportunity__c')) {
                    copy.put(field, targetOppId);
                    continue;
                }
                // A reference to something that has just been cloned follows the clone
                if (value instanceof Id && cloned.containsKey((Id) value)) {
                    copy.put(field, cloned.get((Id) value));
                    continue;
                }
                try {
                    copy.put(field, value);
                } catch (SObjectException platformOwnsIt) {
                    // Same guard as the Opportunity copy: a field the platform will not be written.
                    System.debug(LoggingLevel.INFO, 'DOA clone skipped ' + typeName + '.' + field);
                }
            }
            copies.add(copy);
            originals.add(record.Id);
        }

        // Children inherit the outgoing booking's lookups too, so a stale one here would fail the
        // whole clone the same way it failed the booking transfer.
        Set<String> dropped = saveClearingRejectedLookups(copies, true);
        for (Integer i = 0; i < copies.size(); i++) {
            cloned.put(originals[i], copies[i].Id);
        }
        System.debug(LoggingLevel.INFO, 'DOA clone: ' + copies.size() + ' ' + typeName
            + (dropped.isEmpty() ? '' : ' (dropped ' + String.join(new List<String>(dropped), ', ') + ')'));
    }

    // Fields the platform owns and will not accept on insert. Everything else is fair game.
    private static final Set<String> NOT_WRITABLE = new Set<String>{
        'id', 'isdeleted', 'createdbyid', 'createddate', 'lastmodifiedbyid', 'lastmodifieddate',
        'systemmodstamp', 'lastactivitydate', 'lastvieweddate', 'lastreferenceddate',
        'connectionreceivedid', 'connectionsentid', 'mayedit', 'islocked', 'userrecordaccessid',
        'isclosed', 'iswon', 'forecastcategory', 'hasopportunitylineitem', 'hasopenactivity',
        'hasoverduetask', 'ispriorityrecord', 'ageindays', 'lastactivityindays', 'pushcount',
        'laststagechangedate', 'laststagechangeindays', 'lastsynctime', 'fiscalquarter',
        'fiscalyear', 'fiscal', 'lastamountchangedhistoryid', 'lastclosedatechangedhistoryid'
    };

    /**
     * What may be copied, judged by the FIELD's nature and never by the running user's rights.
     *
     * isCreateable() was the obvious thing to ask and it was wrong: it answers "may the CURRENT
     * USER create this", and this runs as whoever closed the Signing task. For a Customer Service
     * user with no create access on Cost Sheets or Receipts it returned false for every field, the
     * list came back empty, and the clone copied NOTHING while reporting success. The inserts run
     * in system mode, so the user's own rights were never the point.
     *
     * Checked against an administrator's own isCreateable() on Opportunity and all ten cloned
     * objects: an exact match, so nothing is carried that the platform would refuse.
     *
     * A UNIQUE field is never copied either: its value can sit on one record only, so the copy is
     * refused as a duplicate and the whole signing rolls back. That is what stopped every Signing on a
     * booking SAP had already given a Sales Order No. (SAP_Sales_Order_No__c, QA 2026-12-28). The
     * new booking starts without it; the outgoing booking keeps its own.
     */
    public static Boolean copyable(Schema.DescribeFieldResult d) {
        return !d.isAutoNumber() && !d.isCalculated() && !d.isUnique()
            && !NOT_WRITABLE.contains(d.getName().toLowerCase());
    }

    /**
     * Saves records, blanking any value a REQUIRED LOOKUP FILTER rejects, and returns what it
     * had to drop.
     *
     * A lookup filter is checked when a record is SAVED and never retroactively, so a booking can
     * sit for months holding a Sales Member whose role has since changed. Nothing complains until
     * something saves it again - and a Deed of Assignment saves it twice: once copying the value
     * onto the new booking, and once, far less obviously, UPDATING the old booking to cancel it.
     * An update re-validates every filtered lookup on the record, including fields it does not
     * touch, so the cancellation fails even when the copy has been fixed.
     *
     * A deed must not be stopped by stale reference data. The unit changes hands, the offending
     * value is dropped, and the caller names the dropped fields to whoever closed the task so
     * somebody re-picks them.
     *
     * Any other error is rethrown untouched, so a real problem still surfaces as it did before.
     */
    public static Set<String> saveClearingRejectedLookups(List<SObject> records, Boolean isInsert) {
        Set<String> dropped = new Set<String>();
        List<SObject> pending = new List<SObject>(records);

        for (Integer pass = 0; pass < MAX_FILTER_PASSES && !pending.isEmpty(); pass++) {
            List<Database.SaveResult> results = isInsert
                ? Database.insert(pending, false, AccessLevel.SYSTEM_MODE)
                : Database.update(pending, false, AccessLevel.SYSTEM_MODE);

            List<SObject> retry = new List<SObject>();
            for (Integer i = 0; i < results.size(); i++) {
                if (results[i].isSuccess()) {
                    continue;
                }
                List<String> offenders = new List<String>();
                for (Database.Error err : results[i].getErrors()) {
                    if (err.getStatusCode() == StatusCode.FIELD_FILTER_VALIDATION_EXCEPTION) {
                        offenders.addAll(err.getFields());
                    }
                }
                if (offenders.isEmpty()) {
                    throw new FilteredLookupException(results[i].getErrors()[0].getMessage());
                }
                for (String field : offenders) {
                    pending[i].put(field, null);
                    dropped.add(field);
                }
                retry.add(pending[i]);
            }
            pending = retry;
        }
        if (!pending.isEmpty()) {
            throw new FilteredLookupException('a value still failed its lookup filter after '
                + MAX_FILTER_PASSES + ' attempts');
        }
        return dropped;
    }

    // One pass per offending field, and a booking has only a handful of filtered lookups. The cap
    // is here so a field that cannot be blanked ends as an error rather than a loop.
    private static final Integer MAX_FILTER_PASSES = 6;

    public class FilteredLookupException extends Exception {}

    private static List<String> writableFields(String typeName) {
        List<String> writable = new List<String>();
        for (Schema.SObjectField f : fieldsOf(typeName).values()) {
            Schema.DescribeFieldResult d = f.getDescribe();
            if (copyable(d)) {
                writable.add(d.getName());
            }
        }
        return writable;
    }

    private static Map<String, Schema.SObjectField> fieldsOf(String typeName) {
        Schema.SObjectType t = Schema.getGlobalDescribe().get(typeName);
        return t == null ? new Map<String, Schema.SObjectField>() : t.getDescribe().fields.getMap();
    }
}