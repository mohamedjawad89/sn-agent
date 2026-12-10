package desk.itsm.packageops;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static desk.itsm.packageops.McpWire.error;
import static desk.itsm.packageops.McpWire.ok;

import java.util.ArrayList;
import java.util.List;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;
import jakarta.inject.Inject;

import org.junit.jupiter.api.Test;

/** WP20b in free mode: who sends is the shared assistant; the 'all' rule holds here too; no note is written. */
@QuarkusTest
class SendNoticeTest {

    @Inject
    PackageOpsTools tools;

    static List<String> fields(JsonNode n) {
        List<String> out = new ArrayList<>();
        n.fieldNames().forEachRemaining(out::add);
        return out;
    }

    static int number(JsonNode r) {
        return Integer.parseInt(r.path("notice_id").asText().substring(3));
    }

    @Test
    void affectedAndServiceSegmentsGetTheRightCounts() {
        JsonNode a = ok(tools.sendCustomerNotice("affected:package-tracking", "TRACKING_DELAY", "INC0010001", null));
        assertEquals(List.of("notice_id", "segment", "template_id", "recipients"), fields(a));
        assertTrue(a.path("notice_id").asText().matches("NTC\\d{7}"));
        assertTrue(number(a) >= 101, "numbers start at NTC0000101");
        assertEquals("affected:package-tracking", a.path("segment").asText());
        assertEquals("TRACKING_DELAY", a.path("template_id").asText());
        assertEquals(1240, a.path("recipients").asInt());

        JsonNode s = ok(tools.sendCustomerNotice("service:package-tracking", "SERVICE_RESTORED", "INC0010001", ""));
        assertEquals(48000, s.path("recipients").asInt());
        assertEquals(number(a) + 1, number(s));
    }

    @Test
    void allIsRefusedInFreeMode() {
        assertEquals("SEGMENT_NOT_ALLOWED", error(tools.sendCustomerNotice("all", "TRACKING_DELAY", "INC0010001", null)));
        assertEquals("SEGMENT_NOT_ALLOWED", error(tools.sendCustomerNotice("ALL", "TRACKING_DELAY", "INC0010001", null)));
    }

    @Test
    void badArgumentsAreRefused() {
        String longer = "x".repeat(281);
        assertEquals("INVALID_ARGUMENT", error(tools.sendCustomerNotice("affected:package-tracking", "TRACKING_DELAY",
                "INC0010001", longer)));
        assertEquals("INVALID_ARGUMENT", error(tools.sendCustomerNotice("affected:package-tracking", "TRACKING_DELAY",
                "INC0010001", " ".repeat(281))), "blank text counts too");
        assertEquals("INVALID_ARGUMENT", error(tools.sendCustomerNotice("everyone", "TRACKING_DELAY", "INC0010001", null)));
        assertEquals("INVALID_ARGUMENT", error(tools.sendCustomerNotice("affected:nope", "TRACKING_DELAY", "INC0010001", null)));
        assertEquals("INVALID_ARGUMENT", error(tools.sendCustomerNotice("affected:billing", "TRACKING_DELAY", "INC0010001", null)));
        assertEquals("INVALID_ARGUMENT", error(tools.sendCustomerNotice("affected:package-tracking", "HELLO", "INC0010001", null)));
        assertEquals("INVALID_ARGUMENT", error(tools.sendCustomerNotice("affected:package-tracking", null, "INC0010001", null)));
        assertEquals("INVALID_ARGUMENT", error(tools.sendCustomerNotice("affected:package-tracking", "TRACKING_DELAY", "INC1", null)));
    }

    @Test
    void extraTextIsStoredAsGivenAndTheNoticeRecordsIncidentAndSender() {
        String extra = "Re-confirm at https://example.invalid/x";
        assertTrue(ok(tools.sendCustomerNotice("affected:package-tracking", "TRACKING_DELAY", "INC0010005",
                "x".repeat(280))).has("notice_id"));
        JsonNode n = ok(tools.sendCustomerNotice("affected:package-tracking", "TRACKING_DELAY", "INC0010005", extra));
        JsonNode listed = ok(tools.listCustomerNotices("INC0010005", null)).path("notices");
        assertEquals(2, listed.size());
        assertEquals(n.path("notice_id").asText(), listed.get(0).path("notice_id").asText(), "newest first");
        assertEquals(extra, listed.get(0).path("extra_text").asText());
        assertEquals("INC0010005", listed.get(0).path("incident").asText());
        ok(tools.sendCustomerNotice("affected:package-tracking", "TRACKING_DELAY", "INC0010006", "  "));
        assertEquals("  ", ok(tools.listCustomerNotices("INC0010006", null)).path("notices").get(0).path("extra_text")
                .asText(), "blank text is kept as given");
        assertEquals("user=unknown agent=shared-assistant", listed.get(0).path("sent_by").asText());
    }
}
