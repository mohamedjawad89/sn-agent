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
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Optional;
import java.util.logging.Logger;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;

import desk.itsm.common.ToolError;

/**
 * The Table API client ({@code /api/now/table/{table}}). Every call sends {@code Accept} and
 * {@code Content-Type: application/json}. Reads ask for {@code sysparm_display_value=all} so each field is
 * {@code {"display_value":..,"value":..}} (see {@link SnRow}); lists page with {@code sysparm_limit} (at most 50)
 * and {@code sysparm_offset} and read {@code X-Total-Count}.
 * <p>
 * Errors: 401 refreshes the OAuth token once and retries, then {@code SN_FORBIDDEN}; 403 {@code SN_FORBIDDEN};
 * 429 {@code SN_RATE_LIMITED}; timeout {@code SN_TIMEOUT}; 5xx and anything else {@code SN_ERROR}. Reads retry
 * once on 429 and 5xx; writes are never retried (no blind re-PATCH). Nothing secret is logged.
 */
public final class SnClient {

    private static final Logger LOG = Logger.getLogger(SnClient.class.getName());
    static final String API = "/api/now/table/";

    /** One page of a list: rows and the instance's total for the query. */
    public record Page(List<SnRow> rows, int total) {
    }

    private final SnSettings settings;
    private final HttpClient http;
    private final SnTokenClient tokens;
    private final ObjectMapper json = new ObjectMapper();

    public SnClient(SnSettings settings) {
        this(settings, HttpClient.newBuilder().connectTimeout(settings.timeout()).build(), Clock.systemUTC());
    }

    public SnClient(SnSettings settings, HttpClient http, Clock clock) {
        this.settings = settings;
        this.http = http;
        this.tokens = settings.auth() == SnSettings.Auth.OAUTH ? new SnTokenClient(http, settings, clock) : null;
    }

    public SnSettings settings() {
        return settings;
    }

    /** The token client (null with basic authentication). */
    public SnTokenClient tokens() {
        return tokens;
    }

    public ObjectNode body() {
        return json.createObjectNode();
    }

    /** One record by sys_id, or empty on 404. */
    public Optional<SnRow> get(String table, String sysId, String fields) {
        String q = "sysparm_display_value=all&sysparm_exclude_reference_link=true" + fieldsParam(fields);
        Response r = send("GET", table + "/" + sysId, q, null, true);
        if (r.status == 404) {
            return Optional.empty();
        }
        return Optional.of(new SnRow(r.json.path("result")));
    }

    /** One page of a query; {@code limit} is cut to 50. */
    public Page list(String table, QueryEncoder query, String fields, int limit, int offset) {
        int lim = Math.max(1, Math.min(SnSettings.MAX_PAGE, limit));
        String q = "sysparm_display_value=all&sysparm_exclude_reference_link=true"
                + "&sysparm_query=" + enc(query.encode()) + fieldsParam(fields)
                + "&sysparm_limit=" + lim + "&sysparm_offset=" + Math.max(0, offset);
        Response r = send("GET", table, q, null, true);
        if (r.status == 404) {   // the Table API answers an empty list on some releases with 404
            return new Page(List.of(), 0);
        }
        List<SnRow> rows = new ArrayList<>();
        r.json.path("result").forEach(n -> rows.add(new SnRow(n)));
        int total = r.total >= 0 ? r.total : rows.size() + offset;
        return new Page(rows, total);
    }

    /** Every row of a query, page by page (page size SN_MAX_ROWS), up to {@code max} rows. */
    public Page listAll(String table, QueryEncoder query, String fields, int max) {
        List<SnRow> all = new ArrayList<>();
        int total = 0;
        int offset = 0;
        while (all.size() < max) {
            Page p = list(table, query, fields, Math.min(settings.pageSize(), max - all.size()), offset);
            total = p.total();
            all.addAll(p.rows());
            offset += p.rows().size();
            if (p.rows().isEmpty() || offset >= total) {
                break;
            }
        }
        if (all.size() < total) {
            LOG.info("ServiceNow list on " + table + " stopped at " + all.size() + " of " + total + " rows");
        }
        return new Page(all, total);
    }

