package desk.itsm.common.sn;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import org.junit.jupiter.api.Test;

/** The 403 reason: what the person is told, and what the log may hold (invented values only). */
class SnRefusalTextTest {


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
    void onlyTheFixedKindIsKept() {
        String alpha = "abcdefghijklmnopqrstuvwx";
        for (String reason : new String[] {"request {\"access_token\":\"" + alpha + "\"}",
                "request {'access_token':'" + alpha + "'} mandatory", "Change Model: Check State Transition " + alpha}) {
            SnClient.Refusal k = SnClient.Refusal.of(reason);
            assertFalse(k.logged.contains(alpha) || k.said("change_request").contains(alpha), reason);
        }
        assertEquals("access refused", SnClient.Refusal.of("ACL Exception").logged);
        assertEquals("a required field is missing", SnClient.Refusal.of("fields are mandatory: Assignment group").logged);
        assertEquals("change model refused the state change", SnClient.Refusal.of("Check State Transition").logged);
    }

    @Test
    void reasonTextIsOneLine() {
        assertEquals("a: b c", SnClient.reasonText("{\"error\":{\"message\":\"a\",\"detail\":\"b\\nc\"}}"));
        assertEquals("", SnClient.reasonText("<html>not json</html>"));
    }
}
