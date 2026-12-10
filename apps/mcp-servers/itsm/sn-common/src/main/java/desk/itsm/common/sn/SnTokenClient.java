package desk.itsm.common.sn;

import java.io.IOException;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.net.http.HttpTimeoutException;
import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Optional;
import java.util.logging.Logger;
import java.util.stream.Collectors;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import desk.itsm.common.ToolError;

/**
 * OAuth client credentials against ServiceNow ({@code SN_TOKEN_URL}, form body {@code grant_type},
 * {@code client_id}, {@code client_secret}, and {@code scope} only when {@code SN_SCOPE} is set). No refresh token
 * is expected: a "refresh" is a new client-credentials request. The token is cached and replaced when less than
 * 60 s of {@code expires_in} remain, or when the Table API answers 401 with it ({@link #invalidate(String)}).
 * One token request at a time. The secret and the tokens are never logged or put in an error.
 */
public final class SnTokenClient {

    private static final Logger LOG = Logger.getLogger(SnTokenClient.class.getName());
    static final Duration MARGIN = Duration.ofSeconds(60);
    private static final Duration DEFAULT_LIFETIME = Duration.ofSeconds(1800);

    private final HttpClient http;
    private final URI tokenUrl;
    private final String clientId;
    private final String clientSecret;
    private final Optional<String> scope;
    private final Duration timeout;
    private final Clock clock;
    private final ObjectMapper json = new ObjectMapper();

    private String token;
    private Instant expiresAt = Instant.MIN;
    private int requests;

    public SnTokenClient(HttpClient http, SnSettings s, Clock clock) {
        this.http = http;
        this.tokenUrl = s.tokenUrl();
        this.clientId = s.clientId();
        this.clientSecret = s.clientSecret();
        this.scope = s.scope();
        this.timeout = s.timeout();
        this.clock = clock;
    }

    /** A valid access token, fetched or renewed if needed. */
    public synchronized String token() {
        if (token == null || !clock.instant().plus(MARGIN).isBefore(expiresAt)) {
            fetch();
        }
        return token;
    }

    /** Drops the cached token if it is the one the instance refused. */
    public synchronized void invalidate(String refused) {
        if (refused != null && refused.equals(token)) {
            token = null;
            expiresAt = Instant.MIN;
        }
    }

    /** How many token requests were sent (tests). */
    public synchronized int requests() {
        return requests;
    }

    private void fetch() {
        Map<String, String> form = new LinkedHashMap<>();
        form.put("grant_type", "client_credentials");
        form.put("client_id", clientId);
        form.put("client_secret", clientSecret);
        scope.ifPresent(v -> form.put("scope", v));
        String body = form.entrySet().stream()
                .map(e -> enc(e.getKey()) + "=" + enc(e.getValue())).collect(Collectors.joining("&"));
        HttpRequest req = HttpRequest.newBuilder(tokenUrl).timeout(timeout)
                .header("Content-Type", "application/x-www-form-urlencoded")
                .header("Accept", "application/json")
                .POST(HttpRequest.BodyPublishers.ofString(body)).build();
        requests++;
        HttpResponse<String> res;
        try {
            res = http.send(req, HttpResponse.BodyHandlers.ofString());
        } catch (HttpTimeoutException e) {
            LOG.warning("ServiceNow token request timed out");
            throw new ToolError(ToolError.SN_TIMEOUT, "ServiceNow did not answer the token request in time");
        } catch (IOException e) {
            LOG.warning("ServiceNow token request failed: " + e.getClass().getSimpleName());
            throw new ToolError(ToolError.SN_ERROR, "ServiceNow token request failed");
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new ToolError(ToolError.SN_ERROR, "ServiceNow token request was interrupted");
        }
        int status = res.statusCode();
        if (status == 400 || status == 401) {
            LOG.warning("ServiceNow refused the client credentials (status " + status + ")");
            throw new ToolError(ToolError.SN_FORBIDDEN, "ServiceNow refused the integration's client credentials");
        }
        if (status != 200) {
            LOG.warning("ServiceNow token request answered status " + status);
            throw new ToolError(ToolError.SN_ERROR, "ServiceNow token request failed (status " + status + ")");
        }
        JsonNode n;
        try {
            n = json.readTree(res.body());
        } catch (IOException e) {
            throw new ToolError(ToolError.SN_ERROR, "ServiceNow token answer was not JSON");
        }
        String t = n.path("access_token").asText("");
        if (t.isEmpty()) {
            throw new ToolError(ToolError.SN_ERROR, "ServiceNow token answer had no access_token");
        }
        long seconds = n.path("expires_in").asLong(DEFAULT_LIFETIME.toSeconds());
        token = t;
        expiresAt = clock.instant().plusSeconds(seconds);
        LOG.fine("ServiceNow token fetched, expires_in=" + seconds);
    }

    private static String enc(String s) {
        return URLEncoder.encode(s, StandardCharsets.UTF_8);
    }
}
