package desk.itsm.common.sn;

import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.Optional;

import org.junit.jupiter.api.Test;

import com.fasterxml.jackson.databind.ObjectMapper;

/** What a failed approval says from an incomplete read back of the change. */
class SnChangeFailureTextTest {

    static String said(String rowJson) throws Exception {
        Optional<SnRow> row = rowJson == null ? Optional.empty() : Optional.of(new SnRow(new ObjectMapper().readTree(rowJson)));
        return SnChangeStore.afterFailure("ServiceNow call failed (status 500)", "CHG0030021", row, SnMaps.defaults());
    }

    static void unconfirmed(String said) {
        assertTrue(said.contains("Whether change CHG0030021 was approved could not be confirmed"), said);
        assertFalse(said.contains("is not approved"), said);
        assertFalse(said.contains("was approved in ServiceNow"), said);
        assertTrue(said.contains("Check it in ServiceNow before trying again"), said);
    }

    @Test
    void aRowWithoutApprovalIsNotCalledNotApproved() throws Exception {
        String s = said("{\"state\":\"-2\"}");
        unconfirmed(s);
        assertTrue(s.contains("its read back was incomplete (it shows only state scheduled)"), s);
        assertFalse(s.contains("approval"), s.replace("was approved could", ""));
    }

    @Test
    void emptyOrUnknownFieldsAreNotReported() throws Exception {
        String s = said("{\"state\":\"\",\"approval\":\"requested\"}");
        unconfirmed(s);
        assertTrue(s.contains("(it shows only approval requested)"), s);
        String u = said("{\"state\":\"99\",\"approval\":\"weird\"}");
        unconfirmed(u);
        assertTrue(u.contains("its read back was incomplete,"), u);
        assertFalse(u.contains("99") || u.contains("weird"), u);
        unconfirmed(said("{}"));
        unconfirmed(said(null));
    }

    @Test
    void aCompleteRowIsReportedAsItReads() throws Exception {
        assertTrue(said("{\"state\":\"-3\",\"approval\":\"requested\"}").contains("is not approved, but it may have"
                + " moved part way before the failure: it now reads state authorize, approval requested"));
        assertTrue(said("{\"state\":\"-2\",\"approval\":\"approved\"}").contains("was approved in ServiceNow"));
    }
}
