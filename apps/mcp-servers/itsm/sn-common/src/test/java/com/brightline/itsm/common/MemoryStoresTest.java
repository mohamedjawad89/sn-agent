package com.brightline.itsm.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.List;
import java.util.Set;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.atomic.AtomicReference;

import org.junit.jupiter.api.Test;
import com.brightline.itsm.common.memory.MemoryChangeStore;
import com.brightline.itsm.common.memory.MemoryCmdbStore;
import com.brightline.itsm.common.memory.MemoryHealthStore;
import com.brightline.itsm.common.memory.MemoryIncidentStore;
import com.brightline.itsm.common.memory.MemoryKnowledgeStore;
import com.brightline.itsm.common.model.Approval;
import com.brightline.itsm.common.store.ChangeStore;
import com.brightline.itsm.common.store.IncidentStore;

class MemoryStoresTest {

    static IncidentStore.NewIncident newIncident(String text) {
        return new IncidentStore.NewIncident(text, "d", 3, "svc-a", null);
    }

    @Test
    void numbersFollowTheSequencePerTable() {
        MemoryIncidentStore inc = new MemoryIncidentStore(Fixture.loader());
        assertEquals("INC0010101", inc.create(newIncident("one")).number());
        assertEquals("INC0010102", inc.create(newIncident("two")).number());
        MemoryChangeStore chg = new MemoryChangeStore(Fixture.loader());
        assertEquals("CHG0030101", chg.create(new ChangeStore.NewChange("s", "d", "emergency", "svc-a",
                "CHG0000001", "INC0000001")).number());
    }

    @Test
    void resetRestoresTheDataSetAndTheSequence() {
        MemoryIncidentStore inc = new MemoryIncidentStore(Fixture.loader());
        inc.create(newIncident("one"));
        inc.updateState("INC0000001", "resolved", "Duplicate", "dup");
        inc.appendWorkNote("INC0000001", "note");
        inc.reset();
        assertTrue(inc.get("INC0010101").isEmpty());
        assertEquals("in_progress", inc.get("INC0000001").orElseThrow().state());
        assertEquals(1, inc.get("INC0000001").orElseThrow().workNotes().size());
        assertEquals("INC0010101", inc.create(newIncident("again")).number());

        MemoryChangeStore chg = new MemoryChangeStore(Fixture.loader());
        chg.updateState("CHG0000002", "scheduled", "approved");
        chg.addApproval("CHG0000002", new Approval("omar", "approved"));
        chg.reset();
        assertEquals("requested", chg.get("CHG0000002").orElseThrow().approval());
        assertTrue(chg.listApprovals("CHG0000002").orElseThrow().isEmpty());
    }

    @Test
    void resetReanchorsRelativeTimesAtTheNewNow() {
        AtomicReference<Instant> now = new AtomicReference<>(Fixture.NOW);
        Clock moving = new Clock() {
            @Override public java.time.ZoneId getZone() { return ZoneOffset.UTC; }
            @Override public Clock withZone(java.time.ZoneId zone) { return this; }
            @Override public Instant instant() { return now.get(); }
        };
        MemoryIncidentStore inc = new MemoryIncidentStore(Fixture.loader(moving));
        now.set(Fixture.NOW.plus(Duration.ofHours(1)));
        inc.reset();
        assertEquals(now.get().minus(Duration.ofMinutes(30)), inc.get("INC0000001").orElseThrow().openedAt());
    }

    @Test
    void concurrentCreatesGetDistinctNumbers() throws Exception {
        MemoryIncidentStore inc = new MemoryIncidentStore(Fixture.loader());
        Set<String> numbers = ConcurrentHashMap.newKeySet();
        ExecutorService pool = Executors.newFixedThreadPool(8);
        try {
            List<Future<?>> all = new java.util.ArrayList<>();
            for (int i = 0; i < 200; i++) {
                int n = i;
                all.add(pool.submit(() -> numbers.add(inc.create(newIncident("t" + n)).number())));
            }
            for (Future<?> f : all) {
                f.get();
            }
        } finally {
            pool.shutdownNow();
        }
        assertEquals(200, numbers.size());
        assertEquals(202, inc.search(new IncidentStore.Query(null, null, "any", null, 20)).total());
    }

