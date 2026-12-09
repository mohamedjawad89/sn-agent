package com.brightline.itsm.common.memory;

import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;

import com.brightline.itsm.common.data.DataLoader;
import com.brightline.itsm.common.data.DataSet;
import com.brightline.itsm.common.model.Approval;
import com.brightline.itsm.common.model.Change;
import com.brightline.itsm.common.model.Note;
import com.brightline.itsm.common.store.ChangeStore;

/** Changes in a map, loaded from {@code changes.json}. Every method holds the store's lock. */
public final class MemoryChangeStore implements ChangeStore, MemoryStore {

    private final DataLoader loader;
    private final NumberSequence numbers = new NumberSequence("CHG", 30101);
    private final Map<String, Change> byNumber = new LinkedHashMap<>();

    public MemoryChangeStore(DataLoader loader) {
        this.loader = loader;
        reset();
    }

    @Override
    public synchronized void reset() {
        byNumber.clear();
        loader.load(DataSet.CHANGES).changes().forEach(c -> byNumber.put(c.number(), c));
        numbers.reset();
    }

    @Override
    public synchronized List<Change> list(Query q) {
        Instant from = loader.clock().instant().minus(q.window());
        List<Change> hits = new ArrayList<>();
        for (Change c : byNumber.values()) {
            if (c.recentAt() == null || c.recentAt().isBefore(from)) {
                continue;
            }
            if ("requested".equals(q.approval()) && !"requested".equals(c.approval())) {
                continue;
            }
            if (q.service() != null && !q.service().equalsIgnoreCase(c.cmdbCi())) {
                continue;
            }
            hits.add(c);
        }
        hits.sort(Comparator.comparing(Change::recentAt).reversed().thenComparing(Change::number));
        return List.copyOf(hits.subList(0, Math.min(q.limit(), hits.size())));
    }

    @Override
    public synchronized Optional<Change> get(String number) {
        return Optional.ofNullable(byNumber.get(number));
    }

    @Override
    public synchronized Change create(NewChange n) {
        String number = numbers.next();
        Change c = new Change(number, number, DataSet.sysId(number), n.shortDescription(), n.description(), n.type(),
                "new", "requested", n.service(), null, null, loader.clock().instant(), n.relatedIncident(),
                n.rollbackOf(), List.of(), List.of());
        byNumber.put(number, c);
        return c;
    }

    @Override
    public synchronized Optional<Change> updateState(String number, String state, String approval) {
        return Optional.ofNullable(byNumber.computeIfPresent(number, (k, c) -> c.withStateAndApproval(state, approval)));
    }

    @Override
    public synchronized Optional<Change> appendWorkNote(String number, String text) {
        Note note = new Note(loader.clock().instant(), text);
        return Optional.ofNullable(byNumber.computeIfPresent(number, (k, c) -> c.withNote(note)));
    }

    @Override
    public synchronized Optional<List<Approval>> listApprovals(String number) {
        return get(number).map(Change::approvals);
    }

    @Override
    public synchronized Optional<Change> addApproval(String number, Approval approval) {
        return Optional.ofNullable(byNumber.computeIfPresent(number, (k, c) -> c.withApproval(approval)));
    }
}
