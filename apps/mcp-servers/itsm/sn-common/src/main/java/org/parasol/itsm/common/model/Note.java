package org.parasol.itsm.common.model;

import java.time.Instant;

/** One work note on an incident or a change. */
public record Note(Instant at, String text) {
}
