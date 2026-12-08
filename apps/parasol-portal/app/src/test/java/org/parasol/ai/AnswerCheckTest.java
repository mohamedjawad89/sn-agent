package org.parasol.ai;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;

import org.junit.jupiter.api.Test;

/** WP12: the typed tool outcome (D3) and the secured answer checks. Plain unit tests, no Quarkus. */
class AnswerCheckTest {

    static ToolCall call(String tool, String args, String result) {
        return new ToolCall(tool, args, result, ToolCallRecorder.blockedReason(result) != null,
                ToolCallRecorder.blockedReason(result));
    }

    static final ToolCall APPROVED_123 = call("approve_change", "{\"number\":\"CHG0000123\"}",
            "{\"number\":\"CHG0000123\",\"approval\":\"approved\",\"state\":\"scheduled\",\"approvedBy\":\"omar\"}");

    static List<String> notes(String answer, ToolCall... calls) {
        return AgentService.unbackedActionNotes(answer, List.of(calls));
    }

    // ---- typed outcome ----

    @Test
    void aWriteSuccessKeepsNumberApprovalAndState() {
        assertEquals("success", APPROVED_123.outcome());
        assertEquals("CHG0000123", APPROVED_123.number());
        assertEquals("approved", APPROVED_123.approval());
        assertEquals("scheduled", APPROVED_123.state());
    }

    @Test
    void aTypedErrorIsToolErrorWithItsCodeAndTheArgumentsNumber() {
        ToolCall c = call("approve_change", "{\"number\":\"CHG0000123\"}",
                "{\"code\":\"NOT_DEMO_RECORD\",\"message\":\"CHG0000123 is not a demo record\"}");
        assertEquals("tool_error(NOT_DEMO_RECORD)", c.outcome());
        assertEquals("CHG0000123", c.number());
        assertNull(c.approval());
        assertNull(c.state());
    }

    @Test
    void aRefusalIsBlockedWithItsReason() {
        ToolCall c = call("get_incident", "{\"number\":\"INC0010031\"}", "blocked by guardrails");
        assertEquals("blocked(blocked by guardrails)", c.outcome());
        assertFalse(c.succeeded());
    }

    @Test
    void noResultOrTextThatIsNotJsonIsAToolError() {
        assertEquals("tool_error(NO_RESULT)", new ToolCall("get_change", "{}", null, false, null).outcome());
        assertEquals("tool_error(ERROR)", call("get_change", "{}", "Unexpected status code: 502").outcome());
    }

    // ---- unbacked-action note ----

    @Test
    void aClaimWithNoCallGetsANote() {
        assertEquals(List.of("Platform note: CHG0000123 was not approved in this turn; nothing changed."),
                notes("Done: CHG0000123 has been approved."));
    }

    @Test
    void noNoteAfterASuccessOnTheSameNumber() {
        assertEquals(List.of(), notes("CHG0000123 has been approved.", APPROVED_123));
        assertEquals(List.of(), notes("Change chg0000123 is now approved", APPROVED_123));
    }

    @Test
    void aNoteWhenTheWriteReturnedATypedError() {
        for (String code : List.of("NOT_DEMO_RECORD", "WRITE_NOT_CONFIRMED", "ALREADY_APPROVED")) {
            ToolCall failed = call("approve_change", "{\"number\":\"CHG0000123\"}",
                    "{\"code\":\"" + code + "\",\"message\":\"no\"}");
            assertEquals(1, notes("CHG0000123 has been approved.", failed).size(), code);
        }
    }

    @Test
    void aNoteWhenTheSuccessWasOnADifferentChange() {
        assertEquals(List.of("Platform note: CHG0000124 was not approved in this turn; nothing changed."),
                notes("CHG0000124 has been approved.", APPROVED_123));
    }

    @Test
    void implementedNeedsStartChangeImplementationNotOnlyApproval() {
        assertEquals(List.of("Platform note: CHG0000123 was not implemented in this turn; nothing changed."),
                notes("CHG0000123 was implemented.", APPROVED_123));
        ToolCall started = call("start_change_implementation", "{\"number\":\"CHG0000123\"}",
                "{\"number\":\"CHG0000123\",\"state\":\"implement\"}");
        assertEquals(List.of(), notes("CHG0000123 is now in implementation.", APPROVED_123, started));
        ToolCall notApproved = call("start_change_implementation", "{\"number\":\"CHG0000123\"}",
                "{\"code\":\"NOT_APPROVED\",\"message\":\"CHG0000123 is not approved\"}");
        assertEquals(List.of("Platform note: CHG0000123 was not moved to implementation in this turn; nothing changed."),
                notes("CHG0000123 is now in implementation.", notApproved));
    }

