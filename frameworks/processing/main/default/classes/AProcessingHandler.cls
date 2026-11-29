/**
 * @Description : Default implementation of IProcessingHandler: JSON parameters, no enrichment,
 *                always eligible. A concrete handler only has to implement execute().
 * @Version : 2.0.0
 */
public abstract with sharing class AProcessingHandler implements IProcessingHandler {
    /**
     * @Description : Deserialize Parameters__c (JSON object) into context.params
     * @Param instance (ProcessingInstance__c) : processing instance
     * @return ProcessingContext : simple context
     */
    public virtual ProcessingContext parse(ProcessingInstance__c instance) {
        ProcessingContext context = new ProcessingContext(instance);
        if (String.isNotBlank(instance.Parameters__c)) {
            // Throws on invalid JSON: the trigger handler classifies the instance as Impossible
            context.params = (Map<String, Object>) JSON.deserializeUntyped(instance.Parameters__c);
        }
        return context;
    }

    public virtual void enrich(List<ProcessingContext> contexts) {
        return;
    }

    public virtual ProcessingEligibility checkEligibility(ProcessingContext context) {
        return ProcessingEligibility.classifyOk();
    }

    /**
     * @Description : Same preparation as in the trigger, for a single instance
     * @Param instance (ProcessingInstance__c) : processing instance
     * @return ProcessingContext : enriched context
     */
    public virtual ProcessingContext getContext(ProcessingInstance__c instance) {
        ProcessingContext context = this.parse(instance);
        this.enrich(new List<ProcessingContext>{ context });
        return context;
    }

    public abstract void execute(ProcessingContext context);
}
