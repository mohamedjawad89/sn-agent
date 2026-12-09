package com.brightline.itsm.common;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * A typed tool failure. Its message is the error text the tool returns with {@code isError: true}:
 * {@code {"code":"<CODE>","message":"<short, for the model>"}}. R1 codes, plus CALLER_MISSING (R2); later releases add theirs.
 */
public final class ToolError extends RuntimeException {

    public static final String NOT_FOUND = "NOT_FOUND";
    public static final String INVALID_ARGUMENT = "INVALID_ARGUMENT";
    public static final String NOT_APPROVED = "NOT_APPROVED";
    public static final String ALREADY_APPROVED = "ALREADY_APPROVED";
    /** R2 (WP9): secured mode and no valid caller header. */
    public static final String CALLER_MISSING = "CALLER_MISSING";

    private final String code;
    private final String detail;

    public ToolError(String code, String detail) {
        super(ToolJson.write(body(code, detail)), null, false, false);
        this.code = code;
        this.detail = detail;
    }

    private static Map<String, Object> body(String code, String detail) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("code", code);
        m.put("message", detail);
        return m;
    }

    public static ToolError notFound(String what) {
        return new ToolError(NOT_FOUND, what + " was not found");
    }

    public static ToolError invalid(String detail) {
        return new ToolError(INVALID_ARGUMENT, detail);
    }

    public String code() {
        return code;
    }

    public String detail() {
        return detail;
    }

    /** The error result's text. */
    public String json() {
        return getMessage();
    }
}
