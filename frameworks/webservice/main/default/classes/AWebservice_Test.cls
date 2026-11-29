/**
 * @Description : Test class for AWebservice, ADto and AMapper
 * @Version : 2.0.0
 */
@IsTest
private class AWebservice_Test {
    @IsTest
    static void testSuccessWithNamedCredentialAndMapper() {
        HttpMock_Test mock = new HttpMock_Test().respond('/anything', 200, '{"ok":true}');
        Test.setMock(HttpCalloutMock.class, mock);
        TestWs ws = new TestWs(new TestMapper(true, true), 'POST', true);
        ws.withNamedCredential('TestNC', '/anything');
        ws.withHeader('Content-Type', 'application/json');
        ws.withHeader('X-Api-Key', 'secret');

        Test.startTest();
        Boolean result = ws.run();
        Test.stopTest();

        Assert.isTrue(result, 'Response managed');
        Assert.areEqual(AWebservice.ServiceStatus.SUCCESS_RESPONSE_MANAGEMENT, ws.status, 'Last step reached');
        Assert.areEqual('callout:TestNC/anything', mock.requests[0].getEndpoint(), 'Endpoint built from the Named Credential');
        Assert.areEqual('{"amount":42}', mock.requests[0].getBody(), 'Transient DTO fields are not sent');
    }

    @IsTest
    static void testSuccessWithBlob() {
        Test.setMock(HttpCalloutMock.class, new HttpMock_Test().respond('test', 201, null));
        TestWs ws = new TestWs(null, 'PUT', true);
        ws.withUrl('https://test.example/test');
        ws.withBlob(Blob.valueOf('file'));
        ws.withExpectedStatusCodes(new Set<Integer>{ 201 });

        Assert.isTrue(ws.run(), 'Expected status code 201');
    }

    @IsTest
    static void testErrorNotReady() {
        TestWs ws = new TestWs(null, null, true);

        Assert.isFalse(ws.run(), 'No URL nor method');
        Assert.areEqual(AWebservice.ServiceStatus.ERROR_WS_READY, ws.status, 'Stopped before the DTO');
        Assert.isTrue(ws.errorMessage.contains(System.Label.Ws_NotReady), 'Explained');
    }

    @IsTest
    static void testErrorDtoCreation() {
        TestWs ws = new TestWs(new TestMapper(true, false), 'POST', true);
        ws.withUrl('https://test.example/test');

        Assert.isFalse(ws.run(), 'Mapper exception');
        Assert.areEqual(AWebservice.ServiceStatus.ERROR_DTO_CREATION, ws.status, 'DTO not created');
    }

    @IsTest
    static void testErrorDtoValidation() {
        TestWs ws = new TestWs(new TestMapper(false, true), 'POST', true);
        ws.withUrl('https://test.example/test');

        Assert.isFalse(ws.run(), 'Invalid DTO');
        Assert.areEqual(AWebservice.ServiceStatus.ERROR_DTO_VALIDATION, ws.status, 'DTO not validated');
        Assert.isTrue(ws.errorMessage.contains('Amount is required'), 'DTO message reported');
    }

    @IsTest
    static void testErrorCallout() {
        Test.setMock(HttpCalloutMock.class, new HttpMock_Test().fail('test', new CalloutException('Read timed out')));
        TestWs ws = new TestWs(null, 'GET', true);
        ws.withUrl('https://test.example/test');

        Assert.isFalse(ws.run(), 'Callout exception');
        Assert.areEqual(AWebservice.ServiceStatus.ERROR_WS_CALL, ws.status, 'Request not sent');
        Assert.isTrue(ws.errorMessage.contains('Read timed out'), 'Exception message reported');
    }

    @IsTest
    static void testErrorHttpStatus() {
        Test.setMock(HttpCalloutMock.class, new HttpMock_Test().respond('/401', 401, 'denied').respond('/500', 500, 'boom'));
        List<String> paths = new List<String>{ '/401', '/500', '/unknown' };
        for (String path : paths) {
            TestWs ws = new TestWs(null, 'GET', true);
            ws.withUrl('https://test.example' + path);

            Assert.isFalse(ws.run(), path + ' is not a 2xx status');
            Assert.areEqual(AWebservice.ServiceStatus.ERROR_HTTP_STATUS, ws.status, path + ' stopped on the status check');
        }
        TestWs unauthorized = new TestWs(null, 'GET', true);
        unauthorized.withUrl('https://test.example/401');
        unauthorized.run();
        Assert.isTrue(unauthorized.errorMessage.contains(System.Label.Ws_Status401), 'Known status explained');
    }

    @IsTest
    static void testErrorManageResponse() {
        Test.setMock(HttpCalloutMock.class, new HttpMock_Test().respond('test', 200, '{}'));
        TestWs ws = new TestWs(null, 'GET', false);
        ws.withUrl('https://test.example/test');

        Assert.isFalse(ws.run(), 'Response refused by the subclass');
        Assert.areEqual(AWebservice.ServiceStatus.ERROR_RESPONSE_MANAGEMENT, ws.status, 'Stopped on the last step');
    }

    @IsTest
    static void testDefaultMapper() {
        AMapper mapper = new AMapper();
        Assert.isNull(mapper.generateDtoFromSf(), 'Not overridden');
        Assert.isNull(mapper.generateDtoFromJson('{}'), 'Not overridden');
    }

    // Test implementations
    private class TestException extends Exception {
    }

    private class TestDto extends ADto {
        public Integer amount;

        public TestDto(Integer amount) {
            this.amount = amount;
            this.dtoName = 'TestDto';
        }

        public override Boolean validate() {
            this.dtoErrorMessage = 'Amount is required';
            return this.amount != null;
        }
    }

    private class TestMapper extends AMapper {
        private Boolean isValid;
        private Boolean canGenerate;

        public TestMapper(Boolean isValid, Boolean canGenerate) {
            this.isValid = isValid;
            this.canGenerate = canGenerate;
        }

        public override ADto generateDtoFromSf() {
            if (!this.canGenerate) throw new TestException('Mapping failed');
            return new TestDto(this.isValid ? 42 : null);
        }
    }

    private class TestWs extends AWebservice {
        private Boolean canManage;

        public TestWs(TestMapper mapper, String method, Boolean canManage) {
            super('TestWs', mapper, null, null);
            this.method = method;
            this.canManage = canManage;
        }

        public TestWs withUrl(String url) {
            this.url = url;
            return this;
        }

        public TestWs withNamedCredential(String namedCredential, String path) {
            this.namedCredential = namedCredential;
            this.path = path;
            return this;
        }

        public TestWs withHeader(String key, String value) {
            this.header.put(key, value);
            return this;
        }

        public TestWs withBlob(Blob bodyBlob) {
            this.bodyBlob = bodyBlob;
            return this;
        }

        public TestWs withExpectedStatusCodes(Set<Integer> statusCodes) {
            this.expectedStatusCodes = statusCodes;
            return this;
        }

        protected override Boolean manageResponse() {
            return this.canManage;
        }
    }
}
