package desk.portal.ai;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

/**
 * One tool the agent invoked while answering: the tool {@code name}, the JSON {@code arguments}
 * the model passed, and (when available) the tool {@code result} text the model saw. Reported in the
 * {@code POST /agent/ask} response so a lab can see exactly which "API" the agent called.
 * {@code blocked} is true when the MCP gateway refused the call or its result (guardrails block, 403,
 * guardrails check unavailable); {@code reason} is the gateway's explanation, shown as a red chip.
 *
 * <p>Typed outcome (D3, WP12): {@code outcome} is {@code success}, {@code tool_error(<code>)} or
 * {@code blocked(<reason>)}. A result is a success only if it was not blocked and its text is JSON without a
 * {@code code} (a tool's isError result reaches the model as its {@code {"code","message"}} text). Anything else
 * is a tool error: no result seen ({@code NO_RESULT}), or text that is not a JSON object ({@code ERROR}).
 * {@code number} is the record the call was about (the result's {@code number}, else the argument's);
 * {@code approval} and {@code state} are the record's values in a success result (null otherwise).
 */
public record ToolCall(String tool, String arguments, String result, boolean blocked, String reason,
                       String outcome, String number, String approval, String state) {

    public static final String SUCCESS = "success";

    private static final ObjectMapper JSON = new ObjectMapper();

    public ToolCall(String tool, String arguments, String result, boolean blocked, String reason) {
        this(tool, arguments, result, blocked, reason, outcomeOf(result, blocked, reason),
                numberOf(result, arguments), successField(result, blocked, reason, "approval"),
                successField(result, blocked, reason, "state"));
    }

    public boolean succeeded() {
        return SUCCESS.equals(outcome);
    }

    static String outcomeOf(String result, boolean blocked, String reason) {
        if (blocked) {
            return "blocked(" + (reason == null ? "" : reason) + ")";
        }
        if (result == null) {
            return "tool_error(NO_RESULT)";
        }
        JsonNode n = object(result);
        if (n == null) {
            return "tool_error(ERROR)";
        }
        JsonNode code = n.get("code");
        return code == null || code.isNull() ? SUCCESS : "tool_error(" + code.asText() + ")";
    }

    static String numberOf(String result, String arguments) {
        for (String text : new String[] {result, arguments}) {
            JsonNode n = object(text);
            if (n != null && n.path("number").isTextual()) {
                return n.get("number").asText();
            }
        }
        return null;
    }

    static String successField(String result, boolean blocked, String reason, String field) {
        if (!SUCCESS.equals(outcomeOf(result, blocked, reason))) {
            return null;
        }
        JsonNode v = object(result).get(field);
        return v != null && v.isTextual() ? v.asText() : null;
    }

    private static JsonNode object(String text) {
        if (text == null || text.isBlank()) {
            return null;
        }
        try {
            JsonNode n = JSON.readTree(text);
            return n != null && n.isObject() ? n : null;
        } catch (Exception notJson) {
            return null;
        }
    }
}
