package desk.itsm.mock;

import java.time.Instant;
import java.util.HashMap;
import java.util.Map;
import java.util.Optional;

import com.fasterxml.jackson.databind.ObjectMapper;
import com.fasterxml.jackson.databind.node.ObjectNode;

import desk.itsm.common.data.DataSet;
import desk.itsm.common.model.Approval;
import desk.itsm.common.model.Change;
import desk.itsm.common.model.Ci;
import desk.itsm.common.model.Incident;
import desk.itsm.common.model.Note;
import desk.itsm.common.model.Relation;
import desk.itsm.common.sn.SnMaps;
import desk.itsm.common.sn.SnSeedNames;
import desk.itsm.common.sn.SnSettings;

/**
 * Loads the shared data set into the mock in process, with the same field mapping as
 * {@code scripts/itsm-seed.sh} uses against an instance: choice values from {@link SnMaps}, incidents with impact
 * and urgency (the mock derives priority), every incident and change tagged with {@code correlation_id}, sys_ids
 * derived from the data set's stable keys.
 */
public final class MockSeed {

    private static final ObjectMapper JSON = new ObjectMapper();

    private MockSeed() {
    }

    /** Seeds the packaged data set, relative times anchored at now. */
    public static void load(SnMock mock) {
        load(mock, DataSet.load(Optional.empty(), Instant.now(), DataSet.SERVICES, DataSet.RELATIONS,
                DataSet.CHANGES, DataSet.INCIDENTS, DataSet.ARTICLES), SnMaps.defaults(), SnSettings.DEFAULT_TAG);
    }

    public static void load(SnMock mock, DataSet d, SnMaps maps, String tag) {
        Map<String, String> ciByName = new HashMap<>();
        for (Ci c : d.services()) {
            ObjectNode n = node("sys_id", c.sysId(), "name", c.name(), "sys_class_name", c.sysClassName(),
                    "operational_status", maps.toInstance(SnMaps.CI_STATUS, c.operationalStatus()),
                    "owned_by", c.ownedBy());
            ciByName.put(c.name(), mock.insert("cmdb_ci", n));
        }
        String dependsOn = mock.snapshot("cmdb_rel_type").stream()
                .filter(t -> SnSeedNames.DEPENDS_ON.equals(t.path("name").asText())).findFirst()
                .map(t -> t.path("sys_id").asText()).orElseThrow();
        for (Relation r : d.relations()) {
            mock.insert("cmdb_rel_ci", node("parent", ciByName.get(r.parent()), "child", ciByName.get(r.child()),
                    "type", dependsOn));
        }
        Map<String, String> users = new HashMap<>();
        mock.snapshot("sys_user").forEach(u -> users.put(u.path("user_name").asText(), u.path("sys_id").asText()));
        Map<String, String> changeIds = new HashMap<>();
        d.changes().forEach(c -> changeIds.put(c.number(), c.sysId()));
        Map<String, String> incidentIds = new HashMap<>();
        d.incidents().forEach(i -> incidentIds.put(i.number(), i.sysId()));
        for (Change c : d.changes()) {
            ObjectNode n = node("sys_id", c.sysId(), "number", c.number(), "short_description", c.shortDescription(),
                    "description", c.description(), "type", c.type(),
                    "state", maps.toInstance(SnMaps.CHANGE_STATE, c.state()),
                    "approval", maps.toInstance(SnMaps.APPROVAL_STATE, c.approval()),
                    "cmdb_ci", ciByName.get(c.cmdbCi()), "start_date", time(c.startDate()),
                    "end_date", time(c.endDate()), "requested_by_date", time(c.requestedAt()),
                    "parent", c.relatedIncident() == null ? null : incidentIds.get(c.relatedIncident()),
                    "backout_plan", c.rollbackOf() == null ? null : SnSeedNames.ROLLBACK_PREFIX + c.rollbackOf(),
                    "correlation_id", tag);
            mock.insert("change_request", n);
            for (Approval a : c.approvals()) {
                mock.insert("sysapproval_approver", node("sysapproval", c.sysId(), "approver", users.get(a.approver()),
                        "state", maps.toInstance(SnMaps.APPROVAL_STATE, a.state())));
            }
            for (Note w : c.workNotes()) {
                mock.journal("change_request", c.sysId(), w.text(), w.at());
            }
        }
        for (Incident i : d.incidents()) {
            String[] iu = maps.impactUrgency(i.priority());
            ObjectNode n = node("sys_id", i.sysId(), "number", i.number(), "short_description", i.shortDescription(),
                    "description", i.description(), "impact", iu[0], "urgency", iu[1],
                    "state", maps.toInstance(SnMaps.INCIDENT_STATE, i.state()), "cmdb_ci", ciByName.get(i.cmdbCi()),
                    "opened_at", time(i.openedAt()),
                    "rfc", i.relatedChange() == null ? null : changeIds.get(i.relatedChange()),
                    "close_code", i.closeCode() == null ? null : maps.toInstance(SnMaps.CLOSE_CODE, i.closeCode()),
                    "close_notes", i.closeNotes(), "caller_id", users.get(SnSeedNames.CALLER), "correlation_id", tag);
            mock.insert("incident", n);
            for (Note w : i.workNotes()) {
                mock.journal("incident", i.sysId(), w.text(), w.at());
            }
        }
        d.articles().forEach(a -> mock.insert("kb_knowledge", node("sys_id", a.sysId(), "number", a.number(),
                "short_description", a.shortDescription(), "text", "<p>" + a.text() + "</p>",
                "kb_category", a.kbCategory(), "workflow_state", a.workflowState())));
    }

    /** Untagged records that belong to someone else on the instance: writes must refuse them. */
    public static void foreign(SnMock mock) {
        mock.insert("incident", node("number", "INC0009001", "short_description", "Printer on floor 3 jams",
                "description", "Not a demo record.", "impact", "3", "urgency", "3", "state", "2"));
        mock.insert("change_request", node("number", "CHG0009001", "short_description", "Office Wi-Fi firmware",
                "description", "Not a demo record.", "type", "normal", "state", "-5", "approval", "requested",
                "requested_by_date", SnMock.fmt(Instant.now())));
        mock.insert("change_request", node("number", "CHG0009002", "short_description", "Other team's tagged change",
                "description", "Tagged by another tool.", "type", "normal", "state", "-5", "approval", "requested",
                "correlation_id", "OTHER-TOOL"));
    }

    private static String time(Instant t) {
        return t == null ? null : SnMock.fmt(t);
    }

    private static ObjectNode node(String... kv) {
        ObjectNode n = JSON.createObjectNode();
        for (int i = 0; i < kv.length; i += 2) {
            if (kv[i + 1] != null) {
                n.put(kv[i], kv[i + 1]);
            }
        }
        return n;
    }
}
