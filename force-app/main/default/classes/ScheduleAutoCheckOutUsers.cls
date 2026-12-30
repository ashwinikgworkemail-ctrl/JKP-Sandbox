global class ScheduleAutoCheckOutUsers implements Schedulable {
    global void execute(SchedulableContext sc) {
        Database.executeBatch(new BatchToAutoCheckOutUsers(), 200);
    }
}