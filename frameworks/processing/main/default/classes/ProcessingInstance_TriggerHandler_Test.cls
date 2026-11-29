/**
 * @Description : Test class for ProcessingInstance_TriggerHandler (test handlers: Processing_Queue_Test)
 * @Version : 2.0.0
 */
@IsTest
private class ProcessingInstance_TriggerHandler_Test {
    @IsTest
    static void testBulkLaunch() {
        System.runAs(Processing_Queue_Test.runtimeUser()) {
            Processing_Queue_Test.define('SuccessA', 'Processing_Queue_Test.SuccessHandler', true, null, true, null);
            Processing_Queue_Test.define('SuccessB', 'Processing_Queue_Test.SuccessHandler', true, null, true, null);
            List<ProcessingInstance__c> instances = new List<ProcessingInstance__c>();
            for (Integer i = 0; i < 200; i++) instances.add(Processing_Queue_Test.newInstance(Math.mod(i, 2) == 0 ? 'SuccessA' : 'SuccessB'));

            Test.startTest();
            insert instances;
            Assert.areEqual(1, Processing_Queue_Test.enrichCalls, 'One bulk enrichment per handler class');
            Assert.areEqual(1, [SELECT COUNT() FROM ProcessingInstance__c WHERE Status__c = :Processing_Queue.STATUS_RUNNING], 'First link enqueued');
            Assert.areEqual(199, [SELECT COUNT() FROM ProcessingInstance__c WHERE Status__c = :Processing_Queue.STATUS_QUEUED], 'Others wait in the chain');
            Test.stopTest();

            Assert.areEqual(1, [SELECT COUNT() FROM ProcessingInstance__c WHERE Status__c = :Processing_Queue.STATUS_RESOLVED], 'First link processed (tests do not chain)');
        }
    }

    @IsTest
    static void testImpossibleCases() {
        System.runAs(Processing_Queue_Test.runtimeUser()) {
            Processing_Queue_Test.define('Inactive', 'Processing_Queue_Test.SuccessHandler', false, null, true, null);
            Processing_Queue_Test.define('NoClass', 'DoesNotExist_Handler', true, null, true, null);
            Processing_Queue_Test.define('NotAHandler', 'ProcessingContext', true, null, true, null);
            Processing_Queue_Test.define('Success', 'Processing_Queue_Test.SuccessHandler', true, null, true, null);
            Processing_Queue_Test.define('NotEligible', 'Processing_Queue_Test.ImpossibleHandler', true, null, true, null);
            Processing_Queue_Test.define('EnrichError', 'Processing_Queue_Test.EnrichErrorHandler', true, null, true, null);
            ProcessingInstance__c badJson = Processing_Queue_Test.newInstance('Success');
            badJson.Parameters__c = '{not json';
            List<ProcessingInstance__c> instances = new List<ProcessingInstance__c>{
                Processing_Queue_Test.newInstance('Unknown'),
                Processing_Queue_Test.newInstance('Inactive'),
                Processing_Queue_Test.newInstance('NoClass'),
                Processing_Queue_Test.newInstance('NotAHandler'),
                badJson,
                Processing_Queue_Test.newInstance('NotEligible'),
                Processing_Queue_Test.newInstance('EnrichError')
            };

            Test.startTest();
            insert instances;
            Test.stopTest();

            for (ProcessingInstance__c result : [SELECT Definition__c, Status__c, Message__c FROM ProcessingInstance__c WHERE Id IN :instances]) {
                Assert.areEqual(Processing_Queue.STATUS_IMPOSSIBLE, result.Status__c, result.Definition__c + ' should be Impossible');
                Assert.isTrue(String.isNotBlank(result.Message__c), result.Definition__c + ' should explain why');
            }
        }
    }

