/**
 * The tasks on a record that belong to the person looking at it.
 *
 * The standard Activity Timeline shows every task on a record to anyone who can open the record,
 * which is why a QC engineer sees work that belongs to Customer Service and the other way round.
 * Activity sharing being Private does not change that: it governs an activity's own sharing, not
 * what appears on a related record's timeline.
 *
 * This runs as the user on purpose - `with sharing`, no elevation - so it can only ever return
 * what that person is already allowed to see, and it filters to what they actually own.
 */
public with sharing class MyQcTasksController {

    public class TaskView {
        @AuraEnabled public Id taskId;
        @AuraEnabled public String subject;
        @AuraEnabled public String status;
        @AuraEnabled public Date dueDate;
        @AuraEnabled public String dueLabel;
        @AuraEnabled public Boolean isOverdue;
        @AuraEnabled public Boolean isClosed;
        /** True when a Task Master is tagged, so Next Action has a screen to open. */
        @AuraEnabled public Boolean hasNextAction;
    }

    @AuraEnabled(cacheable=true)
    public static List<TaskView> getMyTasks(Id recordId) {
        List<TaskView> views = new List<TaskView>();
        if (recordId == null) {
            return views;
        }

        Id me = UserInfo.getUserId();

        for (Task t : [
            SELECT Id, Subject, Status, ActivityDate, IsClosed, Task_Master__c
            FROM Task
            WHERE WhatId = :recordId AND OwnerId = :me
            ORDER BY IsClosed ASC, ActivityDate ASC NULLS LAST, CreatedDate DESC
            LIMIT 100
        ]) {
            TaskView view = new TaskView();
            view.taskId = t.Id;
            view.subject = t.Subject;
            view.status = t.Status;
            view.dueDate = t.ActivityDate;
            view.isClosed = t.IsClosed;
            view.hasNextAction = t.Task_Master__c != null;
            view.isOverdue = !t.IsClosed && t.ActivityDate != null && t.ActivityDate < Date.today();
            view.dueLabel = dueLabelFor(t.ActivityDate, t.IsClosed);
            views.add(view);
        }
        return views;
    }

    /** Plain words for a date, because "Due today" reads faster than a date does. */
    private static String dueLabelFor(Date due, Boolean closed) {
        if (due == null) {
            return 'No due date';
        }
        if (closed == true) {
            return 'Due ' + due.format();
        }
        Integer days = Date.today().daysBetween(due);
        if (days == 0)  { return 'Due today'; }
        if (days == 1)  { return 'Due tomorrow'; }
        if (days == -1) { return '1 day overdue'; }
        if (days < 0)   { return String.valueOf(-days) + ' days overdue'; }
        return 'Due in ' + String.valueOf(days) + ' days';
    }
}