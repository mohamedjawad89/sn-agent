package com.brightline.itsm.common;

import java.util.Arrays;
import java.util.Locale;

/** Argument checks shared by the tools; each failure is {@code INVALID_ARGUMENT} naming the argument. */
public final class Args {

    private Args() {
    }

    /** Null or blank gives null; longer than {@code max} is refused. */
    public static String optionalText(String value, int max, String name) {
        if (value == null || value.isBlank()) {
            return null;
        }
        String v = value.strip();
        if (v.length() > max) {
            throw ToolError.invalid(name + " is longer than " + max + " characters");
        }
        return v;
    }

    public static String requiredText(String value, int max, String name) {
        String v = optionalText(value, max, name);
        if (v == null) {
            throw ToolError.invalid(name + " is required");
        }
        return v;
    }

    /** Null gives {@code fallback} (which may be null); outside [min, max] is refused. */
    public static Integer range(Integer value, int min, int max, Integer fallback, String name) {
        if (value == null) {
            return fallback;
        }
        if (value < min || value > max) {
            throw ToolError.invalid(name + " must be between " + min + " and " + max + ", got " + value);
        }
        return value;
    }

    /** Null or blank gives {@code fallback}; otherwise one of {@code allowed}, matched case-insensitively. */
    public static String oneOf(String value, String fallback, String name, String... allowed) {
        if (value == null || value.isBlank()) {
            return fallback;
        }
        String v = value.strip();
        for (String a : allowed) {
            if (a.equalsIgnoreCase(v)) {
                return a;
            }
        }
        throw ToolError.invalid(name + " must be one of " + String.join(", ", Arrays.asList(allowed)) + ", got: "
                + v.toLowerCase(Locale.ROOT));
    }
}