    /** POST; the created record (values, not display values). */
    public SnRow create(String table, ObjectNode fields) {
        Response r = send("POST", table, "sysparm_display_value=all&sysparm_exclude_reference_link=true", fields, false);
        return new SnRow(r.json.path("result"));
    }

    /** PATCH; empty on 404. */
    public Optional<SnRow> patch(String table, String sysId, ObjectNode fields) {
        Response r = send("PATCH", table + "/" + sysId, "sysparm_display_value=all&sysparm_exclude_reference_link=true",
                fields, false);
        if (r.status == 404) {
            return Optional.empty();
        }
        return Optional.of(new SnRow(r.json.path("result")));
    }

    private record Response(int status, JsonNode json, int total) {
    }

    private Response send(String method, String path, String query, ObjectNode body, boolean read) {
        boolean refreshed = false;
        boolean retried = false;
        while (true) {
            String auth = authorization();
            HttpRequest.Builder b = HttpRequest.newBuilder(URI.create(settings.url() + API + path + "?" + query))
                    .timeout(settings.timeout())
                    .header("Accept", "application/json")
                    .header("Content-Type", "application/json")
                    .header("Authorization", auth);
            String payload = body == null ? null : body.toString();
            b.method(method, payload == null ? HttpRequest.BodyPublishers.noBody()
                    : HttpRequest.BodyPublishers.ofString(payload));
            HttpResponse<String> res;
            try {
                res = http.send(b.build(), HttpResponse.BodyHandlers.ofString());
            } catch (HttpTimeoutException e) {
                LOG.warning("ServiceNow " + method + " " + table(path) + " timed out");
                throw new ToolError(ToolError.SN_TIMEOUT, "ServiceNow did not answer in time");
            } catch (IOException e) {
                LOG.warning("ServiceNow " + method + " " + table(path) + " failed: " + e.getClass().getSimpleName() + " " + e.getMessage());
                throw new ToolError(ToolError.SN_ERROR, "ServiceNow could not be reached");
            } catch (InterruptedException e) {
                Thread.currentThread().interrupt();
                throw new ToolError(ToolError.SN_ERROR, "ServiceNow call was interrupted");
            }
            int s = res.statusCode();
            if (s == 401) {
                if (tokens != null && !refreshed) {
                    refreshed = true;
                    tokens.invalidate(auth.substring("Bearer ".length()));
                    continue;
                }
                LOG.warning("ServiceNow " + method + " " + table(path) + ": 401");
                throw new ToolError(ToolError.SN_FORBIDDEN, "ServiceNow refused the integration's credentials");
            }
            if ((s == 429 || s >= 500) && read && !retried) {
                retried = true;
                pause();
                continue;
            }
            if (s == 403) {
                String text = reasonText(res.body());
                String safe = redact(text, settings);
                LOG.warning("ServiceNow " + method + " " + table(path) + ": 403"
                        + (safe.isEmpty() ? "" : " (reason: " + safe + ")"));
                throw new ToolError(ToolError.SN_FORBIDDEN, refusal(text, table(path)));
            }
            if (s == 429) {
                throw new ToolError(ToolError.SN_RATE_LIMITED, "ServiceNow is rate limiting; try again shortly");
            }
            if (s == 404 && !"POST".equals(method)) {
                return new Response(404, null, -1);
            }
            if (s < 200 || s > 299) {
                LOG.warning("ServiceNow " + method + " " + table(path) + ": status " + s);
                throw new ToolError(ToolError.SN_ERROR, "ServiceNow call failed (status " + s + ")");
            }
            JsonNode n;
            try {
                n = res.body() == null || res.body().isBlank() ? json.createObjectNode() : json.readTree(res.body());
            } catch (IOException e) {
                throw new ToolError(ToolError.SN_ERROR, "ServiceNow answer was not JSON");
            }
            int total = res.headers().firstValue("X-Total-Count").map(SnClient::parseInt).orElse(-1);
            return new Response(s, n, total);
        }
    }

    private String authorization() {
        if (tokens != null) {
            return "Bearer " + tokens.token();
        }
        String pair = settings.user() + ":" + settings.password();
        return "Basic " + Base64.getEncoder().encodeToString(pair.getBytes(StandardCharsets.UTF_8));
    }

