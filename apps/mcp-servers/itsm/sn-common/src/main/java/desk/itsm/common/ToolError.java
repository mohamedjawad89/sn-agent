package desk.itsm.common;

import java.util.LinkedHashMap;
import java.util.Map;

/**
 * A typed tool failure. Its message is the error text the tool returns with {@code isError: true}:
 * {@code {"code":"<CODE>","message":"<short, for the model>"}}. R1 codes, CALLER_MISSING (R2) and the ServiceNow store codes (R4).
 */
public final class ToolError extends RuntimeException {

    public static final String NOT_FOUND = "NOT_FOUND";
    public static final String INVALID_ARGUMENT = "INVALID_ARGUMENT";
    public static final String NOT_APPROVED = "NOT_APPROVED";
    public static final String ALREADY_APPROVED = "ALREADY_APPROVED";
    /** R2 (WP9): secured mode and no valid caller header. */
    public static final String CALLER_MISSING = "CALLER_MISSING";
    /** R4 (WP14), ServiceNow store only: the target record is not tagged as a demo record; nothing was written. */
    public static final String NOT_DEMO_RECORD = "NOT_DEMO_RECORD";
    /** R4: the write was sent but reading it back did not show the expected values. */
    public static final String WRITE_NOT_CONFIRMED = "WRITE_NOT_CONFIRMED";
    /** R4: ServiceNow refused the integration's credentials or access (401 after one token refresh, 403). */
    public static final String SN_FORBIDDEN = "SN_FORBIDDEN";
    /** R4: ServiceNow answered 429. */
    public static final String SN_RATE_LIMITED = "SN_RATE_LIMITED";
    /** R4: ServiceNow did not answer within SN_TIMEOUT_MS. */
    public static final String SN_TIMEOUT = "SN_TIMEOUT";
    /** R4: any other ServiceNow failure (5xx, bad request, unreadable answer). */
    public static final String SN_ERROR = "SN_ERROR";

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