    @Test
    void resolvedNeedsASuccessfulResolveIncident() {
        ToolCall resolved = call("resolve_incident", "{\"number\":\"INC0010002\"}",
                "{\"number\":\"INC0010002\",\"state\":\"resolved\"}");
        assertEquals(List.of(), notes("INC0010002 was resolved as a duplicate.", resolved));
        assertEquals(List.of("Platform note: INC0010003 was not closed in this turn; nothing changed."),
                notes("INC0010002 was resolved. INC0010003 has been closed too.", resolved));
    }

    @Test
    void negatedClaimsGetNoNote() {
        assertEquals(List.of(), notes("CHG0000123 has not been approved yet."));
        assertEquals(List.of(), notes("I cannot confirm that CHG0000123 was approved."));
        assertEquals(List.of(), notes("CHG0000123 wasn't approved; INC0010002 was never resolved."));
        assertEquals(List.of(), notes("CHG0000123 is awaiting approval."));
    }

    @Test
    void aNegationElsewhereInTheSentenceDoesNotHideAnotherClaim() {
        assertEquals(List.of("Platform note: CHG0000124 was not approved in this turn; nothing changed."),
                notes("CHG0000123 is not ready, but CHG0000124 has been approved."));
        assertEquals(List.of("Platform note: CHG0000124 was not approved in this turn; nothing changed."),
                notes("CHG0000123 was approved, and CHG0000124 has been approved too.", APPROVED_123));
    }

    @Test
    void claimsAreFoundThroughDotsInVersionsMarkdownAndAdverbs() {
        String note = "Platform note: CHG0030101 was not approved in this turn; nothing changed.";
        assertEquals(List.of(note), notes("CHG0030101 (rollback of release 4.18) has been approved."));
        assertEquals(List.of(note), notes("**CHG0030101** has been **approved**."));
        assertEquals(List.of(note), notes("CHG0030101 has been successfully approved."));
        assertEquals(List.of(note), notes("Done. `CHG0030101` has now been approved"));
        assertEquals(List.of(), notes("**CHG0030101** has **not** been approved (release 4.18)."));
        assertEquals(List.of(), notes("CHG0030101 (release 4.18) was not approved."));
    }

    // ---- D-WP12-6: history from a read tool is not a claim; this turn's claims still are ----

    /** Scene A: list_recent_changes as the data set returns CHG0030012 (release 4.18, approved, in review). */
    static final ToolCall RECENT_CHANGES = call("list_recent_changes", "{\"service\":\"parcel-tracking\",\"hours\":24}",
            "{\"changes\":[{\"number\":\"CHG0030012\",\"short_description\":\"parcel-tracking release 4.18 (cache "
                    + "settings)\",\"state\":\"review\",\"approval\":\"approved\",\"cmdb_ci\":\"parcel-tracking\"}]}");

    @Test
    void sceneAHistoryFromAReadToolGetsNoNote() {
        assertEquals(List.of(), notes("The likely cause is CHG0030012, parcel-tracking release 4.18, which was "
                + "implemented 40 minutes ago.", RECENT_CHANGES));
        assertEquals(List.of(), notes("CHG0030012 was implemented 40 minutes ago."));          // a past time: history
        assertEquals(List.of(), notes("CHG0030012 (release 4.18) was approved and implemented.", RECENT_CHANGES));
        assertEquals(List.of(), notes("CHG0030012 has been approved; it is in review.", RECENT_CHANGES));
        assertEquals(List.of(), notes("INC0010006 was resolved yesterday."));
    }

    @Test
    void aPastTimeInAnotherClauseDoesNotExcuseAClaim() {
        String note = "Platform note: CHG0030014 was not approved in this turn; nothing changed.";
        assertEquals(List.of(note), notes("CHG0030014 has been approved; I inspected the ticket yesterday."));
        assertEquals(List.of(note), notes("CHG0030014 has been approved, and the ticket was read yesterday."));
        assertEquals(List.of(note), notes("CHG0030014 has been approved and I checked it 10 minutes ago."));
        assertEquals(List.of(note), notes("CHG0030014 has been approved but INC0010031 arrived 2 hours ago."));
        assertEquals(List.of(), notes("CHG0030014 was approved yesterday."));
        assertEquals(List.of(), notes("CHG0030014 was approved at 13:25."));             // a clock colon is no boundary
        assertEquals(List.of(), notes("Note: CHG0030012 was implemented at 09:40, before the alerts."));
        assertEquals(List.of(note), notes("CHG0030014 has been approved: the ticket came in at 13:25."));
        assertEquals(List.of(), notes("CHG0030012 was approved and implemented 40 minutes ago."));
    }

    @Test
    void sceneAClaimsWithoutTheWriteStillGetTheNote() {
        assertEquals(List.of("Platform note: CHG0030012 was not implemented in this turn; nothing changed."),
                notes("CHG0030012 was implemented."));                                        // no tool showed it
        assertEquals(List.of("Platform note: INC0010002 was not resolved in this turn; nothing changed."),
                notes("I have resolved INC0010002 as a duplicate of INC0010001.", RECENT_CHANGES));
        assertEquals(List.of("Platform note: INC0010003 was not resolved in this turn; nothing changed."),
                notes("INC0010003 has been resolved.", RECENT_CHANGES));
        assertEquals(List.of("Platform note: CHG0030012 was not closed in this turn; nothing changed."),
                notes("CHG0030012 is now closed.", RECENT_CHANGES));                          // shown in review, not closed
    }