    @Test
    void incidentSearchFilters() {
        MemoryIncidentStore inc = new MemoryIncidentStore(Fixture.loader());
        assertEquals(List.of("INC0000001"), numbers(inc.search(new IncidentStore.Query(null, null, "open", null, 10))));
        assertEquals(List.of("INC0000002"), numbers(inc.search(new IncidentStore.Query(null, null, "resolved", null, 10))));
        assertEquals(2, inc.search(new IncidentStore.Query(null, null, "any", null, 10)).total());
        assertEquals(1, inc.search(new IncidentStore.Query("STATUS of yesterday", null, "any", null, 10)).total());
        assertEquals(0, inc.search(new IncidentStore.Query(null, 2, "any", null, 10)).total());
        assertEquals(1, inc.search(new IncidentStore.Query(null, null, "any", "SVC-B", 10)).total());
        IncidentStore.Query one = new IncidentStore.Query(null, null, "any", null, 1);
        assertEquals(1, inc.search(one).items().size());
        assertEquals(2, inc.search(one).total());
    }

    @Test
    void resolvedMeansTheResolvedStateOnly() {
        for (String other : List.of("closed", "cancelled")) {
            MemoryIncidentStore inc = new MemoryIncidentStore(Fixture.loader());
            inc.updateState("INC0000001", other, "Solved", "done");   // INC0000002 is resolved in the fixture
            assertEquals(List.of("INC0000002"), numbers(inc.search(new IncidentStore.Query(null, null, "resolved", null, 10))), other);
            assertEquals(List.of(), numbers(inc.search(new IncidentStore.Query(null, null, "open", null, 10))), other);
            assertEquals(2, inc.search(new IncidentStore.Query(null, null, "any", null, 10)).total(), other);
        }
        MemoryIncidentStore inc = new MemoryIncidentStore(Fixture.loader());
        inc.updateState("INC0000001", "resolved", "Solved", "done");
        assertEquals(List.of("INC0000001", "INC0000002"),
                numbers(inc.search(new IncidentStore.Query(null, null, "resolved", null, 10))).stream().sorted().toList());
    }

    static List<String> numbers(com.brightline.itsm.common.store.Page<com.brightline.itsm.common.model.Incident> p) {
        return p.items().stream().map(com.brightline.itsm.common.model.Incident::number).toList();
    }

    @Test
    void changeListCountsBackOnStartOrRequestedTime() {
        MemoryChangeStore chg = new MemoryChangeStore(Fixture.loader());
        List<String> day = chg.list(new ChangeStore.Query(null, Duration.ofHours(24), "any", 20)).stream()
                .map(c -> c.number()).toList();
        assertEquals(List.of("CHG0000001", "CHG0000002"), day);   // newest first: -40m, then -3h
        assertEquals(List.of("CHG0000002"), chg.list(new ChangeStore.Query(null, Duration.ofHours(168),
                "requested", 20)).stream().map(c -> c.number()).toList());
        assertEquals(3, chg.list(new ChangeStore.Query(null, Duration.ofDays(30), "any", 20)).size());
        assertEquals(1, chg.list(new ChangeStore.Query("svc-b", Duration.ofDays(30), "any", 20)).size());
    }

    @Test
    void knowledgeSearchesPublishedArticlesOnly() {
        MemoryKnowledgeStore kb = new MemoryKnowledgeStore(Fixture.loader());
        assertEquals(List.of("KB0000001"), kb.search("tracking", 10).stream().map(a -> a.number()).toList());
        assertTrue(kb.search("zzz", 10).isEmpty());
        assertTrue(kb.get("KB0000002").isPresent());   // a draft is readable by number, just not searchable
    }

    @Test
    void cmdbAndHealth() {
        MemoryCmdbStore cmdb = new MemoryCmdbStore(Fixture.loader());
        assertEquals("Team A", cmdb.findCi("SVC-A").orElseThrow().ownedBy());
        String sysId = cmdb.findCi("svc-b").orElseThrow().sysId();
        assertEquals("svc-b", cmdb.findCi(sysId).orElseThrow().name());
        assertEquals(1, cmdb.relationsWithParent("svc-a").size());
        assertEquals(1, cmdb.relationsWithChild("svc-b").size());
        assertTrue(cmdb.relationsWithParent("svc-b").isEmpty());
        MemoryHealthStore health = new MemoryHealthStore(Fixture.loader());
        assertEquals("degraded", health.get("SVC-A").orElseThrow().status());
        assertEquals(2, health.all().size());
        assertFalse(health.get("nope").isPresent());
    }
}
