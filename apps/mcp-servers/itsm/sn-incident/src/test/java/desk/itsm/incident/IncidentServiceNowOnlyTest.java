package desk.itsm.incident;

import static desk.itsm.incident.McpWire.error;
import static desk.itsm.incident.McpWire.ok;
import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;

import jakarta.inject.Inject;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.TestProfile;

import desk.itsm.common.store.IncidentStore;
import desk.itsm.mock.MockControl;
import desk.itsm.mock.ServiceNowProfile;

/** The ServiceNow-only behaviour of sn-incident (H01): tag-before-write and the R4 error codes. */
@QuarkusTest
@TestProfile(ServiceNowProfile.class)
class IncidentServiceNowOnlyTest {

    @Inject
    IncidentTools tools;

    @Inject
    IncidentStore store;

    @BeforeEach
    void reset() {
        MockControl.reset(store);
        MockControl.foreign();
    }

    static long patches() {
        int n = 0;
        for (JsonNode r : MockControl.requests()) {
            n += r.asText().startsWith("PATCH") ? 1 : 0;
        }
        return n;
    }

    @Test
    void untaggedRecordIsRefusedAndUnchanged() {
        JsonNode before = MockControl.snapshot("incident");
        long patches = patches();
        assertEquals("NOT_DEMO_RECORD", error(tools.addWorkNote("INC0009001", "hello")));
        // resolve reads the incident first, and reads see demo records only
        assertEquals("NOT_FOUND", error(tools.resolveIncident("INC0009001", "Solved", "done")));
        assertEquals(before, MockControl.snapshot("incident"));
        assertEquals(patches, patches());
        assertEquals("NOT_FOUND", error(tools.getIncident("INC0009001")));   // reads are filtered by the demo tag
    }

    @Test
    void forbiddenAndRateLimitedMap() {
        MockControl.failNext("incident", 403);
        assertEquals("SN_FORBIDDEN", error(tools.getIncident("INC0010001")));
        MockControl.failNext("incident", 429);
        MockControl.failNext("incident", 429);   // one fault per table at a time: the read's retry succeeds
        assertEquals("INC0010001", ok(tools.getIncident("INC0010001")).path("number").asText());
        MockControl.failNext("incident", 429);   // the write path: the tag read retries, the PATCH never does
        assertEquals("INC0010001", ok(tools.addWorkNote("INC0010001", "x")).path("number").asText());
        MockControl.revokeTokens();
        MockControl.rejectBearer(true);
        assertEquals("SN_FORBIDDEN", error(tools.searchIncidents(null, null, null, null, null)));
        MockControl.rejectBearer(false);
        assertEquals("INC0010001", ok(tools.getIncident("INC0010001")).path("number").asText());
    }

    @Test
    void rateLimitedWriteIsNotRetried() {
        long patches = patches();
        MockControl.failNext("PATCH", "incident", 429);
        assertEquals("SN_RATE_LIMITED", error(tools.resolveIncident("INC0010002", "Solved", "done")));
        assertEquals(patches + 1, patches());                      // sent once, not retried
        assertEquals("new", ok(tools.getIncident("INC0010002")).path("state").asText());
        MockControl.failNext("PATCH", "incident", 500);
        assertEquals("SN_ERROR", error(tools.addWorkNote("INC0010002", "x")));
        assertEquals(patches + 2, patches());
    }

    @Test
    void workNotesTailIsNullWithoutJournalAccess() {
        assertTrue(ok(tools.getIncident("INC0010001")).path("work_notes_tail").isArray());
        MockControl.deny("sys_journal_field");
        JsonNode i = ok(tools.getIncident("INC0010001"));
        assertTrue(i.has("work_notes_tail") && i.path("work_notes_tail").isNull());
        assertEquals("INC0010001", i.path("number").asText());
    }
}
