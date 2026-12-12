package desk.itsm.common.sn;

import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Optional;
import java.util.logging.Logger;

import desk.itsm.common.ToolError;
import desk.itsm.common.model.Note;

/** Lookups the stores share: references by name or number, and work notes from the journal. */
public final class SnRefs {

    private static final Logger LOG = Logger.getLogger(SnRefs.class.getName());
    /** The CI table (the guide reads cmdb_ci; services, applications and databases all live under it). */
    public static final String CI_TABLE = "cmdb_ci";
    /** How many journal rows get_incident and get_change read (the guide's newest 10). */
    public static final int JOURNAL_ROWS = 10;
    /** Rows a client-side text match may scan (demo-sized tables). */
    public static final int SCAN_ROWS = 500;

    private SnRefs() {
    }

    /** sys_id of a CI by name, if one exists. */
    public static Optional<String> ciSysId(SnClient c, String name) {
        if (name == null) {
            return Optional.empty();
        }
        return c.list(CI_TABLE, QueryEncoder.query().eq("name", name), "sys_id", 1, 0).rows().stream()
                .map(r -> r.value("sys_id")).findFirst();
    }

    /** sys_id of a user by user_name, if one exists. */
    public static Optional<String> userSysId(SnClient c, String userName) {
        if (userName == null || userName.isBlank()) {
            return Optional.empty();
        }
        return c.list("sys_user", QueryEncoder.query().eq("user_name", userName), "sys_id", 1, 0).rows().stream()
                .map(r -> r.value("sys_id")).findFirst();
    }

    /**
     * The demo scope for task reads: only records whose {@code correlation_id} is the demo tag ({@code ITSM_TAG}).
     * Every read of incidents and changes starts from this, so the instance's other records never reach a tool.
     */
    public static QueryEncoder demo(SnClient c) {
        return QueryEncoder.query().eq("correlation_id", c.settings().tag());
    }

    /** One demo task record (incident, change_request) by its number; an untagged record is not found. */
    public static Optional<SnRow> demoByNumber(SnClient c, String table, String number, String fields) {
        return c.list(table, demo(c).eq("number", number), fields, 1, 0).rows().stream().findFirst();
    }

    /** One task record (incident, change_request) by its number, tagged or not (writes check the tag themselves). */
    public static Optional<SnRow> byNumber(SnClient c, String table, String number, String fields) {
        return c.list(table, QueryEncoder.query().eq("number", number), fields, 1, 0).rows().stream().findFirst();
    }

    /**
     * The work notes of a record, oldest first, from {@code sys_journal_field} (the newest 10). Null when the
     * integration may not read the journal (403): "no access" is not "no notes".
     */
    public static List<Note> workNotes(SnClient c, String sysId) {
        try {
            List<Note> notes = new ArrayList<>();
            c.list("sys_journal_field", QueryEncoder.query().eq("element_id", sysId).eq("element", "work_notes")
                    .orderByDesc("sys_created_on"), "value,sys_created_on", JOURNAL_ROWS, 0).rows()
                    .forEach(r -> notes.add(new Note(r.time("sys_created_on"), r.value("value"))));
            Collections.reverse(notes);
            return notes;
        } catch (ToolError e) {
            if (ToolError.SN_FORBIDDEN.equals(e.code())) {
                LOG.warning("ServiceNow journal (sys_journal_field) not readable by the integration: work notes left out");
                return null;
            }
            throw e;
        }
    }

    /** Plain text from an article body: tags removed, the common entities decoded, white space folded. */
    public static String plainText(String html) {
        if (html == null) {
            return null;
        }
        String t = html.replaceAll("(?is)<(script|style)[^>]*>.*?</\\1>", " ")
                .replaceAll("(?i)<br\\s*/?>|</p>|</li>|</h\\d>", "\n")
                .replaceAll("<[^>]*>", "")
                .replace("&nbsp;", " ").replace("&lt;", "<").replace("&gt;", ">").replace("&quot;", "\"")
                .replace("&#39;", "'").replace("&amp;", "&");
        return t.replaceAll("[ \\t]+", " ").replaceAll(" *\\n *", "\n").replaceAll("\\n{3,}", "\n\n").strip();
    }
}
