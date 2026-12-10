package desk.itsm.common;

import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.util.Locale;
import java.util.Optional;

import jakarta.enterprise.inject.Produces;
import jakarta.inject.Singleton;

import org.eclipse.microprofile.config.ConfigProvider;
import org.eclipse.microprofile.config.inject.ConfigProperty;
import desk.itsm.common.data.DataLoader;
import desk.itsm.common.memory.MemoryChangeStore;
import desk.itsm.common.memory.MemoryCmdbStore;
import desk.itsm.common.memory.MemoryHealthStore;
import desk.itsm.common.memory.MemoryIncidentStore;
import desk.itsm.common.memory.MemoryKnowledgeStore;
import desk.itsm.common.sn.SnChangeStore;
import desk.itsm.common.sn.SnClient;
import desk.itsm.common.sn.SnCmdbStore;
import desk.itsm.common.sn.SnIncidentStore;
import desk.itsm.common.sn.SnKnowledgeStore;
import desk.itsm.common.sn.SnSettings;
import desk.itsm.common.store.ChangeStore;
import desk.itsm.common.store.CmdbStore;
import desk.itsm.common.store.HealthStore;
import desk.itsm.common.store.IncidentStore;
import desk.itsm.common.store.KnowledgeStore;

/**
 * Picks the store behind the tools by {@code ITSM_BACKEND}: {@code memory} (default) loads the synthetic
 * data set (or {@code ITSM_DATA_DIR}); {@code servicenow} (R4) puts the ServiceNow Table API behind the incident,
 * change, knowledge and CMDB stores. Service health always stays in memory (it stands for the company's own API).
 * Producers are lazy per type, so each server loads only the files its own store needs.
 */
@Singleton
public class StoreFactory {

    public enum Backend {
        MEMORY, SERVICENOW;

        public static Backend parse(String value) {
            String v = value == null ? "" : value.trim().toLowerCase(Locale.ROOT);
            return switch (v) {
                case "", "memory" -> MEMORY;
                case "servicenow" -> SERVICENOW;
                default -> throw new IllegalArgumentException("ITSM_BACKEND must be memory or servicenow, not: " + value);
            };
        }
    }

    @ConfigProperty(name = "itsm.backend", defaultValue = "memory")
    String backend;

    @ConfigProperty(name = "itsm.data-dir")
    Optional<String> dataDir;

    /** The data-set loader of the in-memory stores (the backend is checked, but health uses memory on both). */
    public static DataLoader memoryLoader(String backend, Optional<String> dataDir, Clock clock) {
        Backend.parse(backend);
        Optional<Path> dir = dataDir.filter(d -> !d.isBlank()).map(Path::of);
        dir.ifPresent(d -> {
            if (!Files.isDirectory(d)) {
                throw new IllegalStateException("ITSM_DATA_DIR is not a directory: " + d);
            }
        });
        return new DataLoader(dir, clock);
    }

    private DataLoader loader() {
        return memoryLoader(backend, dataDir, Clock.systemUTC());
    }

    private SnClient client;

    private boolean serviceNow() {
        return Backend.parse(backend) == Backend.SERVICENOW;
    }

    /** One Table API client per server (one token cache), built on first use from SN_* settings. */
    private synchronized SnClient client() {
        if (client == null) {
            client = new SnClient(SnSettings.from(ConfigProvider.getConfig()));
        }
        return client;
    }

    @Produces
    @Singleton
    IncidentStore incidentStore() {
        return serviceNow() ? new SnIncidentStore(client()) : new MemoryIncidentStore(loader());
    }

    @Produces
    @Singleton
    ChangeStore changeStore() {
        return serviceNow() ? new SnChangeStore(client(), Clock.systemUTC()) : new MemoryChangeStore(loader());
    }

    @Produces
    @Singleton
    KnowledgeStore knowledgeStore() {
        return serviceNow() ? new SnKnowledgeStore(client()) : new MemoryKnowledgeStore(loader());
    }

    @Produces
    @Singleton
    CmdbStore cmdbStore() {
        return serviceNow() ? new SnCmdbStore(client()) : new MemoryCmdbStore(loader());
    }

    @Produces
    @Singleton
    HealthStore healthStore() {
        return new MemoryHealthStore(loader());
    }
}
