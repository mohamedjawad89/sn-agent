package com.brightline.itsm.health;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;

import org.junit.jupiter.api.Test;

/** One MCP round trip over Streamable HTTP: the contract's tool names, and a typed error on the wire. */
@QuarkusTest
class HealthMcpTest {

    @Test
    void toolsListAndATypedError() {
        String session = McpWire.initialize();
        assertEquals(List.of("get_service_health"), McpWire.toolNames(session).stream().sorted().toList());
        JsonNode r = McpWire.call(session, 3, "tools/call", "{\"name\":\"get_service_health\",\"arguments\":{\"service\":\"no-such-service\"}}");
        assertTrue(r.path("isError").asBoolean());
        assertEquals("NOT_FOUND", McpWire.parse(r.path("content").get(0).path("text").asText()).path("code").asText());
    }
}
