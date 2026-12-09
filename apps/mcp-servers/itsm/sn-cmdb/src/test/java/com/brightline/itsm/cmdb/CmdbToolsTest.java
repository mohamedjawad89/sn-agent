package com.brightline.itsm.cmdb;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static com.brightline.itsm.cmdb.McpWire.error;
import static com.brightline.itsm.cmdb.McpWire.ok;

import java.util.ArrayList;
import java.util.HashSet;
import java.util.List;
import java.util.Set;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;
import jakarta.inject.Inject;

import org.junit.jupiter.api.Test;

@QuarkusTest
class CmdbToolsTest {

    @Inject
    CmdbTools tools;

    static List<String> fields(JsonNode n) {
        List<String> out = new ArrayList<>();
        n.fieldNames().forEachRemaining(out::add);
        return out;
    }

    static Set<String> edges(JsonNode r) {
        Set<String> out = new HashSet<>();
        r.path("relations").forEach(x -> out.add(x.path("parent").asText() + ">" + x.path("child").asText()));
        return out;
    }

    @Test
    void getCiByNameAndSysId() {
        JsonNode ci = ok(tools.getCi("Parcel-Tracking", null));
        assertEquals(List.of("sys_id", "name", "sys_class_name", "operational_status", "owned_by"), fields(ci));
        assertEquals("parcel-tracking", ci.path("name").asText());
        assertEquals("Tracking Platform team", ci.path("owned_by").asText());
        assertEquals("parcel-tracking", ok(tools.getCi(null, ci.path("sys_id").asText())).path("name").asText());
        assertEquals("NOT_FOUND", error(tools.getCi("nope", null)));
        assertEquals("INVALID_ARGUMENT", error(tools.getCi(null, null)));
    }

    @Test
    void whatTheRollbackTouches() {
        JsonNode r = ok(tools.getCiRelationships("parcel-tracking", null, null));
        assertEquals(List.of("ci", "relations"), fields(r));
        assertEquals(List.of("parent", "child", "type"), fields(r.path("relations").get(0)));
        assertEquals(Set.of("parcel-tracking>tracking-db", "parcel-tracking>edge-api", "driver-app>parcel-tracking",
                "scanner-gateway>parcel-tracking", "billing>parcel-tracking"), edges(r));
        assertEquals(Set.of("parcel-tracking>tracking-db", "parcel-tracking>edge-api"),
                edges(ok(tools.getCiRelationships("parcel-tracking", "downstream", 1))));
        assertEquals(Set.of("driver-app>parcel-tracking", "scanner-gateway>parcel-tracking", "billing>parcel-tracking"),
                edges(ok(tools.getCiRelationships("parcel-tracking", "upstream", 1))));
    }

    @Test
    void depthTwoWithoutLoopsOrRepeats() {
        JsonNode down = ok(tools.getCiRelationships("driver-app", "downstream", 2));
        assertEquals(Set.of("driver-app>parcel-tracking", "driver-app>edge-api", "parcel-tracking>tracking-db",
                "parcel-tracking>edge-api"), edges(down));
        assertEquals(edges(down).size(), down.path("relations").size(), "no relation listed twice");
        JsonNode up = ok(tools.getCiRelationships("tracking-db", "upstream", 2));
        assertTrue(edges(up).containsAll(Set.of("parcel-tracking>tracking-db", "driver-app>parcel-tracking")));
        assertEquals(edges(up).size(), up.path("relations").size());
        JsonNode both = ok(tools.getCiRelationships("edge-api", "both", 2));
        assertEquals(edges(both).size(), both.path("relations").size());
    }

    @Test
    void argumentChecks() {
        assertEquals("NOT_FOUND", error(tools.getCiRelationships("nope", null, null)));
        assertEquals("INVALID_ARGUMENT", error(tools.getCiRelationships("billing", "sideways", null)));
        assertEquals("INVALID_ARGUMENT", error(tools.getCiRelationships("billing", null, 3)));
        assertEquals("INVALID_ARGUMENT", error(tools.getCiRelationships(null, null, null)));
    }
}
