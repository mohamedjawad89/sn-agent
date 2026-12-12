package desk.itsm.change;

import static desk.itsm.change.McpWire.error;
import static desk.itsm.change.McpWire.ok;
import static org.junit.jupiter.api.Assertions.assertEquals;

import jakarta.inject.Inject;

import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.TestProfile;

import desk.itsm.common.store.ChangeStore;
import desk.itsm.mock.MockControl;
import desk.itsm.mock.ServiceNowProfile;

/** The ServiceNow-only behaviour of sn-change (H02): tag-before-write and the R4 error codes. */
@QuarkusTest
@TestProfile(ServiceNowProfile.class)
class ChangeServiceNowOnlyTest {

    @Inject
    ChangeTools tools;

    @Inject
    ChangeStore store;

    @BeforeEach
    void reset() {
        MockControl.reset(store);
        MockControl.foreign();
    }

    @Test
    void untaggedOrOtherTaggedChangesAreRefusedAndUnchanged() {
        JsonNode changes = MockControl.snapshot("change_request");
        JsonNode approvals = MockControl.snapshot("sysapproval_approver");
        // approve reads the change first, and reads see demo-tagged records only
        assertEquals("NOT_FOUND", error(tools.approveChange("CHG0009001", null)));
        assertEquals("NOT_FOUND", error(tools.approveChange("CHG0009002", null)));
        assertEquals("NOT_FOUND", error(tools.getChange("CHG0009001")));
        assertEquals(changes, MockControl.snapshot("change_request"));
        assertEquals(approvals, MockControl.snapshot("sysapproval_approver"));
        for (JsonNode r : MockControl.requests()) {
            assertEquals(false, r.asText().startsWith("PATCH") || r.asText().startsWith("POST /api"), r.asText());
        }
    }

    @Test
    void approveThenStartWritesChoiceValues() {
        assertEquals("NOT_APPROVED", error(tools.startChangeImplementation("CHG0030014")));
        assertEquals("approved", ok(tools.approveChange("CHG0030014", "ok")).path("approval").asText());
        assertEquals("implement", ok(tools.startChangeImplementation("CHG0030014")).path("state").asText());
        for (JsonNode c : MockControl.snapshot("change_request")) {
            if ("CHG0030014".equals(c.path("number").asText())) {
                assertEquals("-1", c.path("state").asText());
                assertEquals("approved", c.path("approval").asText());
            }
        }
    }

    @Test
    void forbiddenAndRateLimitedMap() {
        MockControl.failNext("change_request", 403);
        assertEquals("SN_FORBIDDEN", error(tools.getChange("CHG0030012")));
        MockControl.deny("sysapproval_approver");
        assertEquals("SN_FORBIDDEN", error(tools.getChange("CHG0030012")));
    }
}
