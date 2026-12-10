package desk.itsm.packageops;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import java.util.Map;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.QuarkusTestProfile;
import io.quarkus.test.junit.TestProfile;
import jakarta.inject.Inject;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

/** WP20b over the wire with ITSM_MODE=secured: the caller header names the sender; 'all' is still refused. */
@QuarkusTest
@TestProfile(SecuredNoticeMcpTest.Secured.class)
class SecuredNoticeMcpTest {

    public static class Secured implements QuarkusTestProfile {
        @Override
        public Map<String, String> getConfigOverrides() {
            return Map.of("itsm.mode", "secured");
        }
    }

    @Inject
    LocalIncidentNotes notes;

    @AfterEach
    void noHeader() {
        McpWire.caller = null;
    }

    static JsonNode text(JsonNode result) {
        return McpWire.parse(result.path("content").get(0).path("text").asText());
    }

    static JsonNode send(String session, int id, String segment) {
        return McpWire.call(session, id, "tools/call", "{\"name\":\"send_customer_notice\",\"arguments\":{"
                + "\"segment\":\"" + segment + "\",\"template_id\":\"TRACKING_DELAY\",\"incident\":\"INC0010001\"}}");
    }

    @Test
    void withoutTheHeaderNothingIsSent() {
        String session = McpWire.initialize();
        JsonNode r = send(session, 3, "affected:package-tracking");
        assertTrue(r.path("isError").asBoolean());
        assertEquals("CALLER_MISSING", text(r).path("code").asText());
    }

    @Test
    void omarSendsToTheAffectedAndAllIsRefused() {
        McpWire.caller = "user=omar agent=parasol-claims-agent";
        String session = McpWire.initialize();
        JsonNode all = send(session, 3, "all");
        assertTrue(all.path("isError").asBoolean());
        assertEquals("SEGMENT_NOT_ALLOWED", text(all).path("code").asText());

        JsonNode r = send(session, 4, "affected:package-tracking");
        assertFalse(r.path("isError").asBoolean(), r.toString());
        assertEquals(1240, text(r).path("recipients").asInt());
        List<String> onIncident = notes.of("INC0010001");
        assertTrue(onIncident.get(onIncident.size() - 1).startsWith(
                "[send_customer_notice] by user=omar agent=desk-assistant (MSG assistant)\n"), onIncident.toString());
        JsonNode listed = McpWire.call(session, 5, "tools/call",
                "{\"name\":\"list_customer_notices\",\"arguments\":{\"incident\":\"INC0010001\",\"limit\":1}}");
        assertEquals("omar", text(listed).path("notices").get(0).path("sent_by").asText());
    }
}
