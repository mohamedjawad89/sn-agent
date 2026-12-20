package desk.itsm.mock;

import java.io.IOException;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.InetSocketAddress;
import java.net.URI;
import java.net.URLDecoder;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.util.ArrayList;
import java.util.Base64;
import java.util.Comparator;
import java.util.HashMap;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
import java.util.Map;
import java.util.Set;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.Predicate;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;
import com.sun.net.httpserver.HttpExchange;
import com.sun.net.httpserver.HttpServer;

/**
 * A ServiceNow mock for tests (HANDOVERS-rev10.1 H00, plus revision 11.2/11.3): JDK {@code HttpServer}, no other
 * dependency than Jackson.
 * <ul>
 * <li>{@code POST /oauth_token.do}: client credentials for client {@code mock}/{@code mock}; short-lived tokens
 * ({@link #tokenLifetime(long)}); the forms received are kept without the secret ({@link #tokenForms()}).</li>
 * <li>Every table route needs {@code Authorization: Bearer <issued token>} or basic {@code mock/mock} (the
 * fallback); else 401 {@code {"error":{"message":"User Not Authenticated"}}}.</li>
 * <li>{@code /api/now/table/{table}}: GET list ({@code sysparm_query} subset, {@code sysparm_fields},
 * {@code sysparm_limit}, {@code sysparm_offset}, {@code sysparm_display_value} false|true|all, header
 * {@code X-Total-Count}), GET/PATCH/DELETE {@code /{sys_id}}, POST. A PATCH or POST with {@code work_notes} appends
 * a {@code sys_journal_field} row (the field itself is not stored). Incident priority is derived from impact and
 * urgency as an instance would.</li>
 * <li>Query subset: {@code =}, {@code !=}, {@code LIKE}, {@code IN}, {@code NOT IN}, {@code >=}, {@code <=},
 * {@code ISEMPTY}, {@code ISNOTEMPTY}, {@code ORDERBY}, {@code ORDERBYDESC}, joined by {@code ^}, with {@code ^^}
 * as an escaped caret. {@code ^OR} and {@code ^NQ} answer 400 (the store must never send them).</li>
 * <li>Faults: {@link #failNext(String, int)}, {@link #deny(String)}, {@link #delayNext(long)},
 * {@link #revokeTokens()}, {@link #rejectBearer(boolean)}. Inspection: {@link #snapshot(String)},
 * {@link #requests()}.</li>
 * <li>{@link #noDelete(boolean)}: the limits of an integration user without admin (roles itil, a knowledge role,
 * approval_admin): every DELETE answers 403, an incident is cancelled only from new, in progress or on hold, and a
 * closed change cannot be cancelled (the state models).</li>
 * </ul>
 */
public final class SnMock implements AutoCloseable {

    public static final String CLIENT_ID = "mock";
    public static final String CLIENT_SECRET = "mock";
    public static final String USER = "mock";
    public static final String PASSWORD = "mock";

    static final DateTimeFormatter TIME = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss");
    static final String API = "/api/now/table/";

    /** Reference fields per table: field to referenced table. */
    static final Map<String, Map<String, String>> REFS = Map.of(
            "incident", Map.of("cmdb_ci", "cmdb_ci", "rfc", "change_request", "caller_id", "sys_user"),
            "change_request", Map.of("cmdb_ci", "cmdb_ci", "parent", "incident", "assignment_group", "sys_user_group"),
            "sysapproval_approver", Map.of("sysapproval", "change_request", "approver", "sys_user"),
            "cmdb_rel_ci", Map.of("parent", "cmdb_ci", "child", "cmdb_ci", "type", "cmdb_rel_type"));
    /** The field a reference displays. */
    static final Map<String, String> DISPLAY = Map.of("incident", "number", "change_request", "number",
            "sys_user", "name", "cmdb_ci", "name", "cmdb_rel_type", "name", "sys_user_group", "name");
    static final Map<String, String> PREFIX = Map.of("incident", "INC", "change_request", "CHG", "kb_knowledge", "KB");
    static final Map<String, Integer> FIRST_NUMBER = Map.of("incident", 10101, "change_request", 30101,
            "kb_knowledge", 10101);
    /** The assignment group the instance has for changes. */
    public static final String CHANGE_GROUP = "Change Management";
    /** Users the instance is expected to have (the seed does not create users). */
    public static final List<String> USERS = List.of("omar", "lena", "desk.caller", "svc.desk-shared", "itsm_agent_integration");

    private static final ObjectMapper JSON = new ObjectMapper();
    private static final SecureRandom RANDOM = new SecureRandom();

