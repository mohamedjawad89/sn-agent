package org.parasol.itsm.common.memory;

import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

import org.parasol.itsm.common.data.DataLoader;
import org.parasol.itsm.common.data.DataSet;
import org.parasol.itsm.common.model.Health;
import org.parasol.itsm.common.store.HealthStore;

/** Service health, loaded from {@code health.json}. Read only. */
public final class MemoryHealthStore implements HealthStore, MemoryStore {

    private final DataLoader loader;
    private final List<Health> rows = new ArrayList<>();

    public MemoryHealthStore(DataLoader loader) {
        this.loader = loader;
        reset();
    }

    @Override
    public synchronized void reset() {
        rows.clear();
        rows.addAll(loader.load(DataSet.HEALTH).health());
    }

    @Override
    public synchronized List<Health> all() {
        return List.copyOf(rows);
    }

    @Override
    public synchronized Optional<Health> get(String name) {
        return rows.stream().filter(h -> h.name().equalsIgnoreCase(name)).findFirst();
    }
}
