/**
 * @Description : Trigger handler of ProcessingInstance__c: classifies the instances to launch (before)
 *                and starts the processing chain (after)
 * @Version : 2.0.0
 */
public with sharing class ProcessingInstance_TriggerHandler extends TriggerHandler {
    private static final Decimal DEFAULT_ASYNC_QUOTA_PERCENT = 90;

    public override void beforeInsert() {
        List<ProcessingInstance__c> instancesToPrepare = new List<ProcessingInstance__c>();
        for (ProcessingInstance__c instance : (List<ProcessingInstance__c>) Trigger.new) {
            if (instance.Status__c == null) instance.Status__c = Processing_Queue.STATUS_INITIALIZED;
            // Any other status would bypass the eligibility checks
            if (instance.Status__c != Processing_Queue.STATUS_INITIALIZED) {
                instance.addError(System.Label.Processing_InvalidInitialStatus);
            } else {
                instancesToPrepare.add(instance);
            }
        }
        prepare(instancesToPrepare);
    }

    public override void beforeUpdate() {
        Map<Id, ProcessingInstance__c> oldById = (Map<Id, ProcessingInstance__c>) Trigger.oldMap;
        List<ProcessingInstance__c> instancesToPrepare = new List<ProcessingInstance__c>();
        for (ProcessingInstance__c instance : (List<ProcessingInstance__c>) Trigger.new) {
            ProcessingInstance__c old = oldById.get(instance.Id);
            // A retry of a Queued or Running instance is left to the validation rule PINS001_RetryWhileRunning
            if (instance.Retry__c && !old.Retry__c
                && old.Status__c != Processing_Queue.STATUS_QUEUED && old.Status__c != Processing_Queue.STATUS_RUNNING) {
                instancesToPrepare.add(instance);
            }
        }
        prepare(instancesToPrepare);
    }

    public override void afterInsert() {
        launch((List<ProcessingInstance__c>) Trigger.new, null);
    }

    public override void afterUpdate() {
        launch((List<ProcessingInstance__c>) Trigger.new, (Map<Id, ProcessingInstance__c>) Trigger.oldMap);
    }

    /**
     * @Description : Check definition, handler, parameters and eligibility, then classify each instance as
     *                Queued, Impossible, or reject its DML. Handlers enrich their contexts in bulk.
     * @Param instances (List<ProcessingInstance__c>) : instances created or retried (Trigger.new)
     */
    private void prepare(List<ProcessingInstance__c> instances) {
        if (instances.isEmpty()) return;
        Map<String, IProcessingHandler> handlerByClassName = new Map<String, IProcessingHandler>();
        Map<String, List<ProcessingContext>> contextsByClassName = new Map<String, List<ProcessingContext>>();

        // 1. Definition, attempts, handler and parameters
        for (ProcessingInstance__c instance : instances) {
            instance.Retry__c = false;
            instance.Message__c = null;
            ProcessingDefinition__mdt definition = Processing_Queue.getDefinition(instance.Definition__c);
            if (definition == null) {
                classifyImpossible(instance, String.format(System.Label.Processing_UnknownDefinition, new List<Object>{ instance.Definition__c }));
                continue;
            }
            if (!definition.IsActive__c) {
                classifyImpossible(instance, String.format(System.Label.Processing_InactiveDefinition, new List<Object>{ instance.Definition__c }));
                continue;
            }
            if (definition.MaxAttempts__c != null && instance.AttemptCount__c != null && instance.AttemptCount__c >= definition.MaxAttempts__c) {
                instance.addError(String.format(System.Label.Processing_MaxAttemptsReached, new List<Object>{ definition.MaxAttempts__c }));
                continue;
            }

            String className = definition.HandlerClass__c;
            if (!handlerByClassName.containsKey(className)) handlerByClassName.put(className, Processing_Queue.newHandler(className));
            IProcessingHandler handler = handlerByClassName.get(className);
            if (handler == null) {
                classifyImpossible(instance, String.format(System.Label.Processing_InvalidHandler, new List<Object>{ className }));
                continue;
            }

            ProcessingContext context;
            try {
                context = handler.parse(instance);
            } catch (Exception e) {
                classifyImpossible(instance, String.format(System.Label.Processing_InvalidParameters, new List<Object>{ e.getMessage() }));
                continue;
            }
            if (!contextsByClassName.containsKey(className)) contextsByClassName.put(className, new List<ProcessingContext>());
            contextsByClassName.get(className).add(context);
        }

        // 2. Bulk enrichment (one call per handler), then eligibility
        for (String className : contextsByClassName.keySet()) {
            IProcessingHandler handler = handlerByClassName.get(className);
            List<ProcessingContext> contexts = contextsByClassName.get(className);
            try {
                handler.enrich(contexts);
            } catch (Exception e) {
                for (ProcessingContext context : contexts) {
                    classifyImpossible(context.instance, String.format(System.Label.Processing_InvalidParameters, new List<Object>{ e.getMessage() }));
                }
                continue;
            }

            for (ProcessingContext context : contexts) {
                ProcessingEligibility eligibility = handler.checkEligibility(context);
                if (eligibility.isEligible) {
                    context.instance.Status__c = Processing_Queue.STATUS_QUEUED;
                } else if (eligibility.blockUi) {
                    context.instance.addError(eligibility.message);
                } else {
                    classifyImpossible(context.instance, eligibility.message);
                }
            }
        }
    }

    /**
     * @Description : Start one Processing_Queue chain for the instances that became Queued, unless the daily
     *                asynchronous Apex limit is about to be reached (instances then Failed, retryable later)
     * @Param instances (List<ProcessingInstance__c>) : Trigger.new
     * @Param oldById (Map<Id, ProcessingInstance__c>) : Trigger.oldMap (null on insert)
     */
    private void launch(List<ProcessingInstance__c> instances, Map<Id, ProcessingInstance__c> oldById) {
        List<Id> instanceIds = new List<Id>();
        List<ProcessingInstance__c> instancesToUpdate = new List<ProcessingInstance__c>();
        System.OrgLimit asyncLimit = OrgLimits.getMap().get('DailyAsyncApexExecutions');
        Integer planned = asyncLimit.getValue();

        for (ProcessingInstance__c instance : instances) {
            if (instance.Status__c != Processing_Queue.STATUS_QUEUED
                || (oldById != null && oldById.get(instance.Id).Status__c == Processing_Queue.STATUS_QUEUED)) continue;

            ProcessingDefinition__mdt definition = Processing_Queue.getDefinition(instance.Definition__c);
            Decimal quotaPercent = definition?.AsyncQuotaPercent__c == null ? DEFAULT_ASYNC_QUOTA_PERCENT : definition.AsyncQuotaPercent__c;
            planned++;
            if (planned > asyncLimit.getLimit() * quotaPercent / 100) {
                instancesToUpdate.add(new ProcessingInstance__c(
                    Id = instance.Id,
                    Status__c = Processing_Queue.STATUS_FAILED,
                    Message__c = String.format(System.Label.Processing_AsyncQuotaExceeded, new List<Object>{ quotaPercent })
                ));
                planned--;
            } else {
                instanceIds.add(instance.Id);
            }
        }

        if (!instanceIds.isEmpty()) {
            Id jobId = System.enqueueJob(new Processing_Queue(instanceIds, Logger.getTransactionId()));
            instancesToUpdate.add(new ProcessingInstance__c(Id = instanceIds[0], Status__c = Processing_Queue.STATUS_RUNNING, AsyncJobId__c = jobId));
            Logger.info('Processing chain launched for ' + instanceIds.size() + ' instance(s)').setRecord(instanceIds[0]);
        }
        if (instancesToUpdate.isEmpty()) return;

        // Re-enters this handler: no retry and no new Queued status, so nothing is prepared nor launched again.
        // SYSTEM_MODE (Q37): the launch must not depend on the permissions of the user who created the instances.
        update as system instancesToUpdate;
        Logger.saveLog();
    }

    private void classifyImpossible(ProcessingInstance__c instance, String message) {
        instance.Status__c = Processing_Queue.STATUS_IMPOSSIBLE;
        instance.Message__c = message;
    }
}