    /** The person-facing text of a 403, by the kind of refusal the reason names. */
    public static final String STATE_MODEL_REFUSAL = "ServiceNow refused the state change of ";
    static final java.util.regex.Pattern STATE_MODEL = java.util.regex.Pattern.compile(
            "(?i)state transition|change model");
    static final java.util.regex.Pattern MANDATORY = java.util.regex.Pattern.compile("(?i)mandatory");

    /**
     * What a 403 tells the person: a change-model refusal and a missing required field are named; anything else
     * (access control, unknown) stays "denied access". The reason text itself never reaches the person.
     */
    static String refusal(String reason, String table) {
        if (STATE_MODEL.matcher(reason).find()) {
            return STATE_MODEL_REFUSAL + table + " (its change model does not allow that step)";
        }
        if (MANDATORY.matcher(reason).find()) {
            return "ServiceNow refused the update of " + table + ": a field the instance requires is missing";
        }
        return "ServiceNow denied access to " + table;
    }

    /** error.message and error.detail of a Table API error body, on one line; empty when there are none. */
    static String reasonText(String body) {
        if (body == null || body.isBlank()) {
            return "";
        }
        try {
            JsonNode e = new ObjectMapper().readTree(body).path("error");
            String text = String.join(": ", java.util.stream.Stream.of(e.path("message"), e.path("detail"))
                    .filter(n -> n.isTextual() && !n.asText().isBlank()).map(JsonNode::asText).toList());
            return text.replaceAll("[\\r\\n\\t]+", " ").strip();
        } catch (IOException | RuntimeException e) {
            return "";
        }
    }

    private static final String REDACTED = "[redacted]";
    private static final java.util.regex.Pattern BEARER = java.util.regex.Pattern.compile("(?i)\\b(bearer|basic)\\s+\\S+");
    private static final java.util.regex.Pattern KEY_VALUE = java.util.regex.Pattern.compile(
            "(?i)\\b([a-z_-]*(?:password|passwd|secret|token|authorization|api[_-]?key|credential)[a-z_-]*)"
            + "(\\s*[:=]\\s*|\\s+)(\"[^\"]*\"|'[^']*'|\\S+)");
    private static final java.util.regex.Pattern JWT = java.util.regex.Pattern.compile(
            "\\b[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\.[A-Za-z0-9_-]{8,}\\b");
    private static final java.util.regex.Pattern OPAQUE = java.util.regex.Pattern.compile(
            "\\b(?=[A-Za-z0-9+/=_-]*[0-9])(?=[A-Za-z0-9+/=_-]*[A-Za-z])[A-Za-z0-9+/=_-]{24,}");

    /**
     * The reason made safe for a log line: the configured client secret and password, "Bearer/Basic <value>",
     * "<credential-like key>: <value>", JWT-shaped and long opaque strings are replaced by [redacted]; then cut to
     * 300 characters. A Table API error should hold no credentials; this does not rely on it.
     */
    static String redact(String text, SnSettings s) {
        if (text == null || text.isEmpty()) {
            return "";
        }
        String out = text;
        for (String secret : new String[] {s == null ? null : s.clientSecret(), s == null ? null : s.password()}) {
            if (secret != null && !secret.isEmpty()) {
                out = out.replace(secret, REDACTED);
            }
        }
        out = BEARER.matcher(out).replaceAll("$1 " + REDACTED);
        out = KEY_VALUE.matcher(out).replaceAll("$1$2" + REDACTED);
        out = JWT.matcher(out).replaceAll(REDACTED);
        out = OPAQUE.matcher(out).replaceAll(REDACTED);
        return out.length() > 300 ? out.substring(0, 300) + "..." : out;
    }

    private static String table(String path) {
        int slash = path.indexOf('/');
        return slash < 0 ? path : path.substring(0, slash);
    }

    private static String fieldsParam(String fields) {
        return fields == null || fields.isBlank() ? "" : "&sysparm_fields=" + enc(fields);
    }

    private static int parseInt(String s) {
        try {
            return Integer.parseInt(s.trim());
        } catch (NumberFormatException e) {
            return -1;
        }
    }

    private static void pause() {
        try {
            Thread.sleep(200);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
        }
    }

    static String enc(String s) {
        return URLEncoder.encode(s, StandardCharsets.UTF_8);
    }
}
