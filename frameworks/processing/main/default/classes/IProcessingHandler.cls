/**
 * @Description : Contract of a monitored processing launched from a ProcessingInstance__c record.
 *                The framework calls, in this order: parse (per record) -> enrich (in bulk, per handler)
 *                -> checkEligibility (per record) in the before trigger, then getContext + execute in Processing_Queue.
 * @Version : 2.0.0
 * @Commentary : Extend AProcessingHandler rather than implementing this interface directly.
 *               v2.0.0: getQueueable() replaced by execute(): handlers no longer write their own Queueable.
 */
public interface IProcessingHandler {
    /**
     * @Description : Build a simple context from the instance (parameters only, no query)
     * @Param instance (ProcessingInstance__c) : processing instance
     * @return ProcessingContext : simple context
     */
    ProcessingContext parse(ProcessingInstance__c instance);

    /**
     * @Description : Enrich contexts with the records needed to check eligibility. Called once per handler
     *                with all its contexts of the transaction: query in bulk, never in a loop.
     * @Param contexts (List<ProcessingContext>) : simple contexts
     */
    void enrich(List<ProcessingContext> contexts);

    /**
     * @Description : Decide whether the processing can be launched
     * @Param context (ProcessingContext) : enriched context
     * @return ProcessingEligibility : ok, impossible (record kept, status Impossible) or block (DML error)
     */
    ProcessingEligibility checkEligibility(ProcessingContext context);

    /**
     * @Description : Build the enriched context used by execute(), inside the Queueable
     * @Param instance (ProcessingInstance__c) : processing instance
     * @return ProcessingContext : enriched context
     */
    ProcessingContext getContext(ProcessingInstance__c instance);

    /**
     * @Description : Run the processing. Throw an exception to classify the instance as Failed (retryable).
     *                Callouts are allowed, but must happen before any DML of the handler.
     * @Param context (ProcessingContext) : enriched context
     */
    void execute(ProcessingContext context);
}
