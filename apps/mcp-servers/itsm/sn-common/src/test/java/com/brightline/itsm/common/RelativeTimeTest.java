package com.brightline.itsm.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertThrows;

import java.time.Instant;

import org.junit.jupiter.api.Test;
import com.brightline.itsm.common.data.RelativeTime;

class RelativeTimeTest {

    static final Instant T = Instant.parse("2026-12-10T12:00:00Z");

    @Test
    void relativeTimesCountFromTheAnchor() {
        assertEquals(Instant.parse("2026-12-10T11:20:00Z"), RelativeTime.resolve("-40m", T));
        assertEquals(Instant.parse("2026-12-07T12:00:00Z"), RelativeTime.resolve("-3d", T));
        assertEquals(Instant.parse("2026-12-10T14:00:00Z"), RelativeTime.resolve("+2h", T));
        assertEquals(Instant.parse("2026-12-10T11:59:30Z"), RelativeTime.resolve(" -30s ", T));
    }

    @Test
    void absoluteAndEmptyValues() {
        assertEquals(Instant.parse("2026-01-02T03:04:05Z"), RelativeTime.resolve("2026-01-02T03:04:05Z", T));
        assertNull(RelativeTime.resolve(null, T));
        assertNull(RelativeTime.resolve(" ", T));
    }

    @Test
    void anythingElseIsRefused() {
        assertThrows(IllegalArgumentException.class, () -> RelativeTime.resolve("40m", T));
        assertThrows(IllegalArgumentException.class, () -> RelativeTime.resolve("-4w", T));
        assertThrows(IllegalArgumentException.class, () -> RelativeTime.resolve("yesterday", T));
    }
}
