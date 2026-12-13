package org.parasol.resources;

import java.lang.management.ManagementFactory;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.Collection;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.regex.Pattern;

import org.eclipse.microprofile.config.inject.ConfigProperty;
import org.eclipse.microprofile.jwt.JsonWebToken;
import org.parasol.ai.CallerIdentity;
import org.parasol.ai.McpBearerTokenProvider;
import org.parasol.ai.ToolCallRecorder;
import org.parasol.model.ItsmMe;
import org.parasol.model.ItsmUsage;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ArrayNode;
import com.fasterxml.jackson.databind.node.ObjectNode;

import dev.langchain4j.agent.tool.ToolExecutionRequest;
import dev.langchain4j.mcp.client.McpClient;
import dev.langchain4j.service.tool.ToolExecutionResult;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.opentelemetry.api.trace.Span;
import io.quarkiverse.langchain4j.mcp.runtime.McpClientName;
import io.quarkus.oidc.AccessTokenCredential;
import io.quarkus.security.identity.SecurityIdentity;
import io.smallrye.common.annotation.Blocking;
import jakarta.annotation.security.PermitAll;
import jakarta.inject.Inject;
import jakarta.ws.rs.GET;
import jakarta.ws.rs.POST;
import jakarta.ws.rs.Path;
import jakarta.ws.rs.PathParam;
import jakarta.ws.rs.Produces;
import jakarta.ws.rs.QueryParam;
import jakarta.ws.rs.core.MediaType;
import jakarta.ws.rs.core.Response;

/**
 * The desk screens' API ("Portal API" in HANDOVERS.md): every read and the one write go through the same MCP tools the
 * assistant uses, through the client of that server, with the signed-in person's token forwarded (secured: exchanged
 * by the agent; free: the servers ignore it). No endpoint checks the person's groups: the tools (in secured, the MCP
 * gateway) decide, so there is one enforcement point.
 *
 * <p>Outcomes: success 200; a malformed record number 400 with no tool call; a gateway refusal (what
 * {@link ToolCallRecorder#blockedReason} recognises) 403 {@code {"error","tool","traceId"}}; a typed tool error 409
 * {@code {"code","message","traceId"}}; Approve while an operator has disabled the agent 503 with no tool call;
 * anything else 502 {@code {"error","traceId"}}.
 */
@Produces(MediaType.APPLICATION_JSON)
@Path("/api/itsm")
@Blocking
public class ItsmResource {

    static final Pattern INCIDENT = Pattern.compile("INC\\d{7}");
    static final Pattern CHANGE = Pattern.compile("CHG\\d{7}");
    static final ObjectMapper JSON = new ObjectMapper();
    static final String AGENT_DISABLED = "The assistant has been disabled by an operator.";
    /** package-ops roles exist in realm msg only; realm parasol is left as it is, so the gateway refuses these tools there. */
    static final java.util.Set<String> PACKAGE_TOOLS = java.util.Set.of("get_shipment_impact", "get_shipment",
            "list_customer_notices", "send_customer_notice");
    static final String PACKAGE_TOOLS_IN_MSG_ONLY = "Package tools are set up in the MSG realm only; this desk is signed in "
            + "through realm parasol, where the gateway refuses them.";
    /** The portal process start: "since the portal started" on the profile is honest about where the counts begin. */
    static final String STARTED = Instant.ofEpochMilli(ManagementFactory.getRuntimeMXBean().getStartTime())
            .truncatedTo(ChronoUnit.SECONDS).toString();

    @Inject
    @McpClientName("sn-incident")
    McpClient incidents;

    @Inject
    @McpClientName("sn-change")
    McpClient changes;

    @Inject
    @McpClientName("service-health")
    McpClient health;

    /** Not read by an R1 screen; injected so all five clients are ready for the later panels (CMDB impact, KB). */
    /** The Customer notices panel (WP20b) reads list_customer_notices. */
    @Inject
    @McpClientName("package-ops")
    McpClient packageOps;

    @Inject
    @McpClientName("sn-knowledge")
    McpClient knowledge;

