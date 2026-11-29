/**
 * @Description : Test class for Processing_Queue (also provides the test handlers used by the processing framework tests)
 * @Version : 2.0.0
 */
@IsTest
public with sharing class Processing_Queue_Test {
    public static Integer enrichCalls = 0;

    /**
     * @Description : Register an in-memory definition (custom metadata records cannot be inserted in tests)
     */
    public static void define(String name, String handlerClass, Boolean isActive, Integer maxAttempts, Boolean keepSucceeded, Integer quotaPercent) {
        Processing_Queue.definitionByName.put(name, (ProcessingDefinition__mdt) JSON.deserialize(JSON.serialize(new Map<String, Object>{
            'DeveloperName' => name,
            'HandlerClass__c' => handlerClass,
            'IsActive__c' => isActive,
            'MaxAttempts__c' => maxAttempts,
            'KeepSucceeded__c' => keepSucceeded,
            'AsyncQuotaPercent__c' => quotaPercent
        }), ProcessingDefinition__mdt.class));
    }

    /**
     * @Description : Running user granted Processing_Runtime, so the tests do not depend on the permissions of the
     *                deploying user (without field access, DML on ProcessingInstance__c fails: "fields being inaccessible").
     *                Use it as System.runAs(runtimeUser()) { ... }: runAs also avoids a mixed DML with the assignment.
     * @Return (User) : The running user, with Processing_Runtime assigned
     */
    public static User runtimeUser() {
        Id userId = UserInfo.getUserId();
        PermissionSet runtime = [SELECT Id FROM PermissionSet WHERE Name = 'Processing_Runtime' LIMIT 1];
        if ([SELECT COUNT() FROM PermissionSetAssignment WHERE AssigneeId = :userId AND PermissionSetId = :runtime.Id] == 0) {
            insert new PermissionSetAssignment(AssigneeId = userId, PermissionSetId = runtime.Id);
        }
        return new User(Id = userId);
    }

    /**
     * @Description : New user without any access to ProcessingInstance__c (Minimum Access profile, no permission set),
     *                to check that the framework does not depend on the permissions of the user who launches it (Q37)
     * @Return (User) : The inserted user
     */
    public static User noAccessUser() {
        Profile minimumAccess = [SELECT Id FROM Profile WHERE Name = 'Minimum Access - Salesforce' LIMIT 1];
        User noAccess = new User(
            ProfileId = minimumAccess.Id,
            LastName = 'Processing No Access',
            Alias = 'pnoacc',
            Email = 'processing.noaccess@example.com',
            Username = 'processing.noaccess.' + System.currentTimeMillis() + '@example.com',
            EmailEncodingKey = 'UTF-8',
            LanguageLocaleKey = 'en_US',
            LocaleSidKey = 'en_US',
            TimeZoneSidKey = 'Europe/Paris'
        );
        insert noAccess;
        return noAccess;
    }

    public static ProcessingInstance__c newInstance(String definition) {
        return new ProcessingInstance__c(Definition__c = definition, Parameters__c = '{"key":"value"}', Details__c = 'Test');
    }

    private static ProcessingInstance__c read(Id instanceId) {
        return [SELECT Status__c, Message__c, AttemptCount__c, StartedAt__c, EndedAt__c, Retry__c FROM ProcessingInstance__c WHERE Id = :instanceId LIMIT 1];
    }

    @IsTest
    static void testResolvedAndKept() {
        System.runAs(runtimeUser()) {
            define('Success', 'Processing_Queue_Test.SuccessHandler', true, null, true, null);
            ProcessingInstance__c instance = newInstance('Success');

            Test.startTest();
            insert instance;
            Test.stopTest();

            ProcessingInstance__c result = read(instance.Id);
            Assert.areEqual(Processing_Queue.STATUS_RESOLVED, result.Status__c, 'The handler succeeded');
            Assert.areEqual(1, result.AttemptCount__c, 'First attempt');
            Assert.isNotNull(result.StartedAt__c, 'Start time recorded');
            Assert.isNotNull(result.EndedAt__c, 'End time recorded');
            Assert.isNull(result.Message__c, 'No message on success');
        }
    }

    @IsTest
    static void testResolvedAndDeleted() {
        System.runAs(runtimeUser()) {
            define('Success', 'Processing_Queue_Test.SuccessHandler', true, null, false, null);
            ProcessingInstance__c instance = newInstance('Success');

            Test.startTest();
            insert instance;
            Test.stopTest();

            Assert.areEqual(0, [SELECT COUNT() FROM ProcessingInstance__c WHERE Id = :instance.Id], 'KeepSucceeded unchecked: deleted after success');
        }
    }

    @IsTest
    static void testFailed() {
        // The retry is tested in ProcessingInstance_TriggerHandler_Test.testRetryRules: a job enqueued after
        // Test.stopTest() runs at the end of the test method, outside System.runAs, without Processing_Runtime
        System.runAs(runtimeUser()) {
            define('Failure', 'Processing_Queue_Test.FailureHandler', true, 3, true, null);
            ProcessingInstance__c instance = newInstance('Failure');

            Test.startTest();
            insert instance;
            Test.stopTest();

            ProcessingInstance__c result = read(instance.Id);
            Assert.areEqual(Processing_Queue.STATUS_FAILED, result.Status__c, 'The handler threw an exception');
            Assert.isTrue(result.Message__c.contains('Expected failure'), 'Exception message recorded');
            Assert.areEqual(1, result.AttemptCount__c, 'First attempt counted');
        }
    }

    @IsTest
    static void testDefinitionDeactivatedAfterLaunch() {
        System.runAs(runtimeUser()) {
            define('Success', 'Processing_Queue_Test.SuccessHandler', true, null, true, null);
            ProcessingInstance__c instance = newInstance('Success');

            Test.startTest();
            insert instance;
            // Kill switch used while the job is waiting
            define('Success', 'Processing_Queue_Test.SuccessHandler', false, null, true, null);
            Test.stopTest();

            Assert.areEqual(Processing_Queue.STATUS_IMPOSSIBLE, read(instance.Id).Status__c, 'Each link checks its definition again');
        }
    }

    @IsTest
    static void testSkippedWhenNotRunning() {
        System.runAs(runtimeUser()) {
            ProcessingInstance__c instance = newInstance('Unknown');
            insert instance;
            Assert.areEqual(Processing_Queue.STATUS_IMPOSSIBLE, read(instance.Id).Status__c, 'Unknown definition');

            Test.startTest();
            System.enqueueJob(new Processing_Queue(new List<Id>{ instance.Id }));
            Test.stopTest();

            ProcessingInstance__c result = read(instance.Id);
            Assert.areEqual(Processing_Queue.STATUS_IMPOSSIBLE, result.Status__c, 'An instance that is not Running is not processed');
            Assert.isNull(result.AttemptCount__c, 'No attempt counted');
        }
    }

    @IsTest
    static void testFinalizerUnhandledException() {
        System.runAs(runtimeUser()) {
            define('Success', 'Processing_Queue_Test.SuccessHandler', true, null, true, null);
            List<ProcessingInstance__c> instances = new List<ProcessingInstance__c>{ newInstance('Success'), newInstance('Success') };
            insert instances;

            Test.startTest();
            new Processing_Queue(new List<Id>{ instances[0].Id, instances[1].Id })
                .execute(new FakeFinalizerContext(ParentJobResult.UNHANDLED_EXCEPTION, new DmlException('Limit reached')));
            Test.stopTest();

            ProcessingInstance__c result = read(instances[0].Id);
            Assert.areEqual(Processing_Queue.STATUS_FAILED, result.Status__c, 'Unhandled exception recorded by the Finalizer');
            Assert.isTrue(result.Message__c.contains('Limit reached'), 'Exception message recorded');
            Assert.areEqual(1, result.AttemptCount__c, 'Attempt counted by the Finalizer');
        }
    }

    @IsTest
    static void testWithoutRuntimePermission() {
        // Q37: an instance created in system mode (e.g. by the trigger of another object) on behalf of a user
        // without Processing_Runtime is still launched, processed and recorded
        define('Success', 'Processing_Queue_Test.SuccessHandler', true, null, true, null);
        ProcessingInstance__c instance = newInstance('Success');
        System.runAs(noAccessUser()) {
            Test.startTest();
            insert as system instance;
            Test.stopTest();

            ProcessingInstance__c result = [SELECT Status__c, AttemptCount__c FROM ProcessingInstance__c WHERE Id = :instance.Id WITH SYSTEM_MODE LIMIT 1];
            Assert.areEqual(Processing_Queue.STATUS_RESOLVED, result.Status__c, 'Processed without Processing_Runtime');
            Assert.areEqual(1, result.AttemptCount__c, 'Outcome recorded without Processing_Runtime');
        }
    }

    @IsTest
    static void testFinalizerWithoutRuntimePermission() {
        // Q37: the Finalizer records an unhandled exception whatever the permissions of the launching user.
        // Impossible handler: the instance is created without enqueuing a job.
        define('Impossible', 'Processing_Queue_Test.ImpossibleHandler', true, null, true, null);
        ProcessingInstance__c instance = newInstance('Impossible');
        System.runAs(noAccessUser()) {
            insert as system instance;

            Test.startTest();
            new Processing_Queue(new List<Id>{ instance.Id })
                .execute(new FakeFinalizerContext(ParentJobResult.UNHANDLED_EXCEPTION, new DmlException('Limit reached')));
            Test.stopTest();

            ProcessingInstance__c result = [SELECT Status__c, Message__c FROM ProcessingInstance__c WHERE Id = :instance.Id WITH SYSTEM_MODE LIMIT 1];
            Assert.areEqual(Processing_Queue.STATUS_FAILED, result.Status__c, 'Failure recorded without Processing_Runtime');
            Assert.isTrue(result.Message__c.contains('Limit reached'), 'Exception message recorded');
        }
    }

    // Test handlers, referenced by name in the in-memory definitions
    public class SuccessHandler extends AProcessingHandler {
        public override void enrich(List<ProcessingContext> contexts) {
            enrichCalls++;
        }
        public override void execute(ProcessingContext context) {
            Assert.areEqual('value', context.params.get('key'), 'Parameters parsed from JSON');
        }
    }

    public class FailureHandler extends AProcessingHandler {
        public override void execute(ProcessingContext context) {
            throw new IllegalArgumentException('Expected failure');
        }
    }

    public class ImpossibleHandler extends AProcessingHandler {
        public override ProcessingEligibility checkEligibility(ProcessingContext context) {
            return ProcessingEligibility.classifyImpossible('Not eligible');
        }
        public override void execute(ProcessingContext context) {
            return;
        }
    }

    public class BlockHandler extends AProcessingHandler {
        public override ProcessingEligibility checkEligibility(ProcessingContext context) {
            return ProcessingEligibility.block('Blocked by handler');
        }
        public override void execute(ProcessingContext context) {
            return;
        }
    }

    public class EnrichErrorHandler extends AProcessingHandler {
        public override void enrich(List<ProcessingContext> contexts) {
            throw new IllegalArgumentException('Enrichment failed');
        }
        public override void execute(ProcessingContext context) {
            return;
        }
    }

    private class FakeFinalizerContext implements FinalizerContext {
        private ParentJobResult result;
        private Exception error;

        public FakeFinalizerContext(ParentJobResult result, Exception error) {
            this.result = result;
            this.error = error;
        }
        public Id getAsyncApexJobId() {
            return null;
        }
        public Exception getException() {
            return this.error;
        }
        public String getRequestId() {
            return null;
        }
        public ParentJobResult getResult() {
            return this.result;
        }
    }
}