    private final HttpServer server;
    private final ExecutorService pool;
    private final Map<String, LinkedHashMap<String, ObjectNode>> tables = new HashMap<>();
    private final Map<String, Integer> counters = new HashMap<>();
    private final Map<String, Instant> tokens = new HashMap<>();
    private final List<Map<String, String>> tokenForms = new ArrayList<>();
    private final List<String> requests = new ArrayList<>();
    private final Map<String, Integer> failNext = new HashMap<>();
    /** Calls a fault of failNext lets pass before it answers (fail?...&after=n). */
    private final Map<String, Integer> failAfter = new HashMap<>();
    /** How many calls in a row a fault of failNext answers (default one). */
    private final Map<String, Integer> failTimes = new HashMap<>();
    private final Set<String> denied = new LinkedHashSet<>();
    private final List<String> issued = new ArrayList<>();
    private String clientSecret = CLIENT_SECRET;
    private int missingJsonHeaders;
    private long tokenLifetime = 1800;
    private long delayNext;
    private boolean rejectBearer;
    private boolean noDelete;
    private String faultMessage;
    private String faultDetail;
    /** On: an incident cannot be created in an end state (resolved, closed, cancelled), as on instances that refuse it. */
    private boolean openFirst;
    /**
     * On: as an instance whose change model and number counter win over the API: an insert gets the next number of
     * its own counter (step 2 from CHG0030002, INC0010002, as the instance did), whatever number it sends; a change is created New
     * (-5), type normal; a change's state moves only one step forward along the model (or to Canceled), else 403
     * from the business rule; Scheduled (-2) needs an assignment group (403, data policy); the control {@code admin?table=} sets fields as an admin background script does.
     */
    private boolean instanceLike;
    private final Map<String, Integer> instanceCounters = new HashMap<>();
    static final List<String> CHANGE_MODEL = List.of("-5", "-4", "-3", "-2", "-1", "0", "3");
    private long seq;

    private SnMock(int port) throws IOException {
        server = HttpServer.create(new InetSocketAddress("127.0.0.1", port), 0);
        pool = Executors.newFixedThreadPool(4);
        server.setExecutor(pool);
        server.createContext("/", this::handle);
        reset();
    }

    /** Starts on a free port. */
    public static SnMock start() {
        return start(0);
    }

    public static SnMock start(int port) {
        try {
            SnMock m = new SnMock(port);
            m.server.start();
            return m;
        } catch (IOException e) {
            throw new IllegalStateException("sn-mock cannot start: " + e.getMessage(), e);
        }
    }

    public URI url() {
        return URI.create("http://127.0.0.1:" + server.getAddress().getPort());
    }

    @Override
    public void close() {
        server.stop(0);
        pool.shutdownNow();
    }

    // ---- test controls -----------------------------------------------------------------------------------------

    /** Empty tables (users and relationship types preloaded), counters back to the first numbers, faults cleared. */
    public synchronized void reset() {
        tables.clear();
        counters.clear();
        failNext.clear();
        failAfter.clear();
        failTimes.clear();
        denied.clear();
        requests.clear();
        tokenForms.clear();
        missingJsonHeaders = 0;
        issued.clear();
        delayNext = 0;
        rejectBearer = false;
        noDelete = false;
        faultMessage = null;
        faultDetail = null;
        openFirst = false;
        instanceLike = false;
        instanceCounters.clear();
        for (String u : USERS) {
            ObjectNode n = JSON.createObjectNode();
            n.put("user_name", u);
            n.put("name", u);
            insert("sys_user", n);
        }
        ObjectNode t = JSON.createObjectNode();
        t.put("name", "Depends on::Used by");
        insert("cmdb_rel_type", t);
        ObjectNode g = JSON.createObjectNode();
        g.put("name", CHANGE_GROUP);
        insert("sys_user_group", g);
    }

    /** The error body of the next fault: error.message and error.detail (for refusal-text tests). */
    public synchronized void faultText(String message, String detail) {
        faultMessage = message;
        faultDetail = detail;
    }

    public synchronized void failNext(String table, int status) {
        failNext.put(table, status);
    }

    /** The next call with this method (GET, POST, PATCH) on the table answers the status. */
    public synchronized void failNext(String method, String table, int status) {
        failNext.put(method + " " + table, status);
    }

    /** As failNext(method, table, status), after letting that many such calls pass. */
    public synchronized void failAfter(String method, String table, int status, int after) {
        failNext.put(method + " " + table, status);
        failAfter.put(method + " " + table, after);
    }

    /** As failAfter(method, table, status, after), for that many calls in a row. */
    public synchronized void failAfter(String method, String table, int status, int after, int times) {
        failAfter(method, table, status, after);
        failTimes.put(method + " " + table, times);
    }

    /** Every call on the table answers 403 until reset. */
    public synchronized void deny(String table) {
        denied.add(table);
    }

