package com.brightline.itsm.common.data;

import java.nio.file.Path;
import java.time.Clock;
import java.util.Optional;

/** Loads the data set anchored at the clock's current instant; a memory store keeps one to reset itself. */
public record DataLoader(Optional<Path> dir, Clock clock) {

    public DataSet load(String... names) {
        return DataSet.load(dir, clock.instant(), names);
    }
}
