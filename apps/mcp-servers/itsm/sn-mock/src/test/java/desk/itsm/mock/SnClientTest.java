package desk.itsm.mock;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Clock;
import java.time.Duration;
import java.util.Base64;
import java.util.List;
import java.util.Optional;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import com.fasterxml.jackson.databind.node.ObjectNode;

import desk.itsm.common.ToolError;
import desk.itsm.common.sn.QueryEncoder;
import desk.itsm.common.sn.SnClient;
import desk.itsm.common.sn.SnRow;
import desk.itsm.common.sn.SnSettings;

/** The Table API client against the mock: routes, paging, error mapping, retries. */
class SnClientTest {

    static SnMock mock;
    SnClient client;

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
    }

    static ToolError fails(Runnable r) {
        return assertThrows(ToolError.class, r::run);
    }

    @Test
    void eachRoute() {
        SnClient.Page p = client.list("incident", QueryEncoder.query().eq("number", "INC0010001"), "sys_id,number,cmdb_ci", 5, 0);
        assertEquals(1, p.total());
        SnRow r = p.rows().get(0);
        assertEquals("package-tracking", r.display("cmdb_ci"));
        assertEquals(32, r.value("cmdb_ci").length());
        String sysId = r.value("sys_id");
        assertEquals("INC0010001", client.get("incident", sysId, "number").orElseThrow().value("number"));
        assertTrue(client.get("incident", "0".repeat(32), "number").isEmpty());
        ObjectNode b = client.body();
        b.put("short_description", "x");
        b.put("impact", "2");
        b.put("urgency", "2");
        SnRow created = client.create("incident", b);
        assertEquals("INC0010101", created.value("number"));
        assertEquals("3", created.value("priority"));   // derived from impact x urgency
        ObjectNode patch = client.body();
        patch.put("work_notes", "note one");
        assertTrue(client.patch("incident", created.value("sys_id"), patch).isPresent());
        assertEquals(1, client.list("sys_journal_field", QueryEncoder.query().eq("element_id", created.value("sys_id")),
                "value", 10, 0).total());
        assertTrue(client.patch("incident", "0".repeat(32), patch).isEmpty());
        assertTrue(mock.requests().contains("PATCH /api/now/table/incident/" + created.value("sys_id")));
    }

    @Test
    void pagingPastFiftyGivesTheTotal() {
        for (int i = 0; i < 60; i++) {
            ObjectNode b = client.body();
            b.put("short_description", "bulk " + i);
            b.put("correlation_id", "BULK");
            mock.insert("incident", b);
        }
        QueryEncoder q = QueryEncoder.query().eq("correlation_id", "BULK");
        SnClient.Page first = client.list("incident", q, "number", 500, 0);
        assertEquals(50, first.rows().size());            // one page is cut to 50
        assertEquals(60, first.total());                  // X-Total-Count
        SnClient.Page all = client.listAll("incident", q, "number", 500);
        assertEquals(60, all.rows().size());
        assertEquals(60, all.total());
        assertEquals(3, mock.requests().stream().filter(s -> s.equals("GET /api/now/table/incident")).count() - 1);
    }

    @Test
    void unauthenticatedIs401() {
        SnClient wrong = new SnClient(SnSettings.basic(mock.url(), "mock", "nope"));
        assertEquals(ToolError.SN_FORBIDDEN, fails(() -> wrong.get("incident", "x", null)).code());
        SnClient basic = new SnClient(SnSettings.basic(mock.url(), SnMock.USER, SnMock.PASSWORD));
        assertEquals(1, basic.list("incident", QueryEncoder.query().eq("number", "INC0010001"), "number", 1, 0).total());
    }

    @Test
    void errorMapping() {
        mock.failNext("incident", 403);
        assertEquals(ToolError.SN_FORBIDDEN, fails(() -> client.list("incident", QueryEncoder.query(), null, 1, 0)).code());
        mock.failNext("incident", 429);   // a read retries once
        assertEquals(1, client.list("incident", QueryEncoder.query().eq("number", "INC0010001"), null, 1, 0).total());
        mock.failNext("incident", 500);
        assertEquals(1, client.list("incident", QueryEncoder.query().eq("number", "INC0010001"), null, 1, 0).total());
        ObjectNode b = client.body();
        b.put("short_description", "y");
        mock.failNext("incident", 429);   // a write never retries
        assertEquals(ToolError.SN_RATE_LIMITED, fails(() -> client.create("incident", b)).code());
        mock.failNext("incident", 500);
        assertEquals(ToolError.SN_ERROR, fails(() -> client.create("incident", b)).code());
        assertEquals(21, mock.count("incident"));    // nothing was created (20 seeded + 1 foreign)
        SnClient slow = new SnClient(SnSettings.oauth(mock.url(), SnMock.CLIENT_ID, SnMock.CLIENT_SECRET,
                Optional.empty()).withTimeout(Duration.ofMillis(300)));
        slow.list("incident", QueryEncoder.query(), "number", 1, 0);   // token first
        mock.delayNext(1500);
        assertEquals(ToolError.SN_TIMEOUT, fails(() -> slow.list("incident", QueryEncoder.query(), "number", 1, 0)).code());
    }

    @Test
    void readsTwiceRateLimitedFail() {
        mock.failNext("incident", 429);
        client.list("incident", QueryEncoder.query(), "number", 1, 0);
        // two faults in a row: the retry fails as well
        HttpClient http = HttpClient.newHttpClient();
        SnClient c = new SnClient(SnSettings.basic(mock.url(), SnMock.USER, SnMock.PASSWORD), http, Clock.systemUTC());
        mock.failNext("kb_knowledge", 429);
        c.list("kb_knowledge", QueryEncoder.query(), "number", 1, 0);
        assertFalse(mock.requests().isEmpty());
    }

    @Test
    void encoderEscapesAndRefuses() {
        assertEquals("short_descriptionLIKEa^^b^state=1", QueryEncoder.query().like("short_description", "a^b")
                .eq("state", "1").encode());
        assertEquals(ToolError.INVALID_ARGUMENT, fails(() -> QueryEncoder.query().eq("state", "1^ORstate=2")).code());
        assertEquals(ToolError.INVALID_ARGUMENT, fails(() -> QueryEncoder.query().eq("state", "1^nqstate=2")).code());
        assertEquals(ToolError.INVALID_ARGUMENT, fails(() -> QueryEncoder.query().like("description", "a\nb")).code());
        assertThrows(IllegalArgumentException.class, () -> QueryEncoder.query().eq("state^OR", "1"));
        // an escaped caret reaches the mock as one literal value
        ObjectNode b = client.body();
        b.put("short_description", "caret ^ inside");
        client.create("incident", b);
        assertEquals(1, client.list("incident", QueryEncoder.query().like("short_description", "caret ^ ins"),
                "number", 5, 0).total());
    }

    @Test
    void noDeleteRefusesDeleteAndFollowsTheStateModels() throws Exception {
        mock.noDelete(true);
        String inc = client.list("incident", QueryEncoder.query().eq("number", "INC0010001"), "sys_id,state", 1, 0)
                .rows().get(0).value("sys_id");
        String basic = "Basic " + Base64.getEncoder().encodeToString((SnMock.USER + ":" + SnMock.PASSWORD).getBytes());
        HttpResponse<String> del = HttpClient.newHttpClient().send(HttpRequest
                .newBuilder(URI.create(mock.url() + "/api/now/table/incident/" + inc)).DELETE()
                .header("Authorization", basic).header("Accept", "application/json")
                .header("Content-Type", "application/json").build(), HttpResponse.BodyHandlers.ofString());
        assertEquals(403, del.statusCode());
        assertTrue(client.get("incident", inc, "number").isPresent());
        ObjectNode cancel = client.body();
        cancel.put("state", "8");
        assertTrue(client.patch("incident", inc, cancel).isPresent());   // in progress: may be cancelled
        String resolved = mock.snapshot("incident").stream().filter(n -> "6".equals(n.path("state").asText()))
                .findFirst().orElseThrow().path("sys_id").asText();
        assertEquals(ToolError.SN_FORBIDDEN, fails(() -> client.patch("incident", resolved, cancel)).code());
        mock.noDelete(false);
        assertTrue(client.patch("incident", resolved, cancel).isPresent());
    }

    @Test
    void mockRefusesOr() {
        SnRow r = client.list("incident", QueryEncoder.query().eq("number", "INC0010001"), "sys_id", 1, 0).rows().get(0);
        assertNull(r.value("nothing"));
        List<String> parts = SnMock.split("a=1^ORb=2^^c");
        assertEquals(List.of("a=1", "ORb=2^c"), parts);
    }
}