    /** On: a POST of an incident in state 6, 7 or 8 answers 403 (it must be created open, then updated). */
    public synchronized void openFirst(boolean on) {
        openFirst = on;
    }

    /** On: number prefixes and new-change defaults on POST, the change model's state steps, and a closed incident (7) refuses any update (403 ACL), as on an instance. */
    public synchronized void instanceLike(boolean on) {
        instanceLike = on;
    }

    /** On: DELETE answers 403 and cancelling follows the state models, as for an integration user without admin. */
    public synchronized void noDelete(boolean on) {
        noDelete = on;
    }

    public synchronized void delayNext(long ms) {
        delayNext = ms;
    }

    /** Lifetime (expires_in, seconds) of the tokens issued from now on. */
    public synchronized void tokenLifetime(long seconds) {
        tokenLifetime = seconds;
    }

    /** The client secret the token route accepts (tests that look for it in logs use a distinctive one). */
    public synchronized void clientSecret(String secret) {
        clientSecret = secret;
    }

    /** Every access token issued so far (tests check none was logged). */
    public synchronized List<String> issuedTokens() {
        return List.copyOf(issued);
    }

    /** Table API requests that lacked Accept or Content-Type application/json. */
    public synchronized int missingJsonHeaders() {
        return missingJsonHeaders;
    }

    /** Forgets every issued token (the next Table API call gets 401). */
    public synchronized void revokeTokens() {
        tokens.clear();
    }

    /** While true, every bearer token is refused, new ones too. */
    public synchronized void rejectBearer(boolean on) {
        rejectBearer = on;
    }

    /** Token request forms received, with {@code client_secret} replaced by "***" when present. */
    public synchronized List<Map<String, String>> tokenForms() {
        return List.copyOf(tokenForms);
    }

    /** Requests received, as {@code METHOD path} (path without query). */
    public synchronized List<String> requests() {
        return List.copyOf(requests);
    }

    /** A deep copy of a table's records. */
    public synchronized List<ObjectNode> snapshot(String table) {
        List<ObjectNode> out = new ArrayList<>();
        tables.getOrDefault(table, new LinkedHashMap<>()).values().forEach(n -> out.add(n.deepCopy()));
        return out;
    }

    /** Inserts a record directly (the in-process seed); returns its sys_id. Applies the same defaults as POST. */
    public synchronized String insert(String table, ObjectNode fields) {
        return create(table, fields.deepCopy()).path("sys_id").asText();
    }

    /** Adds one journal row (the in-process seed of past work notes). */
    public synchronized void journal(String table, String sysId, String text, Instant at) {
        ObjectNode j = JSON.createObjectNode();
        j.put("name", table);
        j.put("element", "work_notes");
        j.put("element_id", sysId);
        j.put("value", text);
        j.put("sys_created_on", fmt(at));
        rawInsert("sys_journal_field", j);
    }

    public synchronized int count(String table) {
        return tables.getOrDefault(table, new LinkedHashMap<>()).size();
    }

    // ---- HTTP --------------------------------------------------------------------------------------------------

    private void handle(HttpExchange ex) throws IOException {
        try {
            serve(ex);
        } finally {
            ex.close();
        }
    }

