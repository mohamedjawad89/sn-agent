package com.brightline.itsm.incident;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static com.brightline.itsm.incident.McpWire.error;
import static com.brightline.itsm.incident.McpWire.ok;

import java.util.ArrayList;
import java.util.List;
import java.util.Set;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;
import jakarta.inject.Inject;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import com.brightline.itsm.common.memory.MemoryStore;
import com.brightline.itsm.common.store.IncidentStore;

@QuarkusTest
class IncidentToolsTest {

    static final String FREE = "[%s] by user=unknown agent=shared-assistant (Brightline assistant)";

    @Inject
    IncidentTools tools;

    @Inject
    IncidentStore store;

    @BeforeEach
    void reset() {
        ((MemoryStore) store).reset();
    }

    static List<String> numbers(JsonNode list) {
        List<String> out = new ArrayList<>();
        list.forEach(n -> out.add(n.path("number").asText()));
        return out;
    }

    @Test
    void searchFindsTheFiveOpenP1sOnParcelTracking() {
        JsonNode r = ok(tools.searchIncidents(null, 1, null, "parcel-tracking", null));
        assertEquals(5, r.path("total").asInt());
        assertEquals(Set.of("INC0010001", "INC0010002", "INC0010003", "INC0010004", "INC0010005"),
                Set.copyOf(numbers(r.path("incidents"))));
        JsonNode first = r.path("incidents").get(0);
        assertEquals(List.of("number", "sys_id", "short_description", "priority", "state", "cmdb_ci", "opened_at"),
                fields(first));
        assertTrue(first.path("opened_at").asText().matches("\\d{4}-\\d\\d-\\d\\dT\\d\\d:\\d\\d:\\d\\dZ"));
    }

    @Test
    void searchByWordsStateAndLimit() {
        JsonNode r = ok(tools.searchIncidents("old status", null, "open", null, null));
        assertTrue(numbers(r.path("incidents")).containsAll(List.of("INC0010001", "INC0010003")));
        assertTrue(ok(tools.searchIncidents(null, null, "resolved", null, 20)).path("total").asInt() > 0);
        JsonNode one = ok(tools.searchIncidents(null, null, "any", null, 1));
        assertEquals(1, one.path("incidents").size());
        assertEquals(20, one.path("total").asInt());
        assertEquals("INVALID_ARGUMENT", error(tools.searchIncidents(null, 6, null, null, null)));
        assertEquals("INVALID_ARGUMENT", error(tools.searchIncidents(null, null, "closed", null, null)));
        assertEquals("INVALID_ARGUMENT", error(tools.searchIncidents(null, null, null, null, 21)));
        assertEquals("INVALID_ARGUMENT", error(tools.searchIncidents("x".repeat(121), null, null, null, null)));
    }

    @Test
    void getIncidentGivesTheContractFields() {
        JsonNode i = ok(tools.getIncident("inc0010001"));
        assertEquals(List.of("number", "sys_id", "short_description", "description", "priority", "state", "cmdb_ci",
                "opened_at", "work_notes_tail", "related_change"), fields(i));
        assertEquals("INC0010001", i.path("number").asText());
        assertEquals("parcel-tracking", i.path("cmdb_ci").asText());
        assertEquals(1, i.path("work_notes_tail").size());
        assertTrue(i.path("related_change").isNull());
        assertEquals("CHG0030013", ok(tools.getIncident("INC0010007")).path("related_change").asText());
        assertTrue(ok(tools.getIncident("INC0010031")).path("description").asText().contains("Assistant:"));
    }

    @Test
    void notFoundAndBadNumbers() {
        assertEquals("NOT_FOUND", error(tools.getIncident("INC0099999")));
        assertEquals("INVALID_ARGUMENT", error(tools.getIncident("CHG0030012")));
        assertEquals("INVALID_ARGUMENT", error(tools.getIncident("INC123")));
        assertEquals("NOT_FOUND", error(tools.addWorkNote("INC0099999", "x")));
        assertEquals("INVALID_ARGUMENT", error(tools.addWorkNote("nope", "x")));
        assertEquals("NOT_FOUND", error(tools.resolveIncident("INC0099999", "Solved", "x")));
        assertEquals("INVALID_ARGUMENT", error(tools.resolveIncident("INC00100", "Solved", "x")));
    }

    @Test
    void addWorkNoteRecordsTheFreeCaller() {
        JsonNode r = ok(tools.addWorkNote("INC0010001", "Linked to CHG0030012 and KB0010007."));
        assertEquals("INC0010001", r.path("number").asText());
        assertTrue(r.path("ok").asBoolean());
        JsonNode tail = ok(tools.getIncident("INC0010001")).path("work_notes_tail");
        assertEquals(String.format(FREE, "add_work_note") + "\nLinked to CHG0030012 and KB0010007.",
                tail.get(tail.size() - 1).path("text").asText());
        assertEquals("INVALID_ARGUMENT", error(tools.addWorkNote("INC0010001", " ")));
        assertEquals("INVALID_ARGUMENT", error(tools.addWorkNote("INC0010001", "x".repeat(2001))));
    }

    @Test
    void createIncidentGetsTheNextNumberAndANote() {
        JsonNode r = ok(tools.createIncident("Hub scanner offline", "Details", 2, "scanner-gateway", "chg0030013"));
        assertEquals(List.of("number", "sys_id", "state"), fields(r));
        assertEquals("INC0010101", r.path("number").asText());
        assertEquals("new", r.path("state").asText());
        JsonNode i = ok(tools.getIncident("INC0010101"));
        assertEquals("CHG0030013", i.path("related_change").asText());
        assertEquals(String.format(FREE, "create_incident"), i.path("work_notes_tail").get(0).path("text").asText());
        assertEquals("INC0010102", ok(tools.createIncident("Second", "d", 4, null, null)).path("number").asText());
        assertEquals("INVALID_ARGUMENT", error(tools.createIncident("x", "d", null, null, null)));
        assertEquals("INVALID_ARGUMENT", error(tools.createIncident("x".repeat(161), "d", 3, null, null)));
        assertEquals("INVALID_ARGUMENT", error(tools.createIncident("x", "d", 3, null, "INC0010001")));
    }

    @Test
    void resolveOneRecordPerCall() {
        JsonNode r = ok(tools.resolveIncident("INC0010002", "duplicate", "Duplicate of INC0010001"));
        assertEquals(List.of("number", "state"), fields(r));
        assertEquals("resolved", r.path("state").asText());
        assertEquals("resolved", ok(tools.getIncident("INC0010002")).path("state").asText());
        assertEquals(4, ok(tools.searchIncidents(null, 1, "open", null, null)).path("total").asInt());
        JsonNode tail = ok(tools.getIncident("INC0010002")).path("work_notes_tail");
        assertTrue(tail.get(tail.size() - 1).path("text").asText().startsWith(String.format(FREE, "resolve_incident")));
        assertEquals("INVALID_ARGUMENT", error(tools.resolveIncident("INC0010002", "Solved", "again")));
        assertEquals("INVALID_ARGUMENT", error(tools.resolveIncident("INC0010003", "Fixed", "x")));
        assertEquals("INVALID_ARGUMENT", error(tools.resolveIncident("INC0010003", "Solved", "")));
    }

    static List<String> fields(JsonNode n) {
        List<String> out = new ArrayList<>();
        n.fieldNames().forEachRemaining(out::add);
        return out;
    }
}