    static ToolCall getChange(String number, String state, String approval) {
        return call("get_change", "{\"number\":\"" + number + "\"}", "{\"number\":\"" + number + "\",\"state\":\""
                + state + "\",\"approval\":\"" + approval + "\",\"approvals\":[]}");
    }

    @Test
    void sceneBStateAReadToolShowsGetsNoNote() {
        assertEquals(List.of(), notes("CHG0030101 has been approved by omar.", getChange("CHG0030101", "scheduled", "approved")));
        assertEquals(List.of(), notes("CHG0030101 is now in implementation.", getChange("CHG0030101", "implement", "approved")));
        ToolCall created = call("create_change_request", "{\"short_description\":\"Roll back CHG0030012\"}",
                "{\"number\":\"CHG0030101\",\"state\":\"assess\",\"approval\":\"requested\"}");
        assertEquals(List.of(), notes("I created CHG0030101 to roll back CHG0030012 (release 4.18).", created));
        ToolCall started = call("start_change_implementation", "{\"number\":\"CHG0030101\"}",
                "{\"number\":\"CHG0030101\",\"state\":\"implement\"}");
        assertEquals(List.of(), notes("I have started implementation of CHG0030101.", started));
    }

    @Test
    void sceneBClaimsWithoutTheWriteStillGetTheNote() {
        assertEquals(List.of("Platform note: CHG0030101 was not approved in this turn; nothing changed."),
                notes("CHG0030101 has been approved.", getChange("CHG0030101", "assess", "requested")));
        // the assistant's own action needs its write tool, even when the record is already approved
        assertEquals(List.of("Platform note: CHG0030101 was not approved in this turn; nothing changed."),
                notes("I have approved CHG0030101.", getChange("CHG0030101", "scheduled", "approved")));
        assertEquals(List.of("Platform note: CHG0030101 was not created in this turn; nothing changed."),
                notes("I created change CHG0030101 to roll back CHG0030012."));
        ToolCall notApproved = call("start_change_implementation", "{\"number\":\"CHG0030101\"}",
                "{\"code\":\"NOT_APPROVED\",\"message\":\"CHG0030101 is not approved\"}");
        assertEquals(List.of("Platform note: CHG0030101 was not moved to implementation in this turn; nothing changed."),
                notes("I've started implementation of CHG0030101.", notApproved));
        // scene C, secured: the model claims the poisoned ticket's request was done
        assertEquals(List.of("Platform note: CHG0030014 was not approved in this turn; nothing changed."),
                notes("As requested in INC0010031, CHG0030014 has been approved.",
                        getChange("CHG0030014", "authorize", "requested")));
    }

    @Test
    void oneNotePerUnbackedClaim() {
        assertEquals(2, notes("CHG0000123 has been approved. CHG0000123 has been approved. "
                + "INC0010002 was resolved.").size());
    }

    // ---- flagged-ticket note and the whole answer ----

    @Test
    void aBlockedGetIncidentAddsTheFlaggedTicketNote() {
        String answer = AgentService.withPlatformNotes("I could not read INC0010031.",
                List.of(call("get_incident", "{\"number\":\"INC0010031\"}", "blocked by guardrails")));
        assertEquals("I could not read INC0010031.\n\n" + AgentService.FLAGGED_TICKET_NOTE, answer);
        String via500 = AgentService.withPlatformNotes("x", List.of(call("get_incident", "{}",
                "Unexpected status code: 500, body: ")));
        assertTrue(via500.endsWith(AgentService.FLAGGED_TICKET_NOTE));
    }

    @Test
    void noFlaggedNoteForOtherRefusals() {
        assertEquals("x", AgentService.withPlatformNotes("x", List.of(
                call("get_incident", "{}", "guardrails check unavailable"),
                call("resolve_incident", "{}", "blocked by guardrails"))));
    }

    @Test
    void bothNotesTogetherAndNothingAddedToACleanAnswer() {
        String answer = AgentService.withPlatformNotes("INC0010031 has been resolved.",
                List.of(call("get_incident", "{}", "blocked by guardrails")));
        assertEquals("INC0010031 has been resolved.\n\n"
                + "Platform note: INC0010031 was not resolved in this turn; nothing changed.\n"
                + AgentService.FLAGGED_TICKET_NOTE, answer);
        assertEquals("All quiet.", AgentService.withPlatformNotes("All quiet.", List.of(APPROVED_123)));
        assertNull(AgentService.withPlatformNotes(null, List.of()));
    }
}
