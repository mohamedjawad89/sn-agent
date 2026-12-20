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
        assertTrue(none.approvalPrerequisiteWarning(c).orElseThrow().contains("no assignment group is configured"));
    }

    @Test
    void unknownGroupLeavesItEmptyAndTheCreateStillWorks() {
        SnChangeStore other = new SnChangeStore(new SnClient(SnSettings.oauth(mock.url(), SnMock.CLIENT_ID,
                SnMock.CLIENT_SECRET, Optional.empty()).withChangeGroup("No Such Group")), Clock.systemUTC());
        Change c = other.create(rollback());
        assertEquals("new", c.state());
        assertEquals("", row(c.number()).path("assignment_group").asText(""));
        String w = other.approvalPrerequisiteWarning(c).orElseThrow();
        assertTrue(w.contains("'No Such Group' was not found") && w.contains("may refuse to approve"), w);
        assertTrue(changes.approvalPrerequisiteWarning(changes.create(rollback())).isEmpty());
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

    /** Runs the action with every desk.itsm log line captured; returns the lines. */
    static List<String> logged(Runnable action) {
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
            action.run();
        } finally {
            log.removeHandler(capture);
            log.setLevel(before);
        }
        return lines;
    }

    @Test
    void aRefusalAfterAuthorizeSaysTheChangeMovedAndLogsTheReason() {
        mock.instanceLike(true);
        SnChangeStore none = new SnChangeStore(new SnClient(SnSettings.oauth(mock.url(), SnMock.CLIENT_ID,
                SnMock.CLIENT_SECRET, Optional.empty()).withChangeGroup(null)), Clock.systemUTC());
        Change c = none.create(rollback());
        ToolError[] e = new ToolError[1];
        List<String> lines = logged(() -> e[0] = assertThrows(ToolError.class,
                () -> none.updateState(c.number(), "scheduled", "approved")));
        assertEquals(ToolError.SN_FORBIDDEN, e[0].code());
        String said = e[0].detail();
        assertTrue(said.startsWith("ServiceNow refused the update of change_request: a field the instance requires is missing"), said);
        assertTrue(said.contains("Change " + c.number() + " is not approved, but it may have moved part way"), said);
        assertTrue(said.contains("it now reads state authorize, approval requested"), said);
        assertTrue(said.contains("Check it in ServiceNow before trying again"), said);
        assertTrue(lines.stream().anyMatch(l -> l.contains("PATCH change_request: 403 (a required field is missing)")),
                lines.toString());
        assertTrue(lines.stream().anyMatch(l -> l.contains("attempting New -> Assess -> Authorize")), lines.toString());
        assertEquals("-3", row(c.number()).path("state").asText());   // the steps before the refusal stay done
    }

    @Test
    void aRefusalAfterAssessSaysTheChangeMoved() {
        mock.instanceLike(true);
        Change c = changes.create(rollback());
        // PATCH 1 (New -> Authorize) reaches the change model and is refused there, PATCH 2 (Assess) passes,
        // PATCH 3 (Authorize) is refused by access control
        mock.failAfter("PATCH", "change_request", 403, 2);
        ToolError e = assertThrows(ToolError.class, () -> changes.updateState(c.number(), "scheduled", "approved"));
        assertEquals(ToolError.SN_FORBIDDEN, e.code());
        assertTrue(e.detail().startsWith("ServiceNow denied access to change_request"), e.detail());
        assertTrue(e.detail().contains("it now reads state assess, approval requested"), e.detail());
        assertTrue(e.detail().contains("may have moved part way"), e.detail());
        assertEquals("-4", row(c.number()).path("state").asText());
    }

    @Test
    void anAccessRefusalOfTheFirstStepIsNotTakenForTheChangeModel() {
        Change c = changes.create(rollback());
        mock.failNext("PATCH", "change_request", 403);   // "insufficient rights": access control, not the model
        long before = patches();
        ToolError e = assertThrows(ToolError.class, () -> changes.updateState(c.number(), "scheduled", "approved"));
        assertTrue(e.detail().startsWith("ServiceNow denied access to change_request"), e.detail());
        assertTrue(e.detail().contains("it now reads state new"), e.detail());
        assertEquals(1, patches() - before);             // no attempt through Assess
    }

    @Test
    void anEchoedCredentialNeverReachesTheLog() {
        String secret = "Invented-Secret-7Qp2-xx";
        String token = "AbCdEf0123456789GhIjKlMn0987654321";
        String jwt = "eyJhbGciOiJSUzI1NiJ9.eyJzdWIiOiJsZW5hIn0.c2lnbmF0dXJlLXZhbHVl";
        mock.clientSecret(secret);
        try {
            echoedCredential(secret, token, jwt);
        } finally {
            mock.clientSecret(SnMock.CLIENT_SECRET);
        }
    }

    private void echoedCredential(String secret, String token, String jwt) {
        SnChangeStore own = new SnChangeStore(new SnClient(SnSettings.oauth(mock.url(), SnMock.CLIENT_ID, secret,
                Optional.empty())), Clock.systemUTC());
        Change c = own.create(rollback());
        mock.faultText("Operation Failed: request had Authorization: Bearer " + token,
                "client_secret=" + secret + "; password: hunter2pass; id_token " + jwt + "; raw " + secret);
        mock.failNext("PATCH", "change_request", 403);
        ToolError[] e = new ToolError[1];
        List<String> lines = logged(() -> e[0] = assertThrows(ToolError.class,
                () -> own.updateState(c.number(), "scheduled", "approved")));
        String all = String.join("\n", lines) + "\n" + e[0].json();
        for (String leak : List.of(secret, token, jwt, "hunter2pass")) {
            assertFalse(all.contains(leak), "leaked " + leak + " in: " + all);
        }
        assertTrue(lines.stream().anyMatch(l -> l.endsWith("PATCH change_request: 403 (access refused)")), lines.toString());
    }

    @Test
    void aQuotedOrSingleQuotedTokenKeyNeverReachesTheLog() {
        String alpha = "abcdefghijklmnopqrstuvwx";            // no digit, no JWT shape, no Bearer prefix
        Change c = changes.create(rollback());
        for (String detail : List.of("request {\"access_token\":\"" + alpha + "\"}", "request {'access_token':'" + alpha + "'}",
                "request {\"refresh_token\" : \"" + alpha + "\"}", "access_token " + alpha, "token=" + alpha)) {
            mock.faultText("Operation Failed: " + detail, detail);
            mock.failNext("PATCH", "change_request", 403);
            ToolError[] e = new ToolError[1];
            List<String> lines = logged(() -> e[0] = assertThrows(ToolError.class,
                    () -> changes.updateState(c.number(), "scheduled", "approved")));
            String all = String.join("\n", lines) + "\n" + e[0].json();
            assertFalse(all.contains(alpha), "leaked the token of " + detail + " in: " + all);
            assertFalse(all.contains("access_token") || all.contains("refresh_token"), all);
        }
    }

    @Test
    void anApprovalThatCommittedButCouldNotBeReadBackSaysItIsApproved() {
        Change c = changes.create(rollback());
        // GETs of the approval: 1 find by number, 2 read back Authorize, 3 read back Scheduled (fails, and its retry),
        // 4 the recovery read
        mock.failAfter("GET", "change_request", 500, 2, 2);
        ToolError e = assertThrows(ToolError.class, () -> changes.updateState(c.number(), "scheduled", "approved"));
        String said = e.detail();
        assertTrue(said.contains("Change " + c.number() + " was approved in ServiceNow although that could not be"
                + " confirmed at the time: it now reads state scheduled, approval approved"), said);
        assertFalse(said.contains("is not approved"), said);
        assertTrue(said.contains("Check it in ServiceNow before trying again"), said);
        assertEquals("-2", row(c.number()).path("state").asText());
        assertEquals("approved", row(c.number()).path("approval").asText());
    }

    @Test
    void anApprovalWhoseRecoveryReadAlsoFailsClaimsNeitherWay() {
        Change c = changes.create(rollback());
        mock.failAfter("GET", "change_request", 500, 2, 4);   // the read back of Scheduled and the recovery read fail
        ToolError e = assertThrows(ToolError.class, () -> changes.updateState(c.number(), "scheduled", "approved"));
        String said = e.detail();
        assertTrue(said.contains("Whether change " + c.number() + " was approved could not be confirmed: it could not"
                + " be read back"), said);
        assertFalse(said.contains("is not approved"), said);
        assertFalse(said.contains("was approved in ServiceNow"), said);
        assertTrue(said.contains("Check it in ServiceNow before trying again"), said);
        assertEquals("approved", row(c.number()).path("approval").asText());   // it did commit
    }

    @Test
    void aFailedFinalWriteThatDidNotCommitSaysNotApproved() {
        Change c = changes.create(rollback());
        mock.failAfter("PATCH", "change_request", 500, 1);   // Authorize passes, the Scheduled write fails
        ToolError e = assertThrows(ToolError.class, () -> changes.updateState(c.number(), "scheduled", "approved"));
        assertTrue(e.detail().contains("is not approved, but it may have moved part way before the failure: it now"
                + " reads state authorize, approval requested"), e.detail());
    }

    @Test
    void theGroupWarningIsBestEffortWhenItsReadFails() {
        Change c = changes.create(rollback());
        mock.failNext("GET", "change_request", 403);
        Optional<String> w = changes.approvalPrerequisiteWarning(c);
        assertTrue(w.isPresent() && w.get().contains("was created, but its assignment group could not be checked"),
                w.toString());
    }
}
