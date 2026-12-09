package com.brightline.itsm.common;

import java.util.Locale;
import java.util.regex.Pattern;

/** Record-number checks shared by the tools: INC, CHG and KB plus seven digits. */
public final class RecordNumbers {

    public static final Pattern INCIDENT = Pattern.compile("INC\\d{7}");
    public static final Pattern CHANGE = Pattern.compile("CHG\\d{7}");
    public static final Pattern ARTICLE = Pattern.compile("KB\\d{7}");

    private RecordNumbers() {
    }

    /** Trimmed and upper-cased, or {@code INVALID_ARGUMENT} if it does not match. */
    public static String require(String value, Pattern pattern, String argument) {
        String v = value == null ? "" : value.trim().toUpperCase(Locale.ROOT);
        if (!pattern.matcher(v).matches()) {
            throw ToolError.invalid(argument + " must look like " + example(pattern) + ", got: " + shorten(value));
        }
        return v;
    }

    private static String example(Pattern p) {
        return p == INCIDENT ? "INC0010001" : p == CHANGE ? "CHG0030012" : "KB0010007";
    }

    private static String shorten(String v) {
        return v == null ? "nothing" : v.length() > 40 ? v.substring(0, 40) + "…" : v;
    }
}