    private void serve(HttpExchange ex) throws IOException {
        try {
            String path = ex.getRequestURI().getPath();
            String method = ex.getRequestMethod();
            long delay;
            synchronized (this) {
                requests.add(method + " " + path);
                delay = delayNext;
                delayNext = 0;
            }
            if (delay > 0) {
                try {
                    Thread.sleep(delay);
                } catch (InterruptedException e) {
                    Thread.currentThread().interrupt();
                }
            }
            if ("/oauth_token.do".equals(path) && "POST".equals(method)) {
                token(ex);
                return;
            }
            if (path.startsWith("/mock/") && "POST".equals(method)) {
                control(ex, path.substring(6), params(ex.getRequestURI().getRawQuery()));
                return;
            }
            if (!path.startsWith(API)) {
                send(ex, 404, error("Invalid URL"));
                return;
            }
            synchronized (this) {
                if (!"application/json".equals(ex.getRequestHeaders().getFirst("Accept"))
                        || !"application/json".equals(ex.getRequestHeaders().getFirst("Content-Type"))) {
                    missingJsonHeaders++;
                }
            }
            if (!authenticated(ex.getRequestHeaders().getFirst("Authorization"))) {
                send(ex, 401, error("User Not Authenticated"));
                return;
            }
            String[] parts = path.substring(API.length()).split("/");
            String table = parts[0];
            String sysId = parts.length > 1 ? parts[1] : null;
            String ciClass = null;
            if (table.startsWith("cmdb_ci_")) {   // a CI class table: the mock keeps every CI in cmdb_ci
                ciClass = table;
                table = "cmdb_ci";
            }
            Integer fault;
            String fMessage;
            String fDetail;
            synchronized (this) {
                String mk = method + " " + table;
                if (failAfter.getOrDefault(mk, 0) > 0 && failNext.containsKey(mk)) {
                    failAfter.merge(mk, -1, Integer::sum);
                    fault = denied.contains(table) ? Integer.valueOf(403) : null;
                } else {
                    failAfter.remove(mk);
                    fault = denied.contains(table) ? Integer.valueOf(403) : failNext.remove(mk);
                    if (fault != null && failTimes.getOrDefault(mk, 1) > 1) {
                        failTimes.merge(mk, -1, Integer::sum);
                        failNext.put(mk, fault);
                    } else {
                        failTimes.remove(mk);
                    }
                }
                if (fault == null) {
                    fault = failNext.remove(table);
                }
                fMessage = fault == null ? null : faultMessage;
                fDetail = fault == null ? null : faultDetail;
                if (fault != null) {
                    faultMessage = null;
                    faultDetail = null;
                }
            }
            if (fault != null) {
                ObjectNode e = error(fMessage != null ? fMessage
                        : fault == 403 ? "Operation Failed: insufficient rights" : "Mock fault " + fault);
                if (fDetail != null) {
                    ((ObjectNode) e.get("error")).put("detail", fDetail);
                }
                send(ex, fault, e);
                return;
            }
            Map<String, String> q = params(ex.getRequestURI().getRawQuery());
            JsonNode body = null;
            if ("POST".equals(method) || "PATCH".equals(method) || "PUT".equals(method)) {
                try (InputStream in = ex.getRequestBody()) {
                    body = JSON.readTree(in);
                }
                if (body == null || !body.isObject()) {
                    send(ex, 400, error("Invalid body"));
                    return;
                }
            }
            if (ciClass != null && body != null && "POST".equals(method) && !body.has("sys_class_name")) {
                ((ObjectNode) body).put("sys_class_name", ciClass);
            }
            route(ex, method, table, sysId, q, (ObjectNode) body);
        } catch (BadQuery e) {
            send(ex, 400, error(e.getMessage()));
        } catch (RuntimeException e) {
            e.printStackTrace();
            send(ex, 500, error("mock failure: " + e));
        }
    }

    private synchronized void route(HttpExchange ex, String method, String table, String sysId, Map<String, String> q,
            ObjectNode body) throws IOException {
        String display = q.getOrDefault("sysparm_display_value", "false");
        String fields = q.get("sysparm_fields");
        switch (method) {
            case "GET" -> {
                if (sysId != null) {
                    ObjectNode r = table(table).get(sysId);
                    if (r == null) {
                        send(ex, 404, error("No Record found"));
                        return;
                    }
                    send(ex, 200, wrap(render(table, r, fields, display)));
                    return;
                }
                List<ObjectNode> rows = query(table, q.getOrDefault("sysparm_query", ""));
                int total = rows.size();
                int offset = intParam(q, "sysparm_offset", 0);
                int limit = intParam(q, "sysparm_limit", 10000);
                ArrayNode result = JSON.createArrayNode();
                for (int i = offset; i < Math.min(total, offset + limit); i++) {
                    result.add(render(table, rows.get(i), fields, display));
                }
                ObjectNode out = JSON.createObjectNode();
                out.set("result", result);
                ex.getResponseHeaders().add("X-Total-Count", Integer.toString(total));
                send(ex, 200, out);
            }
            case "POST" -> {
                if (openFirst && "incident".equals(table) && java.util.Set.of("6", "7", "8").contains(body.path("state").asText())) {
                    ObjectNode e = error("Operation Failed");
                    ((ObjectNode) e.get("error")).put("detail", "mock: an incident is created open, then resolved");
                    send(ex, 403, e);
                    return;
                }
                if (instanceLike && PREFIX.containsKey(table)) {
                    int n = instanceCounters.merge(table, FIRST_NUMBER.get(table) - 99, (a, b) -> a + 2);
                    body.put("number", PREFIX.get(table) + String.format("%07d", n));
                    if ("change_request".equals(table)) {
                        body.put("state", "-5");
                        body.put("type", "normal");
                    }
                }
                send(ex, 201, wrap(render(table, create(table, body), null, display)));
            }
            case "PATCH", "PUT" -> {
                ObjectNode r = table(table).get(sysId);
                if (r == null) {
                    send(ex, 404, error("No Record found"));
                    return;
                }
                if (instanceLike && "change_request".equals(table) && body.has("state")
                        && !stepAllowed(r.path("state").asText(""), body.path("state").asText(""))) {
                    send(ex, 403, error("Operation Failed: Operation against file change_request was aborted by Business Rule"
                            + " Change Model: Check State Transition"));
                    return;
                }
                if (instanceLike && "change_request".equals(table) && "-2".equals(body.path("state").asText(""))
                        && r.path("assignment_group").asText("").isEmpty() && body.path("assignment_group").asText("").isEmpty()) {
                    ObjectNode e = error("Operation Failed");
                    ((ObjectNode) e.get("error")).put("detail", "Data Policy Exception: The following fields are mandatory: Assignment group");
                    send(ex, 403, e);
                    return;
                }
                if (instanceLike && "incident".equals(table) && "7".equals(r.path("state").asText(""))) {
                    send(ex, 403, error("Operation Failed: ACL Exception Update Failed due to security constraints"));
                    return;
                }
                if (noDelete && cancelRefused(table, r, body)) {
                    send(ex, 403, error("Operation Failed: state transition not allowed"));
                    return;
                }
                apply(table, r, body);
                send(ex, 200, wrap(render(table, r, null, display)));
            }
            case "DELETE" -> {
                if (noDelete) {
                    send(ex, 403, error("Operation Failed: insufficient rights"));
                    return;
                }
                if (table(table).remove(sysId) == null) {
                    send(ex, 404, error("No Record found"));
                    return;
                }
                send(ex, 204, null);
            }
            default -> send(ex, 405, error("Method not allowed"));
        }
    }

