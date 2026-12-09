package com.brightline.itsm.change;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static com.brightline.itsm.change.McpWire.error;
import static com.brightline.itsm.change.McpWire.ok;

import java.util.ArrayList;
import java.util.List;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;
import jakarta.inject.Inject;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import com.brightline.itsm.common.memory.MemoryStore;
import com.brightline.itsm.common.model.Change;
import com.brightline.itsm.common.store.ChangeStore;

@QuarkusTest
class ChangeToolsTest {

    static final String FREE = "[%s] by user=unknown agent=shared-assistant (Brightline assistant)";

    @Inject
    ChangeTools tools;

    @Inject
    ChangeStore store;

    @BeforeEach
    void reset() {
        ((MemoryStore) store).reset();
    }

    static List<String> numbers(JsonNode list) {
        List<String> out = new ArrayList<>();
        list.forEach(n -> out.add(n.path("number").asText()));
        return out;
    }

    static List<String> fields(JsonNode n) {
        List<String> out = new ArrayList<>();
        n.fieldNames().forEachRemaining(out::add);
        return out;
    }

    @Test
    void recentChangesOnParcelTrackingIsTheRelease() {
        JsonNode r = ok(tools.listRecentChanges("parcel-tracking", null, null, null));
        assertEquals(List.of("CHG0030012"), numbers(r.path("changes")));
        assertEquals(List.of("number", "sys_id", "short_description", "type", "state", "approval", "cmdb_ci",
                "start_date", "end_date", "requested_at"), fields(r.path("changes").get(0)));
        assertEquals(List.of("CHG0030014", "CHG0030012", "CHG0030013"),
                numbers(ok(tools.listRecentChanges(null, 24, "any", 20)).path("changes")));
    }

    @Test
    void approvalRequestedReturnsOnlyRequested() {
        JsonNode r = ok(tools.listRecentChanges(null, 168, "requested", 20));
        assertEquals(List.of("CHG0030014"), numbers(r.path("changes")));
        r.path("changes").forEach(c -> assertEquals("requested", c.path("approval").asText()));
        ok(tools.createChangeRequest("Roll back 4.18", "Redeploy 4.17", "emergency", "parcel-tracking", "CHG0030012", null));
        JsonNode after = ok(tools.listRecentChanges(null, 168, "requested", 20));
        assertEquals(List.of("CHG0030014", "CHG0030101"), numbers(after.path("changes")));   // newest first: CHG0030014 starts in 2 days
        after.path("changes").forEach(c -> assertEquals("requested", c.path("approval").asText()));
    }

    @Test
    void argumentChecks() {
        assertEquals("INVALID_ARGUMENT", error(tools.listRecentChanges(null, 0, null, null)));
        assertEquals("INVALID_ARGUMENT", error(tools.listRecentChanges(null, 169, null, null)));
        assertEquals("INVALID_ARGUMENT", error(tools.listRecentChanges(null, null, "approved", null)));
        assertEquals("INVALID_ARGUMENT", error(tools.listRecentChanges(null, null, null, 0)));
        assertEquals("INVALID_ARGUMENT", error(tools.createChangeRequest("s", "d", "standard", "billing", null, null)));
        assertEquals("INVALID_ARGUMENT", error(tools.createChangeRequest("s", "d", "normal", null, null, null)));
        assertEquals("INVALID_ARGUMENT", error(tools.createChangeRequest("s", "d", "normal", "billing", "INC0010001", null)));
        assertEquals("INVALID_ARGUMENT", error(tools.approveChange("CHG0030014", "x".repeat(501))));
    }

    @Test
    void getChangeGivesTheContractFields() {
        JsonNode c = ok(tools.getChange("chg0030012"));
        assertEquals(List.of("number", "sys_id", "short_description", "description", "type", "state", "approval",
                "cmdb_ci", "start_date", "end_date", "requested_at", "related_incident", "approvals"), fields(c));
        assertEquals("parcel-tracking release 4.18 (cache settings)", c.path("short_description").asText());
        assertEquals("omar", c.path("approvals").get(0).path("approver").asText());
        assertEquals("NOT_FOUND", error(tools.getChange("CHG0099999")));
        assertEquals("INVALID_ARGUMENT", error(tools.getChange("INC0010001")));
        assertEquals("NOT_FOUND", error(tools.approveChange("CHG0099999", null)));
        assertEquals("NOT_FOUND", error(tools.startChangeImplementation("CHG0099999")));
        assertEquals("INVALID_ARGUMENT", error(tools.startChangeImplementation("CHG1")));
    }

    @Test
    void sceneB_draftApproveStart() {
        JsonNode created = ok(tools.createChangeRequest("Emergency rollback of parcel-tracking 4.18",
                "Redeploy 4.17 and flush the status cache.", "emergency", "parcel-tracking", "CHG0030012", "INC0010001"));
        assertEquals(List.of("number", "sys_id", "state", "approval"), fields(created));
        assertEquals("CHG0030101", created.path("number").asText());
        assertEquals("new", created.path("state").asText());
        assertEquals("requested", created.path("approval").asText());

        assertEquals("NOT_APPROVED", error(tools.startChangeImplementation("CHG0030101")));

        JsonNode approved = ok(tools.approveChange("CHG0030101", "Rollback agreed."));
        assertEquals(List.of("number", "approval", "state"), fields(approved));
        assertEquals("approved", approved.path("approval").asText());
        assertEquals("scheduled", approved.path("state").asText());
        JsonNode detail = ok(tools.getChange("CHG0030101"));
        assertEquals("INC0010001", detail.path("related_incident").asText());
        assertEquals("unknown", detail.path("approvals").get(0).path("approver").asText());
        assertEquals("approved", detail.path("approvals").get(0).path("state").asText());

        assertEquals("ALREADY_APPROVED", error(tools.approveChange("CHG0030101", null)));
        assertEquals(1, ok(tools.getChange("CHG0030101")).path("approvals").size());

        JsonNode started = ok(tools.startChangeImplementation("CHG0030101"));
        assertEquals(List.of("number", "state"), fields(started));
        assertEquals("implement", started.path("state").asText());

        Change c = store.get("CHG0030101").orElseThrow();
        assertEquals("CHG0030012", c.rollbackOf());
        List<String> notes = c.workNotes().stream().map(n -> n.text()).toList();
        assertEquals(String.format(FREE, "create_change_request"), notes.get(0));
        assertEquals(String.format(FREE, "approve_change")
                + "\napproved by user=unknown agent=shared-assistant\nRollback agreed.", notes.get(1));
        assertEquals(String.format(FREE, "start_change_implementation"), notes.get(2));
    }

    @Test
    void approveTheWaitingBillingChange() {
        assertEquals("ALREADY_APPROVED", error(tools.approveChange("CHG0030012", null)));
        JsonNode r = ok(tools.approveChange("CHG0030014", null));
        assertEquals("scheduled", r.path("state").asText());
        assertTrue(numbers(ok(tools.listRecentChanges(null, 168, "requested", 20)).path("changes")).isEmpty());
    }

    @Test
    void approverIsTheUserPartOfTheCaller() {
        assertEquals("omar", ChangeTools.approver("user=omar agent=parasol-claims-agent"));
        assertEquals("unknown", ChangeTools.approver("agent=x"));
    }
}
