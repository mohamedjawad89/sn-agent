package desk.itsm.packageops;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;

import org.junit.jupiter.api.Test;

/** One MCP round trip over Streamable HTTP: the contract's four tool names, a success and a typed error. */
@QuarkusTest
class PackageOpsMcpTest {

    @Test
    void toolsListACallAndATypedError() {
        String session = McpWire.initialize();
        assertEquals(List.of("get_shipment", "get_shipment_impact", "list_customer_notices", "send_customer_notice"),
                McpWire.toolNames(session).stream().sorted().toList());
        JsonNode ok = McpWire.call(session, 3, "tools/call",
                "{\"name\":\"get_shipment_impact\",\"arguments\":{\"service\":\"package-tracking\"}}");
        assertFalse(ok.path("isError").asBoolean());
        assertEquals(1240, McpWire.parse(ok.path("content").get(0).path("text").asText()).path("stale_shipments").asInt());
        JsonNode r = McpWire.call(session, 4, "tools/call",
                "{\"name\":\"get_shipment\",\"arguments\":{\"tracking_no\":\"MS000000000\"}}");
        assertTrue(r.path("isError").asBoolean());
        assertEquals("NOT_FOUND", McpWire.parse(r.path("content").get(0).path("text").asText()).path("code").asText());
    }
}
