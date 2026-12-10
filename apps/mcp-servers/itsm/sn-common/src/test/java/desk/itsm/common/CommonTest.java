package desk.itsm.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.charset.StandardCharsets;
import java.time.Clock;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;

import org.junit.jupiter.api.Test;

class CommonTest {

    @Test
    void backendIsMemoryByDefaultAndServiceNowIsKnown() {
        assertEquals(StoreFactory.Backend.MEMORY, StoreFactory.Backend.parse(null));
        assertEquals(StoreFactory.Backend.MEMORY, StoreFactory.Backend.parse(" Memory "));
        assertEquals(StoreFactory.Backend.SERVICENOW, StoreFactory.Backend.parse("ServiceNow"));
        // health stays in memory on the servicenow backend, so its loader still works there
        assertTrue(StoreFactory.memoryLoader("servicenow", Optional.empty(), Clock.systemUTC()).dir().isEmpty());
        assertThrows(IllegalArgumentException.class, () -> StoreFactory.Backend.parse("postgres"));
        assertThrows(IllegalStateException.class,
                () -> StoreFactory.memoryLoader("memory", Optional.of("/no/such/dir"), Clock.systemUTC()));
        assertTrue(StoreFactory.memoryLoader("memory", Optional.of(" "), Clock.systemUTC()).dir().isEmpty());
    }

    @Test
    void toolErrorIsTheTypedJson() {
        ToolError e = ToolError.notFound("Incident INC0000009");
        assertEquals("{\"code\":\"NOT_FOUND\",\"message\":\"Incident INC0000009 was not found\"}", e.json());
        assertEquals("NOT_FOUND", e.code());
        assertEquals("{\"code\":\"ALREADY_APPROVED\",\"message\":\"say \\\"hi\\\"\"}",
                new ToolError(ToolError.ALREADY_APPROVED, "say \"hi\"").json());
    }

    @Test
    void workNoteCarriesTheFreeCaller() {
        assertEquals("[add_work_note] by user=unknown agent=shared-assistant (MSG assistant)",
                WorkNote.format("add_work_note", WorkNote.FREE_CALLER));
        assertEquals("[add_work_note] by user=unknown agent=shared-assistant (MSG assistant)\nChecked.",
                WorkNote.format("add_work_note", WorkNote.FREE_CALLER, "  Checked. "));
    }

    @Test
    void workNoteWritesAKnownClientByItsLabel() {
        assertEquals("[add_work_note] by user=lena agent=msg-desk-assistant (MSG assistant)",
                WorkNote.format("add_work_note", "user=lena agent=parasol-claims-agent"));
        assertEquals("[add_work_note] by not a caller (MSG assistant)", WorkNote.format("add_work_note", "not a caller"));
    }

    @Test
    void recordNumbersAndArguments() {
        assertEquals("INC0010001", RecordNumbers.require(" inc0010001 ", RecordNumbers.INCIDENT, "number"));
        assertEquals(ToolError.INVALID_ARGUMENT, assertThrows(ToolError.class,
                () -> RecordNumbers.require("INC12", RecordNumbers.INCIDENT, "number")).code());
        assertThrows(ToolError.class, () -> RecordNumbers.require(null, RecordNumbers.CHANGE, "number"));
        assertEquals("open", Args.oneOf(null, "open", "state", "open", "resolved", "any"));
        assertEquals("resolved", Args.oneOf("RESOLVED", "open", "state", "open", "resolved", "any"));
        assertThrows(ToolError.class, () -> Args.oneOf("closed", "open", "state", "open", "resolved", "any"));
        assertEquals(10, Args.range(null, 1, 20, 10, "limit"));
        assertThrows(ToolError.class, () -> Args.range(21, 1, 20, 10, "limit"));
        assertEquals(null, Args.optionalText("  ", 5, "q"));
        assertThrows(ToolError.class, () -> Args.optionalText("123456", 5, "q"));
        assertThrows(ToolError.class, () -> Args.requiredText(null, 5, "q"));
    }

    @Test
    void largeResultsAreCutAndMarked() {
        List<Map<String, Object>> rows = new ArrayList<>();
        for (int i = 0; i < 400; i++) {
            rows.add(Map.of("number", "INC" + i, "short_description", "x".repeat(100)));
        }
        Map<String, Object> result = new LinkedHashMap<>();
        result.put("incidents", rows);
        result.put("total", 400);
        String s = ToolJson.write(result);
        assertTrue(s.getBytes(StandardCharsets.UTF_8).length < ToolJson.MAX_BYTES);
        assertTrue(s.contains("\"truncated\":true"));
        assertTrue(s.contains("\"total\":400"));

        String text = ToolJson.write(Map.of("number", "KB1", "text", "é".repeat(20_000)));
        assertTrue(text.getBytes(StandardCharsets.UTF_8).length < ToolJson.MAX_BYTES);
        assertTrue(text.contains("\"truncated\":true"));

        assertEquals("{\"a\":1}", ToolJson.write(Map.of("a", 1)));
    }
}
