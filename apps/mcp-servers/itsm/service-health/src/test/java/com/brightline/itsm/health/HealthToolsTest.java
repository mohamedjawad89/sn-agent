package com.brightline.itsm.health;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static com.brightline.itsm.health.McpWire.error;
import static com.brightline.itsm.health.McpWire.ok;

import java.time.Duration;
import java.time.Instant;
import java.util.ArrayList;
import java.util.List;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;
import jakarta.inject.Inject;

import org.junit.jupiter.api.Test;

@QuarkusTest
class HealthToolsTest {

    @Inject
    HealthTools tools;

    static List<String> fields(JsonNode n) {
        List<String> out = new ArrayList<>();
        n.fieldNames().forEachRemaining(out::add);
        return out;
    }

    @Test
    void parcelTrackingIsDegradedByTheRelease() {
        JsonNode s = ok(tools.getServiceHealth("parcel-tracking")).path("services").get(0);
        assertEquals(List.of("name", "status", "since", "error_rate", "cause_change"), fields(s));
        assertEquals("degraded", s.path("status").asText());
        assertEquals(0.18, s.path("error_rate").asDouble());
        assertEquals("CHG0030012", s.path("cause_change").asText());
        Duration ago = Duration.between(Instant.parse(s.path("since").asText()), Instant.now());
        assertTrue(ago.toMinutes() >= 34 && ago.toMinutes() <= 40, "since about 35 minutes ago, was " + ago);
    }

    @Test
    void allServices() {
        JsonNode all = ok(tools.getServiceHealth(null)).path("services");
        assertEquals(6, all.size());
        assertEquals(6, ok(tools.getServiceHealth("ALL")).path("services").size());
        all.forEach(s -> {
            if (!s.path("name").asText().equals("parcel-tracking")) {
                assertEquals("up", s.path("status").asText());
                assertTrue(s.path("cause_change").isNull());
            }
        });
    }

    @Test
    void unknownService() {
        assertEquals("NOT_FOUND", error(tools.getServiceHealth("nope")));
        assertEquals("INVALID_ARGUMENT", error(tools.getServiceHealth("x".repeat(65))));
    }
}
