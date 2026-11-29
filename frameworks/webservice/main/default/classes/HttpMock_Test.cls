/**
 * @Description : HttpCalloutMock for tests: one response (or exception) per endpoint fragment, 404 otherwise
 * @Version : 2.0.0
 */
@IsTest
public with sharing class HttpMock_Test implements HttpCalloutMock {
    private Map<String, HttpResponse> responseByEndpoint = new Map<String, HttpResponse>();
    private Map<String, Exception> exceptionByEndpoint = new Map<String, Exception>();
    public List<HttpRequest> requests = new List<HttpRequest>();

    public HttpMock_Test respond(String endpointFragment, Integer statusCode, String body) {
        HttpResponse response = new HttpResponse();
        response.setStatusCode(statusCode);
        response.setBody(body == null ? '' : body);
        response.setHeader('Content-Type', 'application/json');
        this.responseByEndpoint.put(endpointFragment, response);
        return this;
    }

    public HttpMock_Test fail(String endpointFragment, Exception error) {
        this.exceptionByEndpoint.put(endpointFragment, error);
        return this;
    }

    public HttpResponse respond(HttpRequest request) {
        this.requests.add(request);
        for (String fragment : this.exceptionByEndpoint.keySet()) {
            if (request.getEndpoint().contains(fragment)) throw this.exceptionByEndpoint.get(fragment);
        }
        for (String fragment : this.responseByEndpoint.keySet()) {
            if (request.getEndpoint().contains(fragment)) return this.responseByEndpoint.get(fragment);
        }
        HttpResponse notFound = new HttpResponse();
        notFound.setStatusCode(404);
        notFound.setStatus('Not Found');
        return notFound;
    }
}