    @IsTest
    static void testBlockedAndInvalidStatus() {
        System.runAs(Processing_Queue_Test.runtimeUser()) {
            Processing_Queue_Test.define('Blocked', 'Processing_Queue_Test.BlockHandler', true, null, true, null);
            ProcessingInstance__c running = Processing_Queue_Test.newInstance('Blocked');
            running.Status__c = Processing_Queue.STATUS_RUNNING;

            List<Database.SaveResult> results = Database.insert(
                new List<ProcessingInstance__c>{ Processing_Queue_Test.newInstance('Blocked'), running }, false
            );

            Assert.isFalse(results[0].isSuccess(), 'Blocked by the handler');
            Assert.areEqual('Blocked by handler', results[0].getErrors()[0].getMessage(), 'Handler message displayed');
            Assert.isFalse(results[1].isSuccess(), 'Only Initialized instances can be created');
            Assert.areEqual(System.Label.Processing_InvalidInitialStatus, results[1].getErrors()[0].getMessage(), 'Explicit message');
        }
    }

    @IsTest
    static void testRetryRules() {
        System.runAs(Processing_Queue_Test.runtimeUser()) {
            ProcessingInstance__c instance = Processing_Queue_Test.newInstance('Later');
            insert instance;
            Assert.areEqual(Processing_Queue.STATUS_IMPOSSIBLE, [SELECT Status__c FROM ProcessingInstance__c WHERE Id = :instance.Id].Status__c, 'Not defined yet');

            // Maximum attempts reached: retry refused
            Processing_Queue_Test.define('Later', 'Processing_Queue_Test.SuccessHandler', true, 2, true, null);
            update new ProcessingInstance__c(Id = instance.Id, AttemptCount__c = 2);
            Database.SaveResult refused = Database.update(new ProcessingInstance__c(Id = instance.Id, Retry__c = true), false);
            Assert.isFalse(refused.isSuccess(), 'Retry refused beyond MaxAttempts');

            // Under the maximum: retry launched. startTest/stopTest so that the job runs inside System.runAs
            // (a job left in the queue runs at the end of the test method, without Processing_Runtime)
            update new ProcessingInstance__c(Id = instance.Id, AttemptCount__c = 1);
            Test.startTest();
            update new ProcessingInstance__c(Id = instance.Id, Retry__c = true);
            ProcessingInstance__c retried = [SELECT Status__c, Retry__c FROM ProcessingInstance__c WHERE Id = :instance.Id];
            Assert.areEqual(Processing_Queue.STATUS_RUNNING, retried.Status__c, 'Retry launched');
            Assert.isFalse(retried.Retry__c, 'Retry is unchecked by the framework');

            // Retry while Running: validation rule, unless bypassed
            Database.SaveResult whileRunning = Database.update(new ProcessingInstance__c(Id = instance.Id, Retry__c = true), false);
            Assert.areEqual(FeatureManagement.checkPermission('BypassValidationRules'), whileRunning.isSuccess(), 'PINS001_RetryWhileRunning');
            Test.stopTest();

            Assert.areEqual(Processing_Queue.STATUS_RESOLVED, [SELECT Status__c FROM ProcessingInstance__c WHERE Id = :instance.Id].Status__c, 'Retried processing resolved');
        }
    }

    @IsTest
    static void testAsyncQuotaExceeded() {
        System.runAs(Processing_Queue_Test.runtimeUser()) {
            // 0 % of the daily limit: any launch exceeds the threshold
            Processing_Queue_Test.define('NoQuota', 'Processing_Queue_Test.SuccessHandler', true, null, true, 0);
            ProcessingInstance__c instance = Processing_Queue_Test.newInstance('NoQuota');

            insert instance;

            ProcessingInstance__c result = [SELECT Status__c, Message__c FROM ProcessingInstance__c WHERE Id = :instance.Id];
            Assert.areEqual(Processing_Queue.STATUS_FAILED, result.Status__c, 'Failed (retryable) instead of staying Running');
            Assert.isTrue(String.isNotBlank(result.Message__c), 'Quota message');
        }
    }
}
