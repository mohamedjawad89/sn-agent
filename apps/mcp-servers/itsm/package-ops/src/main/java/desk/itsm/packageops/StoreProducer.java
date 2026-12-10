package desk.itsm.packageops;

import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.util.Optional;

import jakarta.enterprise.inject.Produces;
import jakarta.inject.Singleton;

import org.eclipse.microprofile.config.inject.ConfigProperty;

/** The package-ops store: always in memory (also in R4), from the packaged data set or {@code ITSM_DATA_DIR}. */
@Singleton
public class StoreProducer {

    @ConfigProperty(name = "itsm.data-dir")
    Optional<String> dataDir;

    @Produces
    @Singleton
    PackageOpsStore store() {
        Optional<Path> dir = dataDir.filter(d -> !d.isBlank()).map(Path::of);
        dir.ifPresent(d -> {
            if (!Files.isDirectory(d)) {
                throw new IllegalStateException("ITSM_DATA_DIR is not a directory: " + d);
            }
        });
        return new PackageOpsStore(dir, Clock.systemUTC());
    }
}
