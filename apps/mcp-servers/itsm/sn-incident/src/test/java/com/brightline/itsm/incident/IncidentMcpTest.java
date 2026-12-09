package com.brightline.itsm.incident;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;

import org.junit.jupiter.api.Test;

/** One MCP round trip over Streamable HTTP: the contract's tool names, and a typed error on the wire. */
@QuarkusTest
class IncidentMcpTest {

    @Test
    void toolsListAndATypedError() {
        String session = McpWire.initialize();
        assertEquals(List.of("add_work_note", "create_incident", "get_incident", "resolve_incident", "search_incidents"),
                McpWire.toolNames(session).stream().sorted().toList());
        JsonNode r = McpWire.call(session, 3, "tools/call", "{\"name\":\"get_incident\",\"arguments\":{\"number\":\"INC0099999\"}}");
        assertTrue(r.path("isError").asBoolean());
        assertEquals("NOT_FOUND", McpWire.parse(r.path("content").get(0).path("text").asText()).path("code").asText());
        JsonNode ok = McpWire.call(session, 4, "tools/call", "{\"name\":\"get_incident\",\"arguments\":{\"number\":\"INC0010001\"}}");
        assertTrue(!ok.path("isError").asBoolean());
        assertEquals("INC0010001", McpWire.parse(ok.path("content").get(0).path("text").asText()).path("number").asText());
    }
}
