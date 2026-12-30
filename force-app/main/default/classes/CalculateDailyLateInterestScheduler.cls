public without sharing class CalculateDailyLateInterestScheduler implements Schedulable {

    public void execute(SchedulableContext sc) {
        Database.executeBatch(new CalculateDailyLateInterestBatch(),CalculateDailyLateInterestBatch.BATCH_SIZE);
    }
}