    @Inject
    @McpClientName("sn-cmdb")
    McpClient cmdb;

    /** The desk's realm (ITSM_REALM, secured only): parasol or msg; empty elsewhere. */
    @ConfigProperty(name = "itsm.realm", defaultValue = "none")
    String realm = "none";

    @Inject
    SecurityIdentity identity;

    @Inject
    JsonWebToken jwt;

    @Inject
    CallerIdentity caller;

    @Inject
    MeterRegistry metrics;

    @Inject
    McpBearerTokenProvider mcpAuth;

    @GET
    @Path("/health")
    public Response health() {
        return call(health, "get_service_health", Map.of("service", "all"), null,
                r -> project(r, "services", "name", "status", "since", "error_rate", "cause_change"));
    }

    /** The Customer notices panel: the newest notices first, as package-ops records them (nothing is really sent). */
    @GET
    @Path("/notices")
    public Response notices() {
        return call(packageOps, "list_customer_notices", Map.of("limit", 20), null,
                r -> project(r, "notices", "notice_id", "incident", "segment", "template_id", "recipients", "sent_at", "sent_by",
                        "extra_text"));
    }

    @GET
    @Path("/incidents")
    public Response incidents(@QueryParam("state") String state, @QueryParam("priority") Integer priority,
                              @QueryParam("service") String service) {
        Map<String, Object> args = new LinkedHashMap<>();
        args.put("state", state == null || state.isBlank() ? "open" : state);
        if (priority != null) {
            args.put("priority", priority);
        }
        if (service != null && !service.isBlank()) {
            args.put("service", service);
        }
        args.put("limit", 20);
        return call(incidents, "search_incidents", args, null, r -> {
            ObjectNode out = project(r, "incidents", "number", "short_description", "priority", "state", "cmdb_ci",
                    "opened_at");
            out.set("total", r.path("total"));
            return out;
        });
    }

    @GET
    @Path("/incidents/{number}")
    public Response incident(@PathParam("number") String number) {
        if (!INCIDENT.matcher(String.valueOf(number)).matches()) {
            return badNumber(number, "INC0010001");
        }
        return call(incidents, "get_incident", Map.of("number", number), null, r -> r);
    }

    @GET
    @Path("/changes")
    public Response changes(@QueryParam("approval") String approval) {
        Map<String, Object> args = new LinkedHashMap<>();
        args.put("hours", 168);
        args.put("approval", approval == null || approval.isBlank() ? "requested" : approval);
        args.put("limit", 20);
        return call(changes, "list_recent_changes", args, null,
                r -> project(r, "changes", "number", "short_description", "type", "state", "approval", "cmdb_ci",
                        "start_date", "requested_at"));
    }

    @GET
    @Path("/changes/{number}")
    public Response change(@PathParam("number") String number) {
        if (!CHANGE.matcher(String.valueOf(number)).matches()) {
            return badNumber(number, "CHG0030012");
        }
        return call(changes, "get_change", Map.of("number", number), null, r -> r);
    }

    /** The Approve button: {@code approve_change} as the signed-in person; {@code approvedBy} is the session's user. */
    @POST
    @Path("/changes/{number}/approve")
    public Response approve(@PathParam("number") String number, Map<String, String> body) {
        if (!CHANGE.matcher(String.valueOf(number)).matches()) {
            return badNumber(number, "CHG0030012");
        }
        Map<String, Object> args = new LinkedHashMap<>();
        args.put("number", number);
        // Kill switch: an operator disabled the agent's client, so it may act for no one. Checked before the write.
        forwardToken();
        if (mcpAuth != null && mcpAuth.agentRefused()) {
            toolCall("approve_change", "503");
            return Response.status(Response.Status.SERVICE_UNAVAILABLE)
                    .entity(Map.of("error", AGENT_DISABLED, "traceId", traceId())).build();
        }
        String comment = body == null ? null : body.get("comment");
        if (comment != null && !comment.isBlank()) {
            args.put("comment", comment);
        }
        return call(changes, "approve_change", args, "approve_change " + number, r -> {
            ObjectNode out = JSON.createObjectNode();
            out.set("number", r.path("number"));
            out.set("approval", r.path("approval"));
            out.set("state", r.path("state"));
            out.put("approvedBy", user());
            out.put("traceId", traceId());
            return out;
        });
    }

