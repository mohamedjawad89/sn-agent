package org.parasol;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import java.security.Principal;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Set;

import org.eclipse.microprofile.jwt.JsonWebToken;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.parasol.ai.CallerIdentity;
import org.parasol.ai.McpBearerTokenProvider;
import org.parasol.model.ItsmMe;
import org.parasol.model.ItsmUsage;
import org.parasol.resources.ItsmResource;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import dev.langchain4j.agent.tool.ToolExecutionRequest;
import dev.langchain4j.mcp.client.McpClient;
import dev.langchain4j.service.tool.ToolExecutionResult;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import io.quarkus.oidc.AccessTokenCredential;
import io.quarkus.security.identity.SecurityIdentity;
import jakarta.ws.rs.core.Response;

/** WP6: the desk API over fake MCP clients and a fake signed-in person; R1 outcomes (200, 400, 502). */
class ItsmResourceTest {

    static final ObjectMapper JSON = new ObjectMapper();

    McpClient incidents = mock(McpClient.class);
    McpClient changes = mock(McpClient.class);
    McpClient health = mock(McpClient.class);
    McpClient packageOps = mock(McpClient.class);
    SecurityIdentity identity = mock(SecurityIdentity.class);
    JsonWebToken jwt = mock(JsonWebToken.class);
    CallerIdentity caller = mock(CallerIdentity.class);
    SimpleMeterRegistry metrics = new SimpleMeterRegistry();
    McpBearerTokenProvider mcpAuth = mock(McpBearerTokenProvider.class);
    List<ToolExecutionRequest> calls = new ArrayList<>();
    ItsmResource api;

    @BeforeEach
    void setUp() {
        signIn("lena", "Lena Brandt", List.of("/itsm-readers", "/itsm-agents"));
        api = new ItsmResource();
        Map<String, Object> wiring = Map.of("incidents", incidents, "changes", changes, "health", health, "packageOps", packageOps,
                "identity", identity, "jwt", jwt, "caller", caller, "metrics", metrics,
                "mcpAuth", mcpAuth);
        wiring.forEach((field, value) -> {   // what CDI injects into the package-private fields
            try {
                java.lang.reflect.Field f = ItsmResource.class.getDeclaredField(field);
                f.setAccessible(true);
                f.set(api, value);
            } catch (ReflectiveOperationException e) {
                throw new IllegalStateException(e);
            }
        });
    }

    void signIn(String user, String name, List<String> groups) {
        Principal p = () -> user;
        when(identity.isAnonymous()).thenReturn(false);
        when(identity.getPrincipal()).thenReturn(p);
        when(identity.getRoles()).thenReturn(Set.of());
        AccessTokenCredential cred = mock(AccessTokenCredential.class);
        when(cred.getToken()).thenReturn("token-of-" + user);
        when(identity.getCredential(AccessTokenCredential.class)).thenReturn(cred);
        when(jwt.getClaim("name")).thenReturn(name);
        when(jwt.getClaim("groups")).thenReturn(groups);
    }

    void answers(McpClient client, String json, boolean error) {
        when(client.executeTool(any(ToolExecutionRequest.class))).thenAnswer(inv -> {
            calls.add(inv.getArgument(0));
            return ToolExecutionResult.builder().resultText(json).isError(error).build();
        });
    }

    static JsonNode body(Response r) {
        return JSON.valueToTree(r.getEntity());
    }

    static JsonNode args(ToolExecutionRequest req) throws Exception {
        return JSON.readTree(req.arguments());
    }

    @Test
    void healthCallsGetServiceHealthForAllAndKeepsTheApiFields() throws Exception {
        answers(health, "{\"services\":[{\"name\":\"package-tracking\",\"status\":\"degraded\",\"since\":\"2026-12-17T13:25:00Z\","
                + "\"error_rate\":0.18,\"cause_change\":\"CHG0030012\",\"extra\":1}]}", false);
        Response r = api.health();
        assertEquals(200, r.getStatus());
        assertEquals("get_service_health", calls.get(0).name());
        assertEquals("all", args(calls.get(0)).get("service").asText());
        JsonNode s = body(r).get("services").get(0);
        assertEquals("degraded", s.get("status").asText());
        assertEquals("CHG0030012", s.get("cause_change").asText());
        assertFalse(s.has("extra"));
        verify(caller).setBearerToken("token-of-lena");   // forwardToken() before the call
    }

