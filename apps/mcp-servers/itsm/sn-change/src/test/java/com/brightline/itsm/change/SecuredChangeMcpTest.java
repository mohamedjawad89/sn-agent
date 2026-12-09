package com.brightline.itsm.change;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.Map;

import com.fasterxml.jackson.databind.JsonNode;

import com.brightline.itsm.common.model.Note;
import com.brightline.itsm.common.store.ChangeStore;

import io.quarkus.test.junit.QuarkusTest;
import jakarta.inject.Inject;
import io.quarkus.test.junit.QuarkusTestProfile;
import io.quarkus.test.junit.TestProfile;

import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Test;

/** WP9 over the wire: ITSM_MODE=secured reads the gateway's caller header, and refuses a call without it. */
@QuarkusTest
@TestProfile(SecuredChangeMcpTest.Secured.class)
class SecuredChangeMcpTest {

    public static class Secured implements QuarkusTestProfile {
        @Override
        public Map<String, String> getConfigOverrides() {
            return Map.of("itsm.mode", "secured");
        }
    }

    @Inject
    ChangeStore store;

    @AfterEach
    void noHeader() {
        McpWire.caller = null;
    }

    static JsonNode text(JsonNode result) {
        return McpWire.parse(result.path("content").get(0).path("text").asText());
    }

    @Test
    void aCallWithoutTheHeaderIsRefusedEvenAReadAndAnInvalidOneToo() {
        String session = McpWire.initialize();
        JsonNode r = McpWire.call(session, 3, "tools/call", "{\"name\":\"get_change\",\"arguments\":{\"number\":\"CHG0030014\"}}");
        assertTrue(r.path("isError").asBoolean());
        assertEquals("CALLER_MISSING", text(r).path("code").asText());
        McpWire.caller = "user=Omar agent=parasol-claims-agent";
        r = McpWire.call(session, 4, "tools/call", "{\"name\":\"get_change\",\"arguments\":{\"number\":\"CHG0030014\"}}");
        assertEquals("CALLER_MISSING", text(r).path("code").asText());
    }

    @Test
    void theGatewaysCallerApprovesAndIsWrittenInTheWorkNote() {
        McpWire.caller = "user=omar agent=parasol-claims-agent";
        String session = McpWire.initialize();
        JsonNode r = McpWire.call(session, 3, "tools/call",
                "{\"name\":\"approve_change\",\"arguments\":{\"number\":\"CHG0030014\",\"comment\":\"ok\"}}");
        assertFalse(r.path("isError").asBoolean(), r.toString());
        JsonNode change = text(McpWire.call(session, 4, "tools/call",
                "{\"name\":\"get_change\",\"arguments\":{\"number\":\"CHG0030014\"}}"));
        assertEquals("omar", change.path("approvals").get(change.path("approvals").size() - 1).path("approver").asText());
        java.util.List<Note> notes = store.get("CHG0030014").orElseThrow().workNotes();
        String last = notes.get(notes.size() - 1).text();
        // the known client is written by its label, in the prefix and in the approval line; its id never appears
        assertTrue(last.startsWith("[approve_change] by user=omar agent=brightline-desk-assistant (Brightline assistant)\n"
                + "approved by user=omar agent=brightline-desk-assistant\n"), last);
        assertFalse(last.contains("parasol"), last);
    }
}
