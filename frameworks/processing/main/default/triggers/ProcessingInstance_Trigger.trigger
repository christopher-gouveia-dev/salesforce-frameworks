trigger ProcessingInstance_Trigger on ProcessingInstance__c (before insert, before update, after insert, after update) {
    new ProcessingInstance_TriggerHandler().run();
}
