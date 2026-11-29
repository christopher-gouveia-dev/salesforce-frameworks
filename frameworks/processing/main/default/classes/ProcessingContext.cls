/**
 * @Description : Data carried from a ProcessingInstance__c to its handler: parameters, record ids and records
 * @Version : 2.0.0
 */
public with sharing class ProcessingContext {
    public ProcessingInstance__c instance;
    public Map<String, Id> ids;
    public Map<String, Object> params;
    // Object rather than SObject, to store lists and maps of records
    public Map<String, Object> records;

    public ProcessingContext(ProcessingInstance__c instance) {
        this.instance = instance;
        this.ids = new Map<String, Id>();
        this.params = new Map<String, Object>();
        this.records = new Map<String, Object>();
    }
}