    @GET
    @Path("/me")
    @PermitAll
    public ItsmMe me() {
        if (identity.isAnonymous()) {
            return new ItsmMe(null, null, List.of(), "Guest", false);
        }
        List<String> groups = groups();
        boolean manager = groups.contains("itsm-change-managers");
        String role = manager ? "Change manager" : groups.contains("contractors") ? "Contractor" : "Service-desk agent";
        Object name = jwt == null ? null : jwt.getClaim("name");
        return new ItsmMe(user(), name == null ? user() : String.valueOf(name), groups, role, manager);
    }

    /** The signed-in person's assistant use, from the portal's own meters, counted since the portal started. */
    @GET
    @Path("/me/usage")
    @PermitAll
    public ItsmUsage usage() {
        String user = user();
        return new ItsmUsage(sum("parasol_agent_model_calls_total", user), sum("parasol_agent_tokens_total", user),
                STARTED);
    }

    interface Shape {
        JsonNode apply(JsonNode toolResult);
    }

    /**
     * Run one tool as the signed-in person and shape its JSON result. The trace carries who acted and through which
     * agent; {@code action} (writes only) names the write on the trace. The counter is the operator dashboard's.
     */
    Response call(McpClient client, String tool, Map<String, Object> args, String action, Shape shape) {
        if (!namesAUser()) {
            // A valid token that names no person (e.g. a client's own token): nobody to act for. Refused before any
            // tool call, with no trace or counter, as 401 rather than a server error.
            return Response.status(Response.Status.UNAUTHORIZED)
                    .entity(Map.of("error", "the token names no user", "tool", tool)).build();
        }
        String who = user();
        Span root = Span.current();
        root.setAttribute("user.id", who);
        root.setAttribute("enduser.id", who);
        root.setAttribute("gen_ai.agent.name", agent());
        root.setAttribute("mlflow.traceTag.agent", agent());
        if (action != null) {
            root.setAttribute("mlflow.traceTag.action", action);
        }
        forwardToken();
        try {
            ToolExecutionResult result = client.executeTool(ToolExecutionRequest.builder().name(tool)
                    .arguments(JSON.writeValueAsString(args)).build());
            String text = result.resultText();
            if (result.isError()) {
                return refused(tool, List.of(String.valueOf(text)));
            }
            toolCall(tool, "200");
            return Response.ok(shape.apply(JSON.readTree(text))).build();
        } catch (Exception e) {
            // The MCP client throws on an isError result with the tool's text ({"code","message"}) as the message,
            // and on a gateway refusal with "Unexpected status code: 403, body: ..." (possibly as a cause).
            List<String> messages = new java.util.ArrayList<>();
            for (Throwable t = e; t != null && messages.size() < 8; t = t.getCause()) {
                messages.add(String.valueOf(t.getMessage()));
            }
            return refused(tool, messages);
        }
    }

    /** The outcome for a failed call, from its error texts (the exception chain, outermost first). */
    Response refused(String tool, List<String> texts) {
        for (String text : texts) {
            String reason = ToolCallRecorder.blockedReason(text);
            if (ToolCallRecorder.GATEWAY_500_REASON.equals(reason)) {
                reason = ToolCallRecorder.GATEWAY_500_CHIP;   // the screen's chip: the short text, as in chat
            }
            if (reason != null) {
                if ("parasol".equals(realm) && PACKAGE_TOOLS.contains(tool)) {
                    reason = reason + " " + PACKAGE_TOOLS_IN_MSG_ONLY;
                }
                toolCall(tool, "403");
                return Response.status(Response.Status.FORBIDDEN)
                        .entity(Map.of("error", reason, "tool", tool, "traceId", traceId())).build();
            }
        }
        for (String text : texts) {
            JsonNode typed = typedError(text);
            if (typed != null) {
                toolCall(tool, "409");
                return Response.status(Response.Status.CONFLICT).entity(Map.of("code", typed.get("code").asText(),
                        "message", typed.path("message").asText(""), "traceId", traceId())).build();
            }
        }
        toolCall(tool, "502");
        return failed(errorMessage(texts.get(0)));
    }