    /** The change model: the same state, one step forward, or Canceled (4). */
    static boolean stepAllowed(String from, String to) {
        if (to.equals(from) || "4".equals(to)) {
            return true;
        }
        int i = CHANGE_MODEL.indexOf(from);
        return i >= 0 && i + 1 < CHANGE_MODEL.size() && CHANGE_MODEL.get(i + 1).equals(to);
    }

    /** Cancelled (incident 8, change 4) asked from a state the state model does not allow it from. */
    private static boolean cancelRefused(String table, ObjectNode r, ObjectNode body) {
        String to = body.path("state").asText("");
        String from = r.path("state").asText("");
        return switch (table) {
            case "incident" -> "8".equals(to) && !Set.of("1", "2", "3", "8").contains(from);
            case "change_request" -> "4".equals(to) && "3".equals(from);
            default -> false;
        };
    }

    /**
     * Test controls over HTTP (no authentication: the mock is test-only), for code that runs in another class
     * loader such as a Quarkus test: {@code reseed}, {@code foreign}, {@code fail?table=&status=} (with method= and after=n: after n such calls), {@code deny?table=},
     * {@code nodelete?on=}, {@code revoke}, {@code reject?on=}, {@code snapshot?table=}, {@code requests}.
     */
    private void control(HttpExchange ex, String action, Map<String, String> q) throws IOException {
        JsonNode out = JSON.createObjectNode();
        switch (action) {
            case "reseed" -> {
                synchronized (this) {
                    reset();
                    MockSeed.load(this);
                }
            }
            case "foreign" -> MockSeed.foreign(this);
            case "fail" -> {
                if (q.containsKey("after")) {
                    failAfter(q.get("method"), q.get("table"), Integer.parseInt(q.get("status")),
                            Integer.parseInt(q.get("after")));
                } else if (q.containsKey("method")) {
                    failNext(q.get("method"), q.get("table"), Integer.parseInt(q.get("status")));
                } else {
                    failNext(q.get("table"), Integer.parseInt(q.get("status")));
                }
            }
            case "deny" -> deny(q.get("table"));
            case "nodelete" -> noDelete(Boolean.parseBoolean(q.get("on")));
            case "openfirst" -> openFirst(Boolean.parseBoolean(q.get("on")));
            case "instancelike" -> instanceLike(Boolean.parseBoolean(q.get("on")));
            case "admin" -> {
                // [{"sys_id":..., "fields":{...}}]: set as given, no rule (an admin background script, setWorkflow(false))
                JsonNode updates;
                try (InputStream in = ex.getRequestBody()) {
                    updates = JSON.readTree(in);
                }
                synchronized (this) {
                    for (JsonNode u : updates) {
                        ObjectNode r = table(q.get("table")).get(u.path("sys_id").asText());
                        if (r == null) {
                            send(ex, 404, error("No Record found " + u.path("sys_id").asText()));
                            return;
                        }
                        // a number is unique per table, as on the instance: an update that would duplicate one is refused
                        String num = u.path("fields").path("number").asText(null);
                        if (num != null && table(q.get("table")).values().stream()
                                .anyMatch(o -> o != r && num.equals(o.path("number").asText()))) {
                            send(ex, 409, error("Unique key violation: number " + num));
                            return;
                        }
                        u.path("fields").fields().forEachRemaining(e -> r.put(e.getKey(), e.getValue().asText()));
                    }
                }
            }
            case "revoke" -> revokeTokens();
            case "reject" -> rejectBearer(Boolean.parseBoolean(q.get("on")));
            case "snapshot" -> out = JSON.valueToTree(snapshot(q.get("table")));
            case "requests" -> out = JSON.valueToTree(requests());
            default -> {
                send(ex, 404, error("unknown control " + action));
                return;
            }
        }
        send(ex, 200, out);
    }

