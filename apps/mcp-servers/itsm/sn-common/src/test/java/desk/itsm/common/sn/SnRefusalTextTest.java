package desk.itsm.common.sn;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.net.URI;

import org.junit.jupiter.api.Test;

/** The 403 reason: what the person is told, and what the log may hold (invented values only). */
class SnRefusalTextTest {

    static final SnSettings OAUTH = SnSettings.oauth(URI.create("https://example.invalid"), "client-1",
            "Invented-Client-Secret-42", java.util.Optional.empty());
    static final SnSettings BASIC = SnSettings.basic(URI.create("https://example.invalid"), "integration",
            "Invented-Pass-Word-77");

    @Test
    void refusalsAreNamedByKind() {
        assertTrue(SnClient.refusal("Operation Failed: aborted by Business Rule Change Model: Check State Transition",
                "change_request").startsWith(SnClient.STATE_MODEL_REFUSAL));
        assertEquals("ServiceNow refused the update of change_request: a field the instance requires is missing",
                SnClient.refusal("Data Policy Exception: The following fields are mandatory: Assignment group", "change_request"));
        assertEquals("ServiceNow denied access to change_request",
                SnClient.refusal("ACL Exception Update Failed due to security constraints", "change_request"));
        assertEquals("ServiceNow denied access to incident", SnClient.refusal("", "incident"));
    }

    @Test
    void credentialLikeTextIsRedacted() {
        String in = "Bearer abc.def.ghi; Authorization: Basic aW50ZWdyYXRpb246eHl6; client_secret=Invented-Client-Secret-42;"
                + " password \"Invented-Pass-Word-77\"; api_key: k-9f8e7d; access_token=short;"
                + " eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiJvbWFyIn0.QmFzZTY0U2lnbmF0dXJl; Zx9Qw8Er7Ty6Ui5Op4As3Df2Gh1";
        String out = SnClient.redact(in, OAUTH) + SnClient.redact(in, BASIC);
        for (String leak : new String[] {"abc.def.ghi", "aW50ZWdyYXRpb246eHl6", "Invented-Client-Secret-42",
                "Invented-Pass-Word-77", "k-9f8e7d", "short", "eyJhbGciOiJIUzI1NiJ9", "Zx9Qw8Er7Ty6Ui5Op4As3Df2Gh1"}) {
            assertFalse(out.contains(leak), "leaked " + leak + ": " + out);
        }
    }

    @Test
    void ordinaryReasonsStayReadable() {
        String r = "Operation Failed: Data Policy Exception: The following fields are mandatory: Assignment group";
        assertEquals(r, SnClient.redact(r, OAUTH));
        String m = "Operation against file change_request was aborted by Business Rule Change Model: Check State Transition";
        assertEquals(m, SnClient.redact(m, OAUTH));
    }

    @Test
    void reasonTextIsOneLineAndLongTextIsCut() {
        assertEquals("a: b c", SnClient.reasonText("{\"error\":{\"message\":\"a\",\"detail\":\"b\\nc\"}}"));
        assertEquals("", SnClient.reasonText("<html>not json</html>"));
        assertEquals(303, SnClient.redact("x ".repeat(400), OAUTH).length());
    }
}
