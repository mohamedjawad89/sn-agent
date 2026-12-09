package com.brightline.itsm.common.data;

import java.time.Duration;
import java.time.Instant;
import java.time.format.DateTimeParseException;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Times in the data set are written relative to the moment the data set is loaded ({@code "-40m"},
 * {@code "-3d"}, {@code "+2h"}, units s, m, h, d), or as an absolute ISO-8601 instant. Resolving them at
 * load keeps "deployed 40 minutes ago" true after every restart.
 */
public final class RelativeTime {

    private static final Pattern RELATIVE = Pattern.compile("([+-])(\\d{1,6})([smhd])");

    private RelativeTime() {
    }

    /** Null or blank stays null. */
    public static Instant resolve(String value, Instant anchor) {
        if (value == null || value.isBlank()) {
            return null;
        }
        String v = value.trim();
        Matcher m = RELATIVE.matcher(v);
        if (m.matches()) {
            long n = Long.parseLong(m.group(2));
            Duration d = switch (m.group(3)) {
                case "s" -> Duration.ofSeconds(n);
                case "m" -> Duration.ofMinutes(n);
                case "h" -> Duration.ofHours(n);
                default -> Duration.ofDays(n);
            };
            return "-".equals(m.group(1)) ? anchor.minus(d) : anchor.plus(d);
        }
        try {
            return Instant.parse(v);
        } catch (DateTimeParseException e) {
            throw new IllegalArgumentException("not a relative time (-40m, -3d, +2h) or an ISO-8601 instant: " + v);
        }
    }
}