    private void token(HttpExchange ex) throws IOException {
        String raw;
        try (InputStream in = ex.getRequestBody()) {
            raw = new String(in.readAllBytes(), StandardCharsets.UTF_8);
        }
        Map<String, String> form = params(raw);
        Map<String, String> kept = new LinkedHashMap<>(form);
        if (kept.containsKey("client_secret")) {
            kept.put("client_secret", "***");
        }
        String token;
        long life;
        synchronized (this) {
            tokenForms.add(kept);
            if (!"client_credentials".equals(form.get("grant_type"))) {
                ObjectNode e = JSON.createObjectNode();
                e.put("error", "unsupported_grant_type");
                send(ex, 400, e);
                return;
            }
            if (!CLIENT_ID.equals(form.get("client_id")) || !clientSecret.equals(form.get("client_secret"))) {
                ObjectNode e = JSON.createObjectNode();
                e.put("error", "access_denied");
                e.put("error_description", "access_denied");
                send(ex, 401, e);
                return;
            }
            token = HexFormat.of().formatHex(bytes(24));
            life = tokenLifetime;
            tokens.put(token, Instant.now().plusSeconds(life));
            issued.add(token);
        }
        ObjectNode out = JSON.createObjectNode();
        out.put("access_token", token);
        form.computeIfPresent("scope", (k, v) -> {
            out.put("scope", v);
            return v;
        });
        out.put("token_type", "Bearer");
        out.put("expires_in", life);
        send(ex, 200, out);
    }

    private synchronized boolean authenticated(String header) {
        if (header == null) {
            return false;
        }
        if (header.startsWith("Bearer ")) {
            Instant until = tokens.get(header.substring(7));
            return !rejectBearer && until != null && until.isAfter(Instant.now());
        }
        if (header.startsWith("Basic ")) {
            String pair = new String(Base64.getDecoder().decode(header.substring(6)), StandardCharsets.UTF_8);
            return (USER + ":" + PASSWORD).equals(pair);
        }
        return false;
    }

    // ---- records -----------------------------------------------------------------------------------------------

    private LinkedHashMap<String, ObjectNode> table(String name) {
        return tables.computeIfAbsent(name, k -> new LinkedHashMap<>());
    }

    private ObjectNode create(String table, ObjectNode body) {
        ObjectNode r = JSON.createObjectNode();
        String sysId = body.path("sys_id").asText("");
        r.put("sys_id", sysId.isEmpty() ? HexFormat.of().formatHex(bytes(16)) : sysId);
        r.put("seq", Long.toString(++seq));
        String now = fmt(Instant.now());
        r.put("sys_created_on", now);
        r.put("sys_updated_on", now);
        switch (table) {
            case "incident" -> {
                r.put("state", "1");
                r.put("opened_at", now);
            }
            case "change_request" -> {
                r.put("state", "-5");
                r.put("approval", "not requested");
            }
            case "kb_knowledge" -> r.put("workflow_state", "draft");
            case "sysapproval_approver" -> r.put("state", "requested");
            default -> {
            }
        }
        if (PREFIX.containsKey(table) && body.path("number").asText("").isEmpty()) {
            int n = counters.merge(table, FIRST_NUMBER.get(table), (a, b) -> a + 1);
            r.put("number", PREFIX.get(table) + String.format("%07d", n));
        }
        apply(table, r, body);
        table(table).put(r.path("sys_id").asText(), r);
        return r;
    }

    private void rawInsert(String table, ObjectNode r) {
        r.put("sys_id", HexFormat.of().formatHex(bytes(16)));
        r.put("seq", Long.toString(++seq));
        table(table).put(r.path("sys_id").asText(), r);
    }

    private void apply(String table, ObjectNode r, ObjectNode body) {
        body.fields().forEachRemaining(e -> {
            String f = e.getKey();
            String v = e.getValue().isNull() ? "" : e.getValue().asText();
            if ("work_notes".equals(f) || "comments".equals(f)) {
                if (!v.isBlank()) {
                    ObjectNode j = JSON.createObjectNode();
                    j.put("name", table);
                    j.put("element", f);
                    j.put("element_id", r.path("sys_id").asText());
                    j.put("value", v);
                    j.put("sys_created_on", fmt(Instant.now()));
                    rawInsert("sys_journal_field", j);
                }
            } else if (!"sys_id".equals(f)) {
                r.put(f, v);
            }
        });
        if ("incident".equals(table) && (body.has("impact") || body.has("urgency"))) {
            r.put("priority", Integer.toString(priority(r.path("impact").asInt(3), r.path("urgency").asInt(3))));
        }
        r.put("sys_updated_on", fmt(Instant.now()));
    }

