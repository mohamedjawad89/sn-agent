package org.parasol.itsm.common.memory;

import java.util.ArrayList;
import java.util.List;
import java.util.Optional;

import org.parasol.itsm.common.data.DataLoader;
import org.parasol.itsm.common.data.DataSet;
import org.parasol.itsm.common.model.Ci;
import org.parasol.itsm.common.model.Relation;
import org.parasol.itsm.common.store.CmdbStore;

/** CIs and relationships, loaded from {@code services.json} and {@code relations.json}. Read only. */
public final class MemoryCmdbStore implements CmdbStore, MemoryStore {

    private final DataLoader loader;
    private final List<Ci> cis = new ArrayList<>();
    private final List<Relation> relations = new ArrayList<>();

    public MemoryCmdbStore(DataLoader loader) {
        this.loader = loader;
        reset();
    }

    @Override
    public synchronized void reset() {
        DataSet d = loader.load(DataSet.SERVICES, DataSet.RELATIONS);
        cis.clear();
        cis.addAll(d.services());
        relations.clear();
        relations.addAll(d.relations());
    }

    @Override
    public synchronized Optional<Ci> findCi(String nameOrSysId) {
        return cis.stream().filter(c -> c.name().equalsIgnoreCase(nameOrSysId) || c.sysId().equals(nameOrSysId))
                .findFirst();
    }

    @Override
    public synchronized List<Relation> relationsWithParent(String ciName) {
        return relations.stream().filter(r -> r.parent().equalsIgnoreCase(ciName)).toList();
    }

    @Override
    public synchronized List<Relation> relationsWithChild(String ciName) {
        return relations.stream().filter(r -> r.child().equalsIgnoreCase(ciName)).toList();
    }
}