    @Test
    void noticesComeFromListCustomerNoticesNewestFirstWithThePanelFields() throws Exception {
        answers(packageOps, "{\"notices\":[{\"notice_id\":\"NTC0000102\",\"incident\":\"INC0010001\",\"segment\":\"affected:package-tracking\","
                + "\"template_id\":\"TRACKING_DELAY\",\"recipients\":1240,\"sent_at\":\"2026-12-17T14:00:00Z\","
                + "\"sent_by\":\"user=omar agent=desk-assistant\",\"extra_text\":null,\"extra\":1},{\"notice_id\":\"NTC0000100\"}]}", false);
        Response r = api.notices();
        assertEquals(200, r.getStatus());
        assertEquals("list_customer_notices", calls.get(0).name());
        assertEquals(20, args(calls.get(0)).get("limit").asInt());
        JsonNode n = body(r).get("notices").get(0);
        assertEquals("NTC0000102", n.get("notice_id").asText());
        assertEquals(1240, n.get("recipients").asInt());
        assertEquals("user=omar agent=desk-assistant", n.get("sent_by").asText());
        assertEquals("INC0010001", n.get("incident").asText());
        assertFalse(n.has("extra"));
        assertEquals("NTC0000100", body(r).get("notices").get(1).get("notice_id").asText());
    }

    @Test
    void openIncidentsComeFromSearchIncidents() throws Exception {
        answers(incidents, "{\"incidents\":[{\"number\":\"INC0010001\",\"sys_id\":\"x\",\"short_description\":\"Tracking down\","
                + "\"priority\":1,\"state\":\"new\",\"cmdb_ci\":\"package-tracking\",\"opened_at\":\"2026-12-17T13:30:00Z\"}],"
                + "\"total\":7}", false);
        Response r = api.incidents(null, null, null);
        assertEquals(200, r.getStatus());
        assertEquals("search_incidents", calls.get(0).name());
        assertEquals("open", args(calls.get(0)).get("state").asText());
        assertEquals(7, body(r).get("total").asInt());
        JsonNode row = body(r).get("incidents").get(0);
        assertEquals("INC0010001", row.get("number").asText());
        assertFalse(row.has("sys_id"));
    }

    @Test
    void incidentDetailIsGetIncidentAsItCame() throws Exception {
        answers(incidents, "{\"number\":\"INC0010004\",\"description\":\"Leeds\",\"work_notes_tail\":[],\"related_change\":null}", false);
        Response r = api.incident("INC0010004");
        assertEquals(200, r.getStatus());
        assertEquals("get_incident", calls.get(0).name());
        assertEquals("INC0010004", args(calls.get(0)).get("number").asText());
        assertEquals("Leeds", body(r).get("description").asText());
    }

    @Test
    void changesAwaitingApprovalAreTheLastWeeksRequested() throws Exception {
        answers(changes, "{\"changes\":[{\"number\":\"CHG0030014\",\"short_description\":\"Billing\",\"type\":\"normal\","
                + "\"state\":\"assess\",\"approval\":\"requested\",\"cmdb_ci\":\"billing\",\"start_date\":\"x\",\"end_date\":\"y\","
                + "\"requested_at\":\"z\"}]}", false);
        Response r = api.changes("requested");
        assertEquals(200, r.getStatus());
        JsonNode a = args(calls.get(0));
        assertEquals("list_recent_changes", calls.get(0).name());
        assertEquals(168, a.get("hours").asInt());
        assertEquals("requested", a.get("approval").asText());
        JsonNode row = body(r).get("changes").get(0);
        assertEquals("z", row.get("requested_at").asText());
        assertFalse(row.has("end_date"));
    }

    @Test
    void changeDetailIsGetChange() throws Exception {
        answers(changes, "{\"number\":\"CHG0030014\",\"related_incident\":null}", false);
        Response r = api.change("CHG0030014");
        assertEquals(200, r.getStatus());
        assertEquals("get_change", calls.get(0).name());
    }