    /** The out-of-box priority lookup (impact x urgency). */
    static int priority(int impact, int urgency) {
        int[][] lookup = {{1, 2, 3}, {2, 3, 4}, {3, 4, 5}};
        return lookup[Math.max(1, Math.min(3, impact)) - 1][Math.max(1, Math.min(3, urgency)) - 1];
    }

    private ObjectNode render(String table, ObjectNode r, String fields, String display) {
        ObjectNode out = JSON.createObjectNode();
        List<String> names = new ArrayList<>();
        if (fields == null || fields.isBlank()) {
            r.fieldNames().forEachRemaining(names::add);
            names.remove("seq");
        } else {
            for (String f : fields.split(",")) {
                names.add(f.trim());
            }
        }
        for (String f : names) {
            String value = r.path(f).asText("");
            String shown = displayOf(table, f, value);
            switch (display) {
                case "true" -> out.put(f, shown);
                case "all" -> {
                    ObjectNode pair = JSON.createObjectNode();
                    pair.put("display_value", shown);
                    pair.put("value", value);
                    out.set(f, pair);
                }
                default -> out.put(f, value);
            }
        }
        return out;
    }

    private String displayOf(String table, String field, String value) {
        String ref = REFS.getOrDefault(table, Map.of()).get(field);
        if (ref == null || value.isEmpty()) {
            return value;
        }
        ObjectNode target = table(ref).get(value);
        return target == null ? "" : target.path(DISPLAY.getOrDefault(ref, "name")).asText("");
    }

    // ---- queries -----------------------------------------------------------------------------------------------

    static final class BadQuery extends RuntimeException {
        BadQuery(String m) {
            super(m);
        }
    }

    private List<ObjectNode> query(String table, String encoded) {
        List<Predicate<ObjectNode>> filters = new ArrayList<>();
        List<Comparator<ObjectNode>> order = new ArrayList<>();
        for (String term : split(encoded)) {
            if (term.isEmpty()) {
                continue;
            }
            if (!term.startsWith("ORDERBY") && (term.startsWith("OR") || term.startsWith("NQ"))) {
                throw new BadQuery("mock refuses OR queries: " + term);
            }
            if (term.startsWith("ORDERBYDESC")) {
                String f = term.substring(11);
                order.add(Comparator.comparing((ObjectNode n) -> field(table, n, f))
                        .thenComparing(n -> Long.parseLong(n.path("seq").asText("0"))).reversed());
                continue;
            }
            if (term.startsWith("ORDERBY")) {
                String f = term.substring(7);
                order.add(Comparator.comparing((ObjectNode n) -> field(table, n, f)));
                continue;
            }
            filters.add(predicate(table, term));
        }
        List<ObjectNode> rows = new ArrayList<>();
        for (ObjectNode n : table(table).values()) {
            if (filters.stream().allMatch(p -> p.test(n))) {
                rows.add(n);
            }
        }
        if (!order.isEmpty()) {
            Comparator<ObjectNode> c = order.get(0);
            for (int i = 1; i < order.size(); i++) {
                c = c.thenComparing(order.get(i));
            }
            rows.sort(c);
        }
        return rows;
    }

    /** Splits on {@code ^}, keeping {@code ^^} as a literal caret. */
    static List<String> split(String q) {
        List<String> out = new ArrayList<>();
        StringBuilder cur = new StringBuilder();
        for (int i = 0; i < q.length(); i++) {
            char c = q.charAt(i);
            if (c == '^') {
                if (i + 1 < q.length() && q.charAt(i + 1) == '^') {
                    cur.append('^');
                    i++;
                } else {
                    out.add(cur.toString());
                    cur.setLength(0);
                }
            } else {
                cur.append(c);
            }
        }
        out.add(cur.toString());
        return out;
    }

