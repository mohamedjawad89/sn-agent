package desk.itsm.mock;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotNull;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Duration;
import java.util.List;
import java.util.Optional;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import com.fasterxml.jackson.databind.node.ObjectNode;

import desk.itsm.common.ToolError;
import desk.itsm.common.model.Approval;
import desk.itsm.common.model.Change;
import desk.itsm.common.model.Incident;
import desk.itsm.common.model.Relation;
import desk.itsm.common.sn.SnChangeStore;
import desk.itsm.common.sn.SnClient;
import desk.itsm.common.sn.SnCmdbStore;
import desk.itsm.common.sn.SnIncidentStore;
import desk.itsm.common.sn.SnKnowledgeStore;
import desk.itsm.common.sn.SnMaps;
import desk.itsm.common.sn.SnSettings;
import desk.itsm.common.store.ChangeStore;
import desk.itsm.common.store.IncidentStore;

/** The guide-check behaviour of the ServiceNow stores (HANDOVERS "R4 against the human's ServiceNow guide", rows 2-10). */
class SnStoreTest {

    static SnMock mock;
    SnClient client;
    SnIncidentStore incidents;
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
        MockSeed.foreign(mock);
        client = new SnClient(SnSettings.oauth(mock.url(), SnMock.CLIENT_ID, SnMock.CLIENT_SECRET, Optional.empty()));
        incidents = new SnIncidentStore(client);
        changes = new SnChangeStore(client, Clock.systemUTC());
    }

    static ObjectNode record(String table, String number) {
        return mock.snapshot(table).stream().filter(n -> number.equals(n.path("number").asText())).findFirst()
                .orElseThrow();
    }

    static long patches() {
        return mock.requests().stream().filter(r -> r.startsWith("PATCH")).count();
    }

    @Test
    void pagingPastFiftyGivesTheRightTotal() {
        String ci = record("incident", "INC0010001").path("cmdb_ci").asText();
        for (int i = 0; i < 60; i++) {
            ObjectNode n = client.body();
            n.put("short_description", "Zqbulk tracking report " + i);
            n.put("impact", "3");
            n.put("urgency", "3");
            n.put("cmdb_ci", ci);
            n.put("correlation_id", "DEMO-ITSM");
            mock.insert("incident", n);
        }
        var page = incidents.search(new IncidentStore.Query(null, 5, "any", "package-tracking", 20));
        assertEquals(20, page.items().size());
        assertEquals(60 + count(i -> i.priority() == 5 && "package-tracking".equals(i.cmdbCi())), page.total());
        var words = incidents.search(new IncidentStore.Query("zqbulk", null, "any", null, 20));
        assertEquals(60, words.total());           // text matched across pages (page size 20, so 3 pages)
        assertEquals(20, words.items().size());
    }

    private long count(java.util.function.Predicate<Incident> p) {
        return desk.itsm.common.data.DataSet.load(Optional.empty(), java.time.Instant.now(),
                desk.itsm.common.data.DataSet.INCIDENTS).incidents().stream().filter(p).count();
    }

    @Test
    void workNotesTailComesFromTheJournalAndIsNullOn403() {
        Incident i = incidents.get("INC0010001").orElseThrow();
        assertNotNull(i.workNotes());
        assertEquals("Reports from the north, midlands and south regions. Driver scans arrive normally.",
                i.workNotes().get(0).text());
        incidents.appendWorkNote("INC0010001", "second note");
        List<String> texts = incidents.get("INC0010001").orElseThrow().workNotes().stream().map(n -> n.text()).toList();
        assertEquals("second note", texts.get(texts.size() - 1));
        assertTrue(mock.snapshot("sys_journal_field").stream().anyMatch(j -> "second note".equals(j.path("value").asText())));
        assertTrue(record("incident", "INC0010001").path("work_notes").isMissingNode());   // never stored on the record
        mock.deny("sys_journal_field");
        Incident blind = incidents.get("INC0010001").orElseThrow();
        assertNull(blind.workNotes());
        assertEquals("INC0010001", blind.number());
    }

    @Test
    void impactAndUrgencyWrittenPriorityReadBack() {
        Incident created = incidents.create(new IncidentStore.NewIncident("Tracking slow", "Pages load slowly.", 2,
                "package-tracking", "CHG0030012"));
        ObjectNode r = record("incident", created.number());
        assertEquals("1", r.path("impact").asText());
        assertEquals("2", r.path("urgency").asText());
        assertEquals("2", r.path("priority").asText());
        assertTrue(r.path("priority").asText().equals(Integer.toString(created.priority())));
        assertEquals("DEMO-ITSM", r.path("correlation_id").asText());
        assertEquals(record("change_request", "CHG0030012").path("sys_id").asText(), r.path("rfc").asText());
        assertTrue(r.path("caller_id").asText().length() == 32);   // the seeded demo caller
        assertEquals("CHG0030012", created.relatedChange());
    }

    @Test
    void aDifferentDerivedPriorityIsNotConfirmed() throws Exception {
        Path map = Files.createTempFile("sn-map", ".json");
        Files.writeString(map, "{\"impact_urgency\":{\"2\":\"3/3\"}}");
        SnSettings s = SnSettings.oauth(mock.url(), SnMock.CLIENT_ID, SnMock.CLIENT_SECRET, Optional.empty());
        SnClient mapped = new SnClient(new SnSettings(s.url(), s.tokenUrl(), s.auth(), s.clientId(), s.clientSecret(),
                null, null, Optional.empty(), Duration.ofSeconds(8), 20, "DEMO-ITSM", Optional.empty(), SnMaps.load(map), Optional.empty(), Optional.empty()));
        ToolError e = assertThrows(ToolError.class, () -> new SnIncidentStore(mapped).create(
                new IncidentStore.NewIncident("x", "y", 2, null, null)));
        assertEquals(ToolError.WRITE_NOT_CONFIRMED, e.code());
    }

    @Test
    void resolveSendsTheMappedValues() {
        Incident r = incidents.updateState("INC0010002", "resolved", "Solved", "Fixed by rollback").orElseThrow();
        assertEquals("resolved", r.state());
        assertEquals("Solved", r.closeCode());
        ObjectNode n = record("incident", "INC0010002");
        assertEquals("6", n.path("state").asText());
        assertEquals("Solution provided", n.path("close_code").asText());
        assertEquals("Fixed by rollback", n.path("close_notes").asText());
    }

    @Test
    void tagGuardRefusesUntaggedWithNoPatchSent() {
        List<ObjectNode> before = mock.snapshot("incident");
        long patches = patches();
        assertEquals(ToolError.NOT_DEMO_RECORD, assertThrows(ToolError.class,
                () -> incidents.appendWorkNote("INC0009001", "x")).code());
        assertEquals(ToolError.NOT_DEMO_RECORD, assertThrows(ToolError.class,
                () -> incidents.updateState("INC0009001", "resolved", "Solved", "x")).code());
        assertEquals(ToolError.NOT_DEMO_RECORD, assertThrows(ToolError.class,
                () -> changes.updateState("CHG0009002", "scheduled", "approved")).code());   // tagged by another tool
        assertEquals(ToolError.NOT_DEMO_RECORD, assertThrows(ToolError.class,
                () -> changes.addApproval("CHG0009001", new Approval("omar", "approved"))).code());
        assertEquals(patches, patches());
        assertEquals(before, mock.snapshot("incident"));
        assertEquals(0, mock.snapshot("sysapproval_approver").stream()
                .filter(a -> a.path("sysapproval").asText().equals(record("change_request", "CHG0009001")
                        .path("sys_id").asText())).count());
    }

    @Test
    void changeCallsUseChoiceValues() {
        Change c = changes.create(new ChangeStore.NewChange("Roll back 4.18", "Redeploy 4.17", "emergency",
                "package-tracking", "CHG0030012", "INC0010001"));
        ObjectNode n = record("change_request", c.number());
        assertEquals("-5", n.path("state").asText());
        assertEquals("requested", n.path("approval").asText());
        assertEquals("emergency", n.path("type").asText());
        assertEquals("CHG0030012", c.rollbackOf());
        assertEquals("INC0010001", c.relatedIncident());
        changes.updateState(c.number(), "scheduled", "approved");
        changes.addApproval(c.number(), new Approval("omar", "approved"));
        changes.updateState(c.number(), "implement", "approved");
        assertEquals("-1", record("change_request", c.number()).path("state").asText());
        Change back = changes.get(c.number()).orElseThrow();
        assertEquals("implement", back.state());
        assertEquals(List.of(new Approval("omar", "approved")), back.approvals());
        mock.failNext("change_request", 400);   // an instance whose state model refuses the PATCH
        assertEquals(ToolError.SN_ERROR, assertThrows(ToolError.class,
                () -> changes.updateState(c.number(), "review", "approved")).code());
    }

    @Test
    void approvalPatchesTheWaitingRow() {
        String chg = record("change_request", "CHG0030014").path("sys_id").asText();
        ObjectNode row = client.body();
        row.put("sysapproval", chg);
        row.put("approver", mock.snapshot("sys_user").stream().filter(u -> "lena".equals(u.path("user_name").asText()))
                .findFirst().orElseThrow().path("sys_id").asText());
        row.put("state", "requested");
        mock.insert("sysapproval_approver", row);
        Change c = changes.addApproval("CHG0030014", new Approval("omar", "approved")).orElseThrow();
        assertEquals(List.of(new Approval("lena", "approved")), c.approvals());   // the waiting row, not a new one
    }

    @Test
    void relationshipsAreTwoQueriesWithoutOr() {
        SnCmdbStore cmdb = new SnCmdbStore(client);
        List<Relation> down = cmdb.relationsWithParent("package-tracking");
        List<Relation> up = cmdb.relationsWithChild("package-tracking");
        assertTrue(down.stream().allMatch(r -> r.parent().equals("package-tracking")));
        assertTrue(up.stream().allMatch(r -> r.child().equals("package-tracking")));
        assertTrue(down.size() >= 2 && !up.isEmpty());
        assertEquals("Depends on::Used by", down.get(0).type());
        assertEquals(2, mock.requests().stream().filter(r -> r.equals("GET /api/now/table/cmdb_rel_ci")).count());
        assertEquals("operational", cmdb.findCi("package-tracking").orElseThrow().operationalStatus());
        String id = cmdb.findCi("tracking-db").orElseThrow().sysId();
        assertEquals("tracking-db", cmdb.findCi(id).orElseThrow().name());
    }

    @Test
    void knowledgeIsPublishedOnlyAndPlainText() {
        SnKnowledgeStore kb = new SnKnowledgeStore(client);
        assertTrue(kb.search("scanner gateway restart", 10).stream().allMatch(a -> a.isPublished()));
        assertEquals("How to restart the scanner gateway safely", kb.search("scanner gateway restart", 1).get(0)
                .shortDescription());
        assertTrue(!kb.get("KB0010001").orElseThrow().text().contains("<p>"));
        assertEquals("<b>Bold</b> & more", "<b>Bold</b> & more");
        assertEquals("Bold & more\nnext", desk.itsm.common.sn.SnRefs.plainText("<p><b>Bold</b> &amp; more</p>next"));
        assertEquals(0, mock.missingJsonHeaders());
    }

    @Test
    void readsSeeOnlyDemoTaggedRecords() {
        assertTrue(incidents.get("INC0009001").isEmpty());                 // untagged: not found
        assertTrue(incidents.get("INC0010001").isPresent());
        assertEquals(0, incidents.search(new IncidentStore.Query("floor 3 jams", null, "any", null, 20)).items().stream()
                .filter(i -> i.number().equals("INC0009001")).count());
        assertTrue(incidents.search(new IncidentStore.Query(null, null, "any", null, 50)).items().stream()
                .noneMatch(i -> i.number().startsWith("INC0009")));
        assertTrue(changes.get("CHG0009001").isEmpty());                    // untagged
        assertTrue(changes.get("CHG0009002").isEmpty());                    // tagged by another tool
        assertTrue(changes.listApprovals("CHG0009001").isEmpty());
        assertTrue(changes.get("CHG0030012").isPresent());
        assertTrue(changes.list(new ChangeStore.Query(null, Duration.ofDays(3650), null, 50)).stream()
                .noneMatch(c -> c.number().startsWith("CHG0009")));
        assertTrue(changes.list(new ChangeStore.Query(null, Duration.ofDays(3650), "requested", 50)).stream()
                .noneMatch(c -> c.number().startsWith("CHG0009")));
        assertEquals(0, patches());
    }

    @Test
    void knowledgeIsScopedToTheDemoBaseWhenSet() {
        SnKnowledgeStore scoped = new SnKnowledgeStore(new SnClient(client.settings().withKbBase("kb-demo")));
        assertTrue(scoped.search("scanner gateway restart", 10).isEmpty());   // seeded articles carry no base
        assertTrue(scoped.get("KB0010001").isEmpty());
        ObjectNode a = client.body();
        a.put("number", "KB0019999");
        a.put("short_description", "Scanner gateway restart in the demo base");
        a.put("text", "<p>restart</p>");
        a.put("workflow_state", "published");
        a.put("kb_knowledge_base", "kb-demo");
        mock.insert("kb_knowledge", a);
        assertEquals(List.of("KB0019999"), scoped.search("scanner gateway restart", 10).stream()
                .map(x -> x.number()).toList());
        assertTrue(scoped.get("KB0019999").isPresent());
        assertTrue(new SnKnowledgeStore(client).get("KB0010001").isPresent());   // unset: every base
    }
}
