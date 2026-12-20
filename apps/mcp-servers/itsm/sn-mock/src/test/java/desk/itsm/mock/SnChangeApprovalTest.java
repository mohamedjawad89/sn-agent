package desk.itsm.mock;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.Clock;
import java.util.ArrayList;
import java.util.List;
import java.util.Optional;
import java.util.logging.Handler;
import java.util.logging.Level;
import java.util.logging.LogRecord;
import java.util.logging.Logger;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import com.fasterxml.jackson.databind.node.ObjectNode;

import desk.itsm.common.ToolError;
import desk.itsm.common.model.Change;
import desk.itsm.common.sn.SnChangeStore;
import desk.itsm.common.sn.SnClient;
import desk.itsm.common.sn.SnSettings;
import desk.itsm.common.store.ChangeStore;

/**
 * A change the desk creates can be approved on an instance whose change model wants an assignment group before
 * Scheduled and moves one step at a time (the mock's instance-like mode).
 */
class SnChangeApprovalTest {

    static SnMock mock;
    SnClient client;
    SnChangeStore changes;

    @BeforeAll
    static void start() {
        mock = SnMock.start();
    }

    @AfterAll
    static void stop() {
        mock.close();
    }

    @BeforeEach
    void seed() {
        mock.reset();
        MockSeed.load(mock);
        client = new SnClient(SnSettings.oauth(mock.url(), SnMock.CLIENT_ID, SnMock.CLIENT_SECRET, Optional.empty()));
        changes = new SnChangeStore(client, Clock.systemUTC());
    }

    static ChangeStore.NewChange rollback() {
        return new ChangeStore.NewChange("Roll back CHG0030012", "Redeploy the previous tracking cache.", "emergency",
                "package-tracking", "CHG0030012", "INC0010001");
    }

    static ObjectNode row(String number) {
        return mock.snapshot("change_request").stream().filter(n -> number.equals(n.path("number").asText()))
                .findFirst().orElseThrow();
    }

    static String groupId() {
        return mock.snapshot("sys_user_group").stream()
                .filter(g -> SnMock.CHANGE_GROUP.equals(g.path("name").asText()))
                .map(g -> g.path("sys_id").asText()).findFirst().orElseThrow();
    }

    static long patches() {
        return mock.requests().stream().filter(r -> r.startsWith("PATCH ") && r.contains("change_request")).count();
    }

    @Test
    void createSetsTheChangeAssignmentGroup() {
        Change c = changes.create(rollback());
        assertEquals(groupId(), row(c.number()).path("assignment_group").asText());
    }

    @Test
    void noGroupWhenSetToNone() {
        SnChangeStore none = new SnChangeStore(new SnClient(SnSettings.oauth(mock.url(), SnMock.CLIENT_ID,
                SnMock.CLIENT_SECRET, Optional.empty()).withChangeGroup(null)), Clock.systemUTC());
        Change c = none.create(rollback());
        assertEquals("", row(c.number()).path("assignment_group").asText(""));
    }

    @Test
    void unknownGroupLeavesItEmptyAndTheCreateStillWorks() {
        SnChangeStore other = new SnChangeStore(new SnClient(SnSettings.oauth(mock.url(), SnMock.CLIENT_ID,
                SnMock.CLIENT_SECRET, Optional.empty()).withChangeGroup("No Such Group")), Clock.systemUTC());
        Change c = other.create(rollback());
        assertEquals("new", c.state());
        assertEquals("", row(c.number()).path("assignment_group").asText(""));
    }

    @Test
    void aNewChangeIsApprovedOnAnInstanceLikeModel() {
        mock.instanceLike(true);
        Change c = changes.create(rollback());
        assertEquals("new", c.state());
        long before = patches();
        Change approved = changes.updateState(c.number(), "scheduled", "approved").orElseThrow();
        assertEquals("scheduled", approved.state());
        assertEquals("approved", approved.approval());
        assertEquals("-2", row(c.number()).path("state").asText());
        // New -> Authorize refused, then Assess, Authorize, and Scheduled with the approval: four PATCHes
        assertEquals(4, patches() - before);
    }

    @Test
    void anAssessChangeStepsOnceToAuthorize() {
        mock.instanceLike(true);
        Change c = changes.create(rollback());
        changes.updateState(c.number(), "assess", "requested").orElseThrow();
        long before = patches();
        changes.updateState(c.number(), "scheduled", "approved").orElseThrow();
        assertEquals(2, patches() - before);        // Assess -> Authorize, then Authorize -> Scheduled
        assertEquals("-2", row(c.number()).path("state").asText());
    }

    @Test
    void withoutTheModelNewGoesStraightToAuthorize() {
        Change c = changes.create(rollback());
        long before = patches();
        changes.updateState(c.number(), "scheduled", "approved").orElseThrow();
        assertEquals(2, patches() - before);        // New -> Authorize, then Authorize -> Scheduled
    }

    @Test
    void aMissingGroupIsRefusedAndTheReasonIsLogged() {
        mock.instanceLike(true);
        SnChangeStore none = new SnChangeStore(new SnClient(SnSettings.oauth(mock.url(), SnMock.CLIENT_ID,
                SnMock.CLIENT_SECRET, Optional.empty()).withChangeGroup(null)), Clock.systemUTC());
        Change c = none.create(rollback());
        List<String> lines = new ArrayList<>();
        Handler capture = new Handler() {
            @Override
            public void publish(LogRecord r) {
                lines.add(r.getMessage());
            }

            @Override
            public void flush() {
            }

            @Override
            public void close() {
            }
        };
        Logger log = Logger.getLogger("desk.itsm");
        Level before = log.getLevel();
        log.setLevel(Level.ALL);
        log.addHandler(capture);
        try {
            ToolError e = assertThrows(ToolError.class, () -> none.updateState(c.number(), "scheduled", "approved"));
            assertEquals(ToolError.SN_FORBIDDEN, e.code());
        } finally {
            log.removeHandler(capture);
            log.setLevel(before);
        }
        assertTrue(lines.stream().anyMatch(l -> l.contains("PATCH change_request: 403 (reason: Operation Failed: "
                + "Data Policy Exception: The following fields are mandatory: Assignment group)")), lines.toString());
        assertTrue(lines.stream().anyMatch(l -> l.contains("Check State Transition")), lines.toString());
        assertFalse(lines.stream().anyMatch(l -> l.contains(SnMock.CLIENT_SECRET + "-")));
        assertEquals("-3", row(c.number()).path("state").asText());   // stopped at Authorize, not approved
    }
}