    @Test
    void approveNamesTheSessionUserAndPassesTheComment() throws Exception {
        answers(changes, "{\"number\":\"CHG0030014\",\"approval\":\"approved\",\"state\":\"scheduled\"}", false);
        Response r = api.approve("CHG0030014", Map.of("comment", "Checked the rollback plan"));
        assertEquals(200, r.getStatus());
        assertEquals("approve_change", calls.get(0).name());
        JsonNode a = args(calls.get(0));
        assertEquals("CHG0030014", a.get("number").asText());
        assertEquals("Checked the rollback plan", a.get("comment").asText());
        JsonNode b = body(r);
        assertEquals("approved", b.get("approval").asText());
        assertEquals("scheduled", b.get("state").asText());
        assertEquals("lena", b.get("approvedBy").asText());   // lena is no change manager: no group check here
        assertTrue(b.has("traceId"));
        assertEquals(1.0, metrics.counter("parasol_tool_calls_total", "tool", "approve_change", "user", "lena",
                "agent", "none", "status", "200").count());
    }

    @Test
    void approveWithoutACommentSendsNone() throws Exception {
        answers(changes, "{\"number\":\"CHG0030014\",\"approval\":\"approved\",\"state\":\"scheduled\"}", false);
        assertEquals(200, api.approve("CHG0030014", null).getStatus());
        assertFalse(args(calls.get(0)).has("comment"));
    }

    @Test
    void aBadRecordNumberIs400AndCallsNoTool() {
        for (Response r : List.of(api.incident("CHG0030014"), api.incident("INC123"), api.change("INC0010001"),
                api.change("chg0030014"), api.approve("CHG0030014; drop", Map.of()))) {
            assertEquals(400, r.getStatus());
            assertTrue(body(r).get("error").asText().startsWith("not a record number"));
        }
        verify(incidents, never()).executeTool(any(ToolExecutionRequest.class));
        verify(changes, never()).executeTool(any(ToolExecutionRequest.class));
    }

    @Test
    void aTypedToolErrorIs409WithItsCode() {
        answers(changes, "{\"code\":\"ALREADY_APPROVED\",\"message\":\"Change CHG0030012 is already approved\"}", true);
        Response r = api.approve("CHG0030012", Map.of());
        assertEquals(409, r.getStatus());
        assertEquals("ALREADY_APPROVED", body(r).get("code").asText());
        assertEquals("Change CHG0030012 is already approved", body(r).get("message").asText());
        assertTrue(body(r).has("traceId"));
    }

    @Test
    void aTypedToolErrorThrownByTheClientIs409Too() {
        // what the real MCP client does on an isError result: it throws with the tool's JSON text
        when(changes.executeTool(any(ToolExecutionRequest.class))).thenThrow(new RuntimeException(
                "{\"code\":\"NOT_FOUND\",\"message\":\"Change CHG0039999 was not found\"}"));
        Response r = api.change("CHG0039999");
        assertEquals(409, r.getStatus());
        assertEquals("NOT_FOUND", body(r).get("code").asText());
        assertEquals("Change CHG0039999 was not found", body(r).get("message").asText());
    }

    @Test
    void aGatewayRefusalIs403WithTheGatewaysMessage() {
        when(changes.executeTool(any(ToolExecutionRequest.class))).thenThrow(new RuntimeException("tool call failed",
                new RuntimeException("Unexpected status code: 403, body: {\"jsonrpc\":\"2.0\",\"id\":3,\"error\":"
                        + "{\"code\":-32001,\"message\":\"MCP gateway: lena may not call approve_change\"}}")));
        Response r = api.approve("CHG0030014", Map.of());   // lena: no group check here, the gateway decides
        assertEquals(403, r.getStatus());
        assertEquals("MCP gateway: lena may not call approve_change", body(r).get("error").asText());
        assertEquals("approve_change", body(r).get("tool").asText());
        assertEquals(1.0, metrics.counter("parasol_tool_calls_total", "tool", "approve_change", "user", "lena",
                "agent", "none", "status", "403").count());
    }

    void realm(String name) {   // ITSM_REALM as the secured portal reads it
        try {
            java.lang.reflect.Field f = ItsmResource.class.getDeclaredField("realm");
            f.setAccessible(true);
            f.set(api, name);
        } catch (ReflectiveOperationException e) {
            throw new IllegalStateException(e);
        }
    }

