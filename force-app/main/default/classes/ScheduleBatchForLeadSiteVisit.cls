global class ScheduleBatchForLeadSiteVisit implements Schedulable {

    global void execute(SchedulableContext sc) {
        BatchForLeadSiteVisit batch = new BatchForLeadSiteVisit();
        Database.executeBatch(batch, 200);
    }
}