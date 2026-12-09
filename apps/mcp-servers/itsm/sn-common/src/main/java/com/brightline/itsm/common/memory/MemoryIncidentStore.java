package com.brightline.itsm.common.memory;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;

import com.brightline.itsm.common.TextMatch;
import com.brightline.itsm.common.data.DataLoader;
import com.brightline.itsm.common.data.DataSet;
import com.brightline.itsm.common.model.Incident;
import com.brightline.itsm.common.model.Note;
import com.brightline.itsm.common.store.IncidentStore;
import com.brightline.itsm.common.store.Page;

/** Incidents in a map, loaded from {@code incidents.json}. Every method holds the store's lock. */
public final class MemoryIncidentStore implements IncidentStore, MemoryStore {

    private final DataLoader loader;
    private final NumberSequence numbers = new NumberSequence("INC", 10101);
    private final Map<String, Incident> byNumber = new LinkedHashMap<>();

    public MemoryIncidentStore(DataLoader loader) {
        this.loader = loader;
        reset();
    }

    @Override
    public synchronized void reset() {
        byNumber.clear();
        loader.load(DataSet.INCIDENTS).incidents().forEach(i -> byNumber.put(i.number(), i));
        numbers.reset();
    }

    @Override
    public synchronized Page<Incident> search(Query q) {
        List<String> words = TextMatch.words(q.text());
        List<Incident> hits = new ArrayList<>();
        for (Incident i : byNumber.values()) {
            if (q.priority() != null && i.priority() != q.priority()) {
                continue;
            }
            // open groups several states; resolved is exactly the resolved state (closed and cancelled are not)
            if ("open".equals(q.state()) && !i.isOpen() || "resolved".equals(q.state()) && !"resolved".equals(i.state())) {
                continue;
            }
            if (q.service() != null && !q.service().equalsIgnoreCase(i.cmdbCi())) {
                continue;
            }
            if (!words.isEmpty() && TextMatch.score(words, i.shortDescription(), i.description()) == 0) {
                continue;
            }
            hits.add(i);
        }
        hits.sort(Comparator.comparingInt(Incident::priority)
                .thenComparing(Incident::openedAt, Comparator.nullsLast(Comparator.reverseOrder()))
                .thenComparing(Incident::number));
        return new Page<>(hits.subList(0, Math.min(q.limit(), hits.size())), hits.size());
    }

    @Override
    public synchronized Optional<Incident> get(String number) {
        return Optional.ofNullable(byNumber.get(number));
    }

    @Override
    public synchronized Incident create(NewIncident n) {
        String number = numbers.next();
        Incident i = new Incident(number, number, DataSet.sysId(number), n.shortDescription(), n.description(),
                n.priority(), "new", n.service(), loader.clock().instant(), n.relatedChange(), null, null, List.of());
        byNumber.put(number, i);
        return i;
    }

    @Override
    public synchronized Optional<Incident> updateState(String number, String state, String closeCode,
            String closeNotes) {
        return Optional.ofNullable(byNumber.computeIfPresent(number, (k, i) -> i.withState(state, closeCode, closeNotes)));
    }

    @Override
    public synchronized Optional<Incident> appendWorkNote(String number, String text) {
        Note note = new Note(loader.clock().instant(), text);
        return Optional.ofNullable(byNumber.computeIfPresent(number, (k, i) -> i.withNote(note)));
    }
}