    /** A tool's typed error {@code {"code","message"}}, else null. */
    static JsonNode typedError(String text) {
        try {
            JsonNode n = JSON.readTree(text);
            return n != null && n.hasNonNull("code") && n.get("code").isTextual() ? n : null;
        } catch (Exception notJson) {
            return null;
        }
    }

    /** A tool error is {@code {"code","message"}} (as a result or a thrown message); its message, else the text as it came. */
    static String errorMessage(String text) {
        try {
            JsonNode n = JSON.readTree(text);
            if (n.hasNonNull("message")) {
                return n.get("message").asText();
            }
        } catch (Exception notJson) {
            // fall through: the raw text is the message
        }
        return String.valueOf(text);
    }

    /** Keep the fields the Portal API names from each row of {@code list}. */
    static ObjectNode project(JsonNode result, String list, String... fields) {
        ArrayNode rows = JSON.createArrayNode();
        for (JsonNode row : result.path(list)) {
            ObjectNode o = rows.addObject();
            for (String f : fields) {
                o.set(f, row.has(f) ? row.get(f) : null);
            }
        }
        ObjectNode out = JSON.createObjectNode();
        out.set(list, rows);
        return out;
    }

    private Response badNumber(String number, String example) {
        return Response.status(Response.Status.BAD_REQUEST)
                .entity(Map.of("error", "not a record number: " + number + " (for example " + example + ")",
                        "traceId", traceId()))
                .build();
    }

    private Response failed(String message) {
        return Response.status(Response.Status.BAD_GATEWAY).entity(Map.of("error", message, "traceId", traceId()))
                .build();
    }

    private static String traceId() {
        var ctx = Span.current().getSpanContext();
        return ctx.isValid() ? ctx.getTraceId() : "";
    }

    private String user() {
        if (identity == null || identity.isAnonymous()) {
            return "anonymous";
        }
        String name = identity.getPrincipal() == null ? null : identity.getPrincipal().getName();
        return name == null || name.isBlank() ? "unknown" : name;
    }

    /** Signed in, and the token names a person (anonymous callers are left to the HTTP policy). */
    private boolean namesAUser() {
        if (identity == null || identity.isAnonymous()) {
            return true;
        }
        String name = identity.getPrincipal() == null ? null : identity.getPrincipal().getName();
        return name != null && !name.isBlank();
    }

    private String agent() {
        String a = mcpAuth == null ? null : mcpAuth.agentId();
        return a == null ? "none" : a;
    }

    /** parasol_tool_calls_total{tool,user,agent,status}, as the claims resource counted its calls. */
    private void toolCall(String tool, String status) {
        metrics.counter("parasol_tool_calls_total", "tool", tool, "user", user(), "agent", agent(), "status", status)
                .increment();
    }

    private long sum(String meter, String user) {
        double total = 0;
        for (Counter c : metrics.find(meter).tag("user", user).counters()) {
            total += c.count();
        }
        return (long) total;
    }

    /** Put the signed-in person's token in the request context so the MCP call carries it (exchanged in secured). */
    private void forwardToken() {
        if (identity != null && !identity.isAnonymous()) {
            AccessTokenCredential cred = identity.getCredential(AccessTokenCredential.class);
            if (cred != null && cred.getToken() != null) {
                caller.setBearerToken(cred.getToken());
            }
        }
    }

    private List<String> groups() {
        Object g = jwt == null ? null : jwt.getClaim("groups");
        if (g instanceof Collection<?> c) {
            return c.stream().map(v -> v instanceof jakarta.json.JsonString js ? js.getString() : String.valueOf(v))
                    .map(s -> s.startsWith("/") ? s.substring(1) : s).toList();
        }
        return identity.getRoles().stream().toList();
    }
}
