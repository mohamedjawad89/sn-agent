package org.parasol.itsm.common;

import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.util.Locale;
import java.util.Optional;

import jakarta.enterprise.inject.Produces;
import jakarta.inject.Singleton;

import org.eclipse.microprofile.config.inject.ConfigProperty;
import org.parasol.itsm.common.data.DataLoader;
import org.parasol.itsm.common.memory.MemoryChangeStore;
import org.parasol.itsm.common.memory.MemoryCmdbStore;
import org.parasol.itsm.common.memory.MemoryHealthStore;
import org.parasol.itsm.common.memory.MemoryIncidentStore;
import org.parasol.itsm.common.memory.MemoryKnowledgeStore;
import org.parasol.itsm.common.store.ChangeStore;
import org.parasol.itsm.common.store.CmdbStore;
import org.parasol.itsm.common.store.HealthStore;
import org.parasol.itsm.common.store.IncidentStore;
import org.parasol.itsm.common.store.KnowledgeStore;

/**
 * Picks the store behind the tools by {@code ITSM_BACKEND}: {@code memory} (default) loads the synthetic
 * data set (or {@code ITSM_DATA_DIR}); {@code servicenow} fails fast until the ServiceNow store exists (WP14).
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

    /** The loader for the configured backend; fails fast on anything but memory. */
    public static DataLoader memoryLoader(String backend, Optional<String> dataDir, Clock clock) {
        if (Backend.parse(backend) == Backend.SERVICENOW) {
            throw new IllegalStateException("ITSM_BACKEND=servicenow is not built yet (WP14); use memory");
        }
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

    @Produces
    @Singleton
    IncidentStore incidentStore() {
        return new MemoryIncidentStore(loader());
    }

    @Produces
    @Singleton
    ChangeStore changeStore() {
        return new MemoryChangeStore(loader());
    }

    @Produces
    @Singleton
    KnowledgeStore knowledgeStore() {
        return new MemoryKnowledgeStore(loader());
    }

    @Produces
    @Singleton
    CmdbStore cmdbStore() {
        return new MemoryCmdbStore(loader());
    }

    @Produces
    @Singleton
    HealthStore healthStore() {
        return new MemoryHealthStore(loader());
    }
}
