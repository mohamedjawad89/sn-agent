package desk.itsm.common.sn;

import java.time.Instant;
import java.time.LocalDateTime;
import java.time.ZoneOffset;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;

import com.fasterxml.jackson.databind.JsonNode;

/**
 * One record as the Table API returns it with {@code sysparm_display_value=all}: each field is
 * {@code {"display_value":..,"value":..}}. A plain string field (as a write answer may give) counts as both.
 */
public record SnRow(JsonNode node) {

    /** The instance's date-time format for values (UTC with display_value=false or the value part of all). */
    public static final DateTimeFormatter TIME = DateTimeFormatter.ofPattern("yyyy-MM-dd HH:mm:ss");

    /** The stored value (a sys_id for references, a choice value for choices); null if empty. */
    public String value(String field) {
        JsonNode f = node.path(field);
        String v = f.isObject() ? f.path("value").asText("") : f.asText("");
        return v.isEmpty() ? null : v;
    }

    /** The display value (a reference's name or number); null if empty. */
    public String display(String field) {
        JsonNode f = node.path(field);
        String v = f.isObject() ? f.path("display_value").asText("") : f.asText("");
        return v.isEmpty() ? null : v;
    }

    public Instant time(String field) {
        return parseTime(value(field));
    }

    public static Instant parseTime(String v) {
        if (v == null) {
            return null;
        }
        try {
            return LocalDateTime.parse(v, TIME).toInstant(ZoneOffset.UTC);
        } catch (DateTimeParseException e) {
            return null;
        }
    }

    public static String format(Instant t) {
        return t == null ? "" : TIME.format(LocalDateTime.ofInstant(t, ZoneOffset.UTC));
    }
}
