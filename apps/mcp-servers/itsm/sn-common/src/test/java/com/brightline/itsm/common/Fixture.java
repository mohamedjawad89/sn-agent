package com.brightline.itsm.common;

import java.net.URISyntaxException;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Instant;
import java.time.ZoneOffset;
import java.util.Optional;

import com.brightline.itsm.common.data.DataLoader;

/** The small test data set in src/test/resources/fixture, read the way ITSM_DATA_DIR is read. */
final class Fixture {

    static final Instant NOW = Instant.parse("2026-12-10T12:00:00Z");

    private Fixture() {
    }

    static Path dir() {
        try {
            return Path.of(Fixture.class.getClassLoader().getResource("fixture").toURI());
        } catch (URISyntaxException e) {
            throw new IllegalStateException(e);
        }
    }

    static DataLoader loader(Clock clock) {
        return new DataLoader(Optional.of(dir()), clock);
    }

    static DataLoader loader() {
        return loader(Clock.fixed(NOW, ZoneOffset.UTC));
    }
}
