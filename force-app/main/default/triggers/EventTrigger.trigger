trigger EventTrigger on Lead_Duplicate_Event__e (after insert) {
    EventTriggerController.handleDuplicateEvents(Trigger.new);
}