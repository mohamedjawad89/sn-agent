package desk.itsm.packageops;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static desk.itsm.packageops.McpWire.error;
import static desk.itsm.packageops.McpWire.ok;

import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;
import java.util.Set;
import java.util.regex.Pattern;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;
import jakarta.inject.Inject;

import org.junit.jupiter.api.Test;

@QuarkusTest
class PackageOpsToolsTest {

    @Inject
    PackageOpsTools tools;

    static List<String> fields(JsonNode n) {
        List<String> out = new ArrayList<>();
        n.fieldNames().forEachRemaining(out::add);
        return out;
    }

    /** Any field, at any depth, whose name says it is a person's name or address. */
    static void assertNoPersonalData(JsonNode n) {
        Pattern personal = Pattern.compile("(?i).*(name|address|street|postcode|zip|email|phone).*");
        n.fields().forEachRemaining(e -> {
            assertFalse(personal.matcher(e.getKey()).matches(), "personal field " + e.getKey());
            assertNoPersonalData(e.getValue());
        });
        if (n.isArray()) {
            n.forEach(PackageOpsToolsTest::assertNoPersonalData);
        }
    }

    @Test
    void shipmentImpactOnTheAnchor() {
        JsonNode r = ok(tools.getShipmentImpact("package-tracking", null));
        assertEquals(List.of("service", "stale_shipments", "customers_affected", "business_customers",
                "customers_total", "sample"), fields(r));
        assertEquals("package-tracking", r.path("service").asText());
        assertEquals(1240, r.path("stale_shipments").asInt());
        assertEquals(1240, r.path("customers_affected").asInt());
        assertEquals(3, r.path("business_customers").asInt());
        assertEquals(48000, r.path("customers_total").asInt());
        JsonNode sample = r.path("sample");
        assertEquals(5, sample.size());
        Instant newest = Instant.MAX;
        for (JsonNode s : sample) {
            assertEquals(List.of("tracking_no", "last_scan_at", "depot"), fields(s));
            assertTrue(s.path("tracking_no").asText().matches("MS\\d{9}"));
            Instant at = Instant.parse(s.path("last_scan_at").asText());
            assertTrue(Duration.between(at, Instant.now()).toMinutes() <= 61, "within the default 60 minutes");
            assertFalse(at.isAfter(newest), "most recent scan first");
            newest = at;
        }
        assertNoPersonalData(r);
    }

    @Test
    void sinceMinutesBoundsTheSampleOnly() {
        JsonNode narrow = ok(tools.getShipmentImpact("package-tracking", 40));
        assertEquals(1, narrow.path("sample").size());
        assertEquals(1240, narrow.path("stale_shipments").asInt());
        assertEquals(5, ok(tools.getShipmentImpact("package-tracking", 1440)).path("sample").size());
        assertEquals(0, ok(tools.getShipmentImpact("package-tracking", 1)).path("sample").size());
    }

    @Test
    void aServiceWithoutAStall() {
        JsonNode r = ok(tools.getShipmentImpact("billing", null));
        assertEquals(0, r.path("stale_shipments").asInt());
        assertEquals(0, r.path("sample").size());
    }

    @Test
    void shipmentImpactRefusesBadArguments() {
        assertEquals("INVALID_ARGUMENT", error(tools.getShipmentImpact("no-such-service", null)));
        assertEquals("INVALID_ARGUMENT", error(tools.getShipmentImpact(null, null)));
        assertEquals("INVALID_ARGUMENT", error(tools.getShipmentImpact("package-tracking", 0)));
        assertEquals("INVALID_ARGUMENT", error(tools.getShipmentImpact("package-tracking", 1441)));
    }

    @Test
    void oneShipment() {
        JsonNode r = ok(tools.getShipment("MS400118000"));
        assertEquals(List.of("tracking_no", "status", "last_scan_at", "depot", "customer_segment"), fields(r));
        assertEquals("in_transit", r.path("status").asText());
        assertTrue(Set.of("consumer", "business").contains(r.path("customer_segment").asText()));
        assertNoPersonalData(r);
    }

    @Test
    void shipmentNotFoundAndBadNumbers() {
        assertEquals("NOT_FOUND", error(tools.getShipment("MS999999999")));
        assertEquals("INVALID_ARGUMENT", error(tools.getShipment("MS12345")));
        assertEquals("INVALID_ARGUMENT", error(tools.getShipment("XX400118000")));
        assertEquals("INVALID_ARGUMENT", error(tools.getShipment(null)));
    }

    @Test
    void customerNotices() {
        // other test classes may have recorded notices in this app: read the seeded one by its incident
        JsonNode all = ok(tools.listCustomerNotices(null, 20)).path("notices");
        assertTrue(all.size() >= 1);
        JsonNode n = ok(tools.listCustomerNotices("INC0010011", null)).path("notices").get(0);
        assertEquals(List.of("notice_id", "incident", "segment", "template_id", "recipients", "sent_at", "sent_by",
                "extra_text"),
                fields(n));
        assertEquals("NTC0000100", n.path("notice_id").asText());
        assertEquals("SERVICE_RESTORED", n.path("template_id").asText());
        assertEquals("INC0010011", n.path("incident").asText());
        assertEquals("user=omar agent=desk-assistant", n.path("sent_by").asText());
        assertEquals(1, ok(tools.listCustomerNotices("INC0010011", 5)).path("notices").size());
        assertEquals(0, ok(tools.listCustomerNotices("INC0010019", null)).path("notices").size());
        assertNoPersonalData(all);
    }

    @Test
    void customerNoticesRefuseBadArguments() {
        assertEquals("INVALID_ARGUMENT", error(tools.listCustomerNotices("INC12", null)));
        assertEquals("INVALID_ARGUMENT", error(tools.listCustomerNotices(null, 0)));
        assertEquals("INVALID_ARGUMENT", error(tools.listCustomerNotices(null, 21)));
    }
}