    private Predicate<ObjectNode> predicate(String table, String term) {
        int i = 0;
        while (i < term.length() && (Character.isLowerCase(term.charAt(i)) || Character.isDigit(term.charAt(i)) || term.charAt(i) == '_'
                || term.charAt(i) == '.')) {
            i++;
        }
        String f = term.substring(0, i);
        String rest = term.substring(i);
        if (f.isEmpty()) {
            throw new BadQuery("bad query term: " + term);
        }
        if (rest.equals("ISEMPTY")) {
            return n -> field(table, n, f).isEmpty();
        }
        if (rest.equals("ISNOTEMPTY")) {
            return n -> !field(table, n, f).isEmpty();
        }
        if (rest.startsWith("NOT IN")) {
            List<String> vs = List.of(rest.substring(6).split(","));
            return n -> !vs.contains(field(table, n, f));
        }
        if (rest.startsWith("IN")) {
            List<String> vs = List.of(rest.substring(2).split(","));
            return n -> vs.contains(field(table, n, f));
        }
        if (rest.startsWith("LIKE")) {
            String v = rest.substring(4).toLowerCase(Locale.ROOT);
            return n -> field(table, n, f).toLowerCase(Locale.ROOT).contains(v);
        }
        if (rest.startsWith("!=")) {
            String v = rest.substring(2);
            return n -> !field(table, n, f).equalsIgnoreCase(v);
        }
        if (rest.startsWith(">=")) {
            String v = rest.substring(2);
            return n -> !field(table, n, f).isEmpty() && field(table, n, f).compareTo(v) >= 0;
        }
        if (rest.startsWith("<=")) {
            String v = rest.substring(2);
            return n -> !field(table, n, f).isEmpty() && field(table, n, f).compareTo(v) <= 0;
        }
        if (rest.startsWith("=")) {
            String v = rest.substring(1);
            return n -> field(table, n, f).equalsIgnoreCase(v);
        }
        throw new BadQuery("unsupported operator in: " + term);
    }

    /** A field's value; {@code ref.field} dot-walks one reference. */
    private String field(String table, ObjectNode n, String f) {
        int dot = f.indexOf('.');
        if (dot < 0) {
            return n.path(f).asText("");
        }
        String ref = REFS.getOrDefault(table, Map.of()).get(f.substring(0, dot));
        ObjectNode target = ref == null ? null : table(ref).get(n.path(f.substring(0, dot)).asText(""));
        return target == null ? "" : target.path(f.substring(dot + 1)).asText("");
    }

    // ---- helpers -----------------------------------------------------------------------------------------------

    static String fmt(Instant t) {
        return TIME.format(LocalDateTime.ofInstant(t, ZoneOffset.UTC));
    }

    private static byte[] bytes(int n) {
        byte[] b = new byte[n];
        RANDOM.nextBytes(b);
        return b;
    }

    private static int intParam(Map<String, String> q, String name, int dflt) {
        try {
            return q.containsKey(name) ? Integer.parseInt(q.get(name)) : dflt;
        } catch (NumberFormatException e) {
            return dflt;
        }
    }

    private static Map<String, String> params(String raw) {
        Map<String, String> out = new LinkedHashMap<>();
        if (raw == null || raw.isEmpty()) {
            return out;
        }
        for (String pair : raw.split("&")) {
            int eq = pair.indexOf('=');
            String k = URLDecoder.decode(eq < 0 ? pair : pair.substring(0, eq), StandardCharsets.UTF_8);
            String v = eq < 0 ? "" : URLDecoder.decode(pair.substring(eq + 1), StandardCharsets.UTF_8);
            out.put(k, v);
        }
        return out;
    }

    private static ObjectNode wrap(ObjectNode result) {
        ObjectNode out = JSON.createObjectNode();
        out.set("result", result);
        return out;
    }

    private static ObjectNode error(String message) {
        ObjectNode out = JSON.createObjectNode();
        ObjectNode e = out.putObject("error");
        e.put("message", message);
        e.putNull("detail");
        out.put("status", "failure");
        return out;
    }

    private static void send(HttpExchange ex, int status, JsonNode body) throws IOException {
        if (body == null) {
            ex.sendResponseHeaders(status, -1);
            return;
        }
        byte[] bytes = JSON.writeValueAsBytes(body);
        ex.getResponseHeaders().set("Content-Type", "application/json");
        ex.sendResponseHeaders(status, bytes.length);
        try (OutputStream out = ex.getResponseBody()) {
            out.write(bytes);
        }
    }

    /**
     * Serves the mock on 127.0.0.1 (default port 18080) until killed; {@code --foreign} preloads untagged records,
     * {@code --no-delete} starts with {@link #noDelete(boolean)} on.
     */
    public static void main(String[] args) throws InterruptedException {
        int port = 18080;
        boolean foreign = false;
        boolean noDelete = false;
        for (String a : args) {
            if ("--foreign".equals(a)) {
                foreign = true;
            } else if ("--no-delete".equals(a)) {
                noDelete = true;
            } else {
                port = Integer.parseInt(a);
            }
        }
        SnMock m = start(port);
        if (foreign) {
            MockSeed.foreign(m);
        }
        m.noDelete(noDelete);
        System.out.println("sn-mock listening on " + m.url());
        Thread.currentThread().join();
    }
}