    @Test
    void onRealmParasolAPackageToolRefusalSaysPackageToolsAreInRealmMsgOnly() {
        RuntimeException refusal = new RuntimeException("tool call failed",
                new RuntimeException("Unexpected status code: 403, body: {\"jsonrpc\":\"2.0\",\"id\":3,\"error\":"
                        + "{\"code\":-32001,\"message\":\"MCP gateway: lena may not call list_customer_notices\"}}"));
        when(packageOps.executeTool(any(ToolExecutionRequest.class))).thenThrow(refusal);
        realm("parasol");
        Response r = api.notices();
        assertEquals(403, r.getStatus());
        assertEquals("MCP gateway: lena may not call list_customer_notices Package tools are set up in the MSG realm only; "
                + "this desk is signed in through realm parasol, where the gateway refuses them.",
                body(r).get("error").asText());
        realm("msg");   // in realm msg a refusal is the gateway's message alone
        assertEquals("MCP gateway: lena may not call list_customer_notices", body(api.notices()).get("error").asText());
    }

    @Test
    void aGuardrailsBlockedResultIs403() {
        answers(incidents, "blocked by guardrails", true);
        Response r = api.incident("INC0010031");
        assertEquals(403, r.getStatus());
        assertEquals("blocked by guardrails", body(r).get("error").asText());
        assertEquals("get_incident", body(r).get("tool").asText());
    }

    @Test
    void aGateway500Is403WithTheShortChipText() {
        when(incidents.executeTool(any(ToolExecutionRequest.class)))
                .thenThrow(new RuntimeException("Unexpected status code: 500, body: "));
        Response r = api.incident("INC0010031");
        assertEquals(403, r.getStatus());
        assertEquals("refused by the MCP gateway (HTTP 500)", body(r).get("error").asText());
    }

    @Test
    void aDisabledAgentIs503AndApprovesNothing() {
        when(mcpAuth.agentRefused()).thenReturn(true);
        Response r = api.approve("CHG0030014", Map.of("comment", "x"));
        assertEquals(503, r.getStatus());
        assertEquals("The assistant has been disabled by an operator.", body(r).get("error").asText());
        verify(changes, never()).executeTool(any(ToolExecutionRequest.class));
    }

    @Test
    void anUnreachableServerIs502() {
        when(incidents.executeTool(any(ToolExecutionRequest.class))).thenThrow(new RuntimeException("Connection refused"));
        Response r = api.incidents("open", 1, "package-tracking");
        assertEquals(502, r.getStatus());
        assertEquals("Connection refused", body(r).get("error").asText());
    }

    @Test
    void meLabelsTheRoleFromTheGroups() {
        ItsmMe lena = api.me();
        assertEquals("lena", lena.username());
        assertEquals("Lena Brandt", lena.name());
        assertEquals(List.of("itsm-readers", "itsm-agents"), lena.groups());
        assertEquals("Service-desk agent", lena.role());
        assertFalse(lena.isChangeManager());
        signIn("omar", "Omar Haddad", List.of("/itsm-readers", "/itsm-agents", "/itsm-change-managers"));
        ItsmMe omar = api.me();
        assertEquals("Change manager", omar.role());
        assertTrue(omar.isChangeManager());
    }

    @Test
    void usageCountsThisPersonSinceThePortalStarted() {
        metrics.counter("parasol_agent_model_calls_total", "user", "lena", "env", "free").increment(3);
        metrics.counter("parasol_agent_tokens_total", "user", "lena", "env", "free", "kind", "input").increment(1200);
        metrics.counter("parasol_agent_tokens_total", "user", "omar", "env", "free", "kind", "input").increment(99);
        ItsmUsage u = api.usage();
        assertEquals(3, u.requests());
        assertEquals(1200, u.tokens());
        assertTrue(u.since().matches("\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ"), u.since());
    }
    @Test
    void aTokenThatNamesNoUserGets401WithNoToolCall() {
        Principal nobody = () -> null;
        when(identity.getPrincipal()).thenReturn(nobody);
        answers(health, "{\"services\":[]}", false);
        Response r = api.health();
        assertEquals(401, r.getStatus());
        assertEquals("the token names no user", body(r).get("error").asText());
        assertTrue(calls.isEmpty());
    }
}
