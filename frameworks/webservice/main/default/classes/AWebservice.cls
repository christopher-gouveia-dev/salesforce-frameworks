/**
 * @Description : Base class of the outbound webservices: readiness, DTO build and validation, callout,
 *                HTTP status check and response handling, each step traced with Nebula Logger.
 * @Version : 2.0.0
 * @Commentary : The subclass sets method and either namedCredential + path (recommended) or url, then implements
 *               manageResponse(). Logs are not saved here (a DML would forbid further callouts): the caller
 *               calls Logger.saveLog() once its callouts are done (Processing_Queue does it for each link).
 *               v2.0.0: Named Credential, expected status codes, Nebula traces, run() returns a Boolean.
 */
public abstract with sharing class AWebservice {
    // Header keys never logged (credentials)
    private static final Pattern SENSITIVE_HEADER = Pattern.compile('(?i).*(auth|key|token|secret|cookie|password).*');

    private ADto dto;

    // Defined in the constructor of AWebservice
    protected String logPrefix;
    protected AMapper mapper;
    protected String body;
    protected Blob bodyBlob;

    // Defined in the constructor of the extending webservice class
    protected String namedCredential;
    protected String path = '';
    protected String url;
    protected String method;
    protected Map<String, String> header = new Map<String, String>();
    protected Integer timeout = 120000;
    // Null = any 2xx status is expected
    protected Set<Integer> expectedStatusCodes;
    // Record the logs are attached to (e.g. the ProcessingInstance__c)
    protected Id recordId;
    protected Map<Integer, String> explanationByStatusCode = new Map<Integer, String>{
        401 => System.Label.Ws_Status401,
        403 => System.Label.Ws_Status403,
        404 => System.Label.Ws_Status404,
        500 => System.Label.Ws_Status500
    };

    // Read in the extending webservice class
    protected HttpRequest request;
    protected HttpResponse response;

    // Read outside the extending webservice class
    public AWebservice.ServiceStatus status;
    public String errorMessage;

    /**
     * @Description : Constructor of AWebservice
     * @Param logPrefix (String) : prefix of the logs and messages, generally the extending class name
     * @Param mapper (AMapper) : builds the DTO sent as body (optional)
     * @Param body (String) : body of the request, if no mapper
     * @Param bodyBlob (Blob) : body of the request, if no mapper and no body
     */
    public AWebservice(String logPrefix, AMapper mapper, String body, Blob bodyBlob) {
        this.logPrefix = logPrefix;
        this.mapper = mapper;
        this.body = body;
        this.bodyBlob = bodyBlob;
        this.status = AWebservice.ServiceStatus.WAITING;
        this.errorMessage = null;
    }

    /**
     * @Description : Run the call of the webservice
     * @return Boolean : true if the response was successfully managed; otherwise status and errorMessage tell why
     */
    public Boolean run() {
        // 1. Ready to run
        if (String.isBlank(this.url) && String.isNotBlank(this.namedCredential)) {
            this.url = 'callout:' + this.namedCredential + this.path;
        }
        if (String.isBlank(this.url) || String.isBlank(this.method)) {
            return this.stop(AWebservice.ServiceStatus.ERROR_WS_READY, System.Label.Ws_NotReady, null);
        }
        this.status = AWebservice.ServiceStatus.SUCCESS_WS_READY;

        // 2. DTO built and validated, if a mapper is given
        if (this.mapper != null) {
            try {
                this.dto = this.mapper.generateDtoFromSf();
            } catch (Exception e) {
                return this.stop(AWebservice.ServiceStatus.ERROR_DTO_CREATION, String.format(System.Label.Ws_DtoCreationError, new List<Object>{ e.getMessage() }), e);
            }
            this.status = AWebservice.ServiceStatus.SUCCESS_DTO_CREATION;

            if (this.dto != null && !this.dto.validate()) {
                return this.stop(AWebservice.ServiceStatus.ERROR_DTO_VALIDATION, String.format(System.Label.Ws_DtoValidationError, new List<Object>{ this.dto.dtoErrorMessage }), null);
            }
        }
        this.status = AWebservice.ServiceStatus.SUCCESS_DTO_VALIDATION;

        // 3. Callout
        this.request = new HttpRequest();
        this.request.setEndpoint(this.url);
        this.request.setMethod(this.method);
        this.request.setTimeout(this.timeout);
        List<String> headersToLog = new List<String>();
        for (String key : this.header.keySet()) {
            this.request.setHeader(key, this.header.get(key));
            if (!SENSITIVE_HEADER.matcher(key).matches()) headersToLog.add(key);
        }
        if (this.dto != null) {
            this.request.setBody(JSON.serialize(this.dto));
        } else if (String.isNotBlank(this.body)) {
            this.request.setBody(this.body);
        } else if (this.bodyBlob != null) {
            this.request.setBodyAsBlob(this.bodyBlob);
        }
        this.attach(Logger.info(this.logPrefix + ' • ' + this.method + ' ' + this.url).setHttpRequestDetails(this.request, headersToLog));

        try {
            this.response = new Http().send(this.request);
        } catch (Exception e) {
            return this.stop(AWebservice.ServiceStatus.ERROR_WS_CALL, String.format(System.Label.Ws_CalloutError, new List<Object>{ e.getMessage() }), e);
        }
        this.status = AWebservice.ServiceStatus.SUCCESS_WS_CALL;

        // 4. HTTP status
        Integer statusCode = this.response.getStatusCode();
        Boolean isExpected = this.expectedStatusCodes == null ? (statusCode >= 200 && statusCode < 300) : this.expectedStatusCodes.contains(statusCode);
        if (!isExpected) {
            this.attach(Logger.warn(this.logPrefix + ' • HTTP ' + statusCode).setHttpResponseDetails(this.response));
            return this.stop(AWebservice.ServiceStatus.ERROR_HTTP_STATUS, this.explainResponse(), null);
        }
        this.attach(Logger.info(this.logPrefix + ' • HTTP ' + statusCode).setHttpResponseDetails(this.response));
        this.status = AWebservice.ServiceStatus.SUCCESS_HTTP_STATUS;

        // 5. Response
        Boolean isManaged;
        try {
            isManaged = this.manageResponse();
        } catch (Exception e) {
            return this.stop(AWebservice.ServiceStatus.ERROR_RESPONSE_MANAGEMENT, e.getMessage(), e);
        }
        if (!isManaged) {
            return this.stop(AWebservice.ServiceStatus.ERROR_RESPONSE_MANAGEMENT, this.errorMessage == null ? this.explainResponse() : this.errorMessage, null);
        }
        this.status = AWebservice.ServiceStatus.SUCCESS_RESPONSE_MANAGEMENT;
        return true;
    }

    /**
     * @Description : Handle the response (this.response): map it, update records...
     *                Return false (optionally after setting errorMessage) when it cannot be used.
     * @return Boolean : true if the response was successfully managed
     */
    protected abstract Boolean manageResponse();

    /**
     * @Description : Explanation of the current response: status code, known explanation, body
     * @return String : the explanation
     */
    protected String explainResponse() {
        if (this.response == null) return null;
        Integer statusCode = this.response.getStatusCode();
        String explanation = this.explanationByStatusCode.containsKey(statusCode) ? this.explanationByStatusCode.get(statusCode) : this.response.getStatus();
        return String.format(System.Label.Ws_UnexpectedStatus, new List<Object>{ statusCode, explanation, this.response.getBody()?.left(1000) });
    }

    /**
     * @Description : Stop the run on an error: status, message, error log (used by every step of run())
     */
    private Boolean stop(AWebservice.ServiceStatus status, String explanation, Exception error) {
        this.status = status;
        this.errorMessage = this.logPrefix + ' • ' + status.name() + ' • ' + explanation;
        LogEntryEventBuilder entry = Logger.error(this.errorMessage);
        if (error != null) entry.setExceptionDetails(error);
        this.attach(entry);
        return false;
    }

    private void attach(LogEntryEventBuilder entry) {
        if (this.recordId != null) entry.setRecord(this.recordId);
    }

    /**
     * @Description : Status of the service, step by step
     */
    public enum ServiceStatus {
        WAITING,
        ERROR_WS_READY,
        SUCCESS_WS_READY,
        ERROR_DTO_CREATION,
        SUCCESS_DTO_CREATION,
        ERROR_DTO_VALIDATION,
        SUCCESS_DTO_VALIDATION,
        ERROR_WS_CALL,
        SUCCESS_WS_CALL,
        ERROR_HTTP_STATUS,
        SUCCESS_HTTP_STATUS,
        ERROR_RESPONSE_MANAGEMENT,
        SUCCESS_RESPONSE_MANAGEMENT
    }
}
