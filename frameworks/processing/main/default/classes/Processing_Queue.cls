/**
 * @Description : Generic Queueable of the processing framework. Each link runs one ProcessingInstance__c
 *                (the first id of the list) with its handler, then its Finalizer records the outcome of an
 *                unhandled exception and enqueues the next link with the remaining ids.
 * @Version : 2.0.0
 * @Commentary : The instance is set to Running when its job is enqueued (trigger or previous link), not when
 *               the job starts: a DML before handler.execute() would forbid its callouts. StartedAt__c holds
 *               the real start time. Logs are saved once per link, after the callouts, for the same reason.
 *               Explicit SYSTEM_MODE on ProcessingInstance__c (Q37): the outcome must be recorded whatever the
 *               permissions of the user who launched the processing (API 68.0 applies the user's access otherwise).
 *               The handlers keep their own access mode.
 */
public with sharing class Processing_Queue implements Queueable, Database.AllowsCallouts, Finalizer {
    public static final String STATUS_INITIALIZED = 'Initialized';
    public static final String STATUS_QUEUED = 'Queued';
    public static final String STATUS_RUNNING = 'Running';
    public static final String STATUS_FAILED = 'Failed';
    public static final String STATUS_RESOLVED = 'Resolved';
    public static final String STATUS_IMPOSSIBLE = 'Impossible';
    private static final Integer MESSAGE_MAX_LENGTH = 32768;

    // Cache of definitions by DeveloperName; tests put in-memory definitions here (custom metadata cannot be inserted)
    @TestVisible
    private static Map<String, ProcessingDefinition__mdt> definitionByName = new Map<String, ProcessingDefinition__mdt>();

    // First id = instance processed by this link; the others are chained by the Finalizer
    private List<Id> instanceIds;
    private String parentTransactionId;
    private String transactionId;

    public Processing_Queue(List<Id> instanceIds) {
        this(instanceIds, null);
    }

    public Processing_Queue(List<Id> instanceIds, String parentTransactionId) {
        this.instanceIds = instanceIds;
        this.parentTransactionId = parentTransactionId;
    }

    /**
     * @Description : Run the first instance of the list with the handler of its own definition
     * @Param queueableContext (QueueableContext) : context of the job
     */
    public void execute(QueueableContext queueableContext) {
        // Link all the logs of the chain to the transaction that launched it
        if (String.isNotBlank(this.parentTransactionId)) Logger.setParentLogTransactionId(this.parentTransactionId);
        this.transactionId = Logger.getTransactionId();
        System.attachFinalizer(this);

        Id instanceId = this.instanceIds[0];
        List<ProcessingInstance__c> instances = [
            SELECT Id, Name, Definition__c, Parameters__c, Details__c, AttemptCount__c, CorrelationKey__c, IsDemo__c, Status__c
            FROM ProcessingInstance__c
            WHERE Id = :instanceId AND Status__c = :STATUS_RUNNING
            WITH SYSTEM_MODE
            LIMIT 1
        ];
        if (instances.isEmpty()) {
            // Deleted or changed since it was enqueued: skip it, the Finalizer goes on with the chain
            Logger.warn('Processing instance ' + instanceId + ' is no longer Running: skipped').setRecord(instanceId);
            Logger.saveLog();
            return;
        }

        ProcessingInstance__c instance = instances[0];
        Logger.setScenario(instance.Definition__c);
        ProcessingDefinition__mdt definition = getDefinition(instance.Definition__c);
        Datetime startedAt = Datetime.now();
        String status;
        String message;

        // Definition and handler are checked again: they may have changed since the launch
        IProcessingHandler handler = definition == null || !definition.IsActive__c ? null : newHandler(definition.HandlerClass__c);
        if (handler == null) {
            status = STATUS_IMPOSSIBLE;
            message = definition == null
                ? String.format(System.Label.Processing_UnknownDefinition, new List<Object>{ instance.Definition__c })
                : (!definition.IsActive__c
                    ? String.format(System.Label.Processing_InactiveDefinition, new List<Object>{ instance.Definition__c })
                    : String.format(System.Label.Processing_InvalidHandler, new List<Object>{ definition.HandlerClass__c }));
            Logger.warn(message).setRecord(instance.Id);
        } else {
            try {
                handler.execute(handler.getContext(instance));
                status = STATUS_RESOLVED;
                Logger.info('Instance resolved').setRecord(instance.Id);
            } catch (Exception e) {
                status = STATUS_FAILED;
                message = e.getTypeName() + ': ' + e.getMessage();
                Logger.error('Instance failed: ' + message).setRecord(instance.Id).setExceptionDetails(e);
            }
        }

        if (status == STATUS_RESOLVED && !definition.KeepSucceeded__c) {
            delete as system instance;
        } else {
            update as system new ProcessingInstance__c(
                Id = instance.Id,
                Status__c = status,
                Message__c = message?.left(MESSAGE_MAX_LENGTH),
                Retry__c = false,
                AttemptCount__c = (instance.AttemptCount__c == null ? 0 : instance.AttemptCount__c) + 1,
                StartedAt__c = startedAt,
                EndedAt__c = Datetime.now(),
                AsyncJobId__c = queueableContext?.getJobId()
            );
        }
        Logger.saveLog();
    }

    /**
     * @Description : Record an unhandled exception (limits, uncatchable errors) then chain the next instance
     * @Param finalizerContext (FinalizerContext) : outcome of the Queueable
     */
    public void execute(FinalizerContext finalizerContext) {
        if (String.isNotBlank(this.transactionId)) Logger.setParentLogTransactionId(this.transactionId);
        List<ProcessingInstance__c> instancesToUpdate = new List<ProcessingInstance__c>();
        Id instanceId = this.instanceIds[0];

        // The DML of the Queueable was rolled back: classify the instance as Failed here
        if (finalizerContext.getResult() == ParentJobResult.UNHANDLED_EXCEPTION) {
            Exception e = finalizerContext.getException();
            String message = String.format(System.Label.Processing_UnhandledException, new List<Object>{ e?.getMessage() });
            for (ProcessingInstance__c instance : [SELECT Id, AttemptCount__c FROM ProcessingInstance__c WHERE Id = :instanceId WITH SYSTEM_MODE LIMIT 1]) {
                instancesToUpdate.add(new ProcessingInstance__c(
                    Id = instance.Id,
                    Status__c = STATUS_FAILED,
                    Message__c = message.left(MESSAGE_MAX_LENGTH),
                    Retry__c = false,
                    AttemptCount__c = (instance.AttemptCount__c == null ? 0 : instance.AttemptCount__c) + 1,
                    EndedAt__c = Datetime.now()
                ));
            }
            Logger.error(message).setRecord(instanceId).setExceptionDetails(e);
        }

        List<Id> remainingIds = new List<Id>(this.instanceIds);
        remainingIds.remove(0);
        if (!remainingIds.isEmpty()) {
            try {
                // Tests cannot chain Queueables: the chain stops after the first link
                if (!Test.isRunningTest()) {
                    Id jobId = System.enqueueJob(new Processing_Queue(remainingIds, this.transactionId));
                    instancesToUpdate.add(new ProcessingInstance__c(Id = remainingIds[0], Status__c = STATUS_RUNNING, AsyncJobId__c = jobId));
                }
            } catch (Exception e) {
                String message = String.format(System.Label.Processing_ChainLaunchFailed, new List<Object>{ e.getMessage() });
                Logger.error(message).setRecord(remainingIds[0]).setExceptionDetails(e);
                for (Id remainingId : remainingIds) {
                    instancesToUpdate.add(new ProcessingInstance__c(Id = remainingId, Status__c = STATUS_IMPOSSIBLE, Message__c = message, Retry__c = false));
                }
            }
        }

        if (!instancesToUpdate.isEmpty()) update as system instancesToUpdate;
        Logger.saveLog();
    }

    /**
     * @Description : Definition of a processing, cached for the transaction (used by the trigger handler and the Queueable)
     * @Param developerName (String) : ProcessingInstance__c.Definition__c
     * @return ProcessingDefinition__mdt : the definition, or null if unknown
     */
    public static ProcessingDefinition__mdt getDefinition(String developerName) {
        if (String.isBlank(developerName)) return null;
        if (!definitionByName.containsKey(developerName)) {
            definitionByName.put(developerName, ProcessingDefinition__mdt.getInstance(developerName));
        }
        return definitionByName.get(developerName);
    }

    /**
     * @Description : Instantiate a handler by class name (used by the trigger handler and the Queueable)
     * @Param className (String) : ProcessingDefinition__mdt.HandlerClass__c
     * @return IProcessingHandler : the handler, or null if the class is missing or does not implement IProcessingHandler
     */
    public static IProcessingHandler newHandler(String className) {
        Type handlerType = String.isBlank(className) ? null : Type.forName(className);
        if (handlerType == null) return null;
        try {
            Object handler = handlerType.newInstance();
            return handler instanceof IProcessingHandler ? (IProcessingHandler) handler : null;
        } catch (Exception e) {
            // No public no-argument constructor, abstract class...
            return null;
        }
    }
}
