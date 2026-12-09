package com.brightline.itsm.change;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;

import org.junit.jupiter.api.Test;

/** One MCP round trip over Streamable HTTP: the contract's tool names, and a typed error on the wire. */
@QuarkusTest
class ChangeMcpTest {

    @Test
    void toolsListAndATypedError() {
        String session = McpWire.initialize();
        assertEquals(List.of("approve_change", "create_change_request", "get_change", "list_recent_changes", "start_change_implementation"), McpWire.toolNames(session).stream().sorted().toList());
        JsonNode r = McpWire.call(session, 3, "tools/call", "{\"name\":\"start_change_implementation\",\"arguments\":{\"number\":\"CHG0030014\"}}");
        assertTrue(r.path("isError").asBoolean());
        assertEquals("NOT_APPROVED", McpWire.parse(r.path("content").get(0).path("text").asText()).path("code").asText());
    }
}
