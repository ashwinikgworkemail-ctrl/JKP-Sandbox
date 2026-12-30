/**
 * What the Next Action button on a Task opens.
 *
 * A Task points at a Task Master, and the Task Master names the screen. The two are read
 * DIFFERENTLY on purpose:
 *
 *   the Task        as the running user - somebody who cannot see a task has no business
 *                   opening its action, and that is a record-level question
 *   the Task Master in system mode - it is CONFIGURATION, not data. Which screen a task opens has
 *                   nothing to do with whether its owner may read an admin object.
 *
 * Reading the Task Master as the user is what broke Legal: the profile JKP - QA and QC has no
 * access to Task_Master__c, so Husni pressing Next Action on a perfectly well tagged "Confirm
 * Addendum" task was told "Unable to find an active Task Master for this Task". The same wall
 * stood in front of Compliance, Legal Head, Sales, CP and Marketing, and would have stood in front
 * of every profile added later.
 */
public with sharing class DynamicTaskHelper {

    /**
     * The task and its action, or null when there is nothing to open. Null is the honest answer
     * for all three cases the caller treats alike - no such task, no Task Master on it, or a Task
     * Master that has been switched off - and the caller says so in words.
     */
    @AuraEnabled
    public static Task getCurrentTaskRecord(String recordId) {
        if (String.isBlank(recordId)) {
            return null;
        }
        try {
            // 1. Can this person see the task at all? Their sharing, their access.
            List<Task> visible = [
                SELECT Id FROM Task WHERE Id = :recordId WITH USER_MODE LIMIT 1
            ];
            if (visible.isEmpty()) {
                return null;
            }
            // 2. What does it open? Configuration, so the user's access to it is not the question.
            List<Task> tagged = [
                SELECT Id, Subject, Description, Status, WhoId, WhatId, ActivityDate, Task_Master__c,
                       Task_Master__r.Name, Task_Master__r.Object_Type__c,
                       Task_Master__r.Task_Subject__c, Task_Master__r.Action_Type__c,
                       Task_Master__r.Action_URL__c, Task_Master__r.IsActive__c
                FROM Task
                WHERE Id = :recordId AND Task_Master__r.IsActive__c = true
                WITH SYSTEM_MODE
                LIMIT 1
            ];
            return tagged.isEmpty() ? null : tagged[0];
        } catch (Exception couldNotRead) {
            System.debug(LoggingLevel.ERROR,
                'Next Action could not be worked out for task ' + recordId + ': '
                    + couldNotRead.getMessage());
            return null;
        }
    }
}