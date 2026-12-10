package desk.itsm.common.sn;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashMap;
import java.util.Map;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

/**
 * The value maps between the tool contract's words and the instance's choice values (never labels; KB0816149).
 * Defaults are the usual out-of-box values; every one is {@code [UNVERIFIED]} until the human confirms it on the
 * instance, and {@code SN_MAP_FILE} overrides any of them. The file is JSON with the same section names, each a
 * map of contract word to instance value, for example {@code {"incident_state":{"resolved":"6"}}}; sections and
 * entries not in the file keep their defaults.
 */
public final class SnMaps {

    public static final String INCIDENT_STATE = "incident_state";
    public static final String CLOSE_CODE = "close_code";
    public static final String CHANGE_STATE = "change_state";
    public static final String APPROVAL_STATE = "approval_state";
    public static final String CI_STATUS = "ci_status";
    /** Contract priority to {@code "<impact>/<urgency>"}. */
    public static final String IMPACT_URGENCY = "impact_urgency";

    private static final Map<String, Map<String, String>> DEFAULTS = new LinkedHashMap<>();

    static {
        DEFAULTS.put(INCIDENT_STATE, ordered("new", "1", "in_progress", "2", "on_hold", "3", "resolved", "6",
                "closed", "7", "cancelled", "8"));
        DEFAULTS.put(CLOSE_CODE, ordered("Duplicate", "Duplicate", "Solved", "Solution provided",
                "Workaround", "Workaround provided"));
        DEFAULTS.put(CHANGE_STATE, ordered("new", "-5", "assess", "-4", "authorize", "-3", "scheduled", "-2",
                "implement", "-1", "review", "0", "closed", "3", "cancelled", "4"));
        DEFAULTS.put(APPROVAL_STATE, ordered("requested", "requested", "approved", "approved", "rejected", "rejected",
                "not_requested", "not requested", "cancelled", "cancelled"));
        DEFAULTS.put(CI_STATUS, ordered("operational", "1", "non_operational", "2", "repair_in_progress", "3",
                "dr_standby", "4", "ready", "5", "retired", "6"));
        DEFAULTS.put(IMPACT_URGENCY, ordered("1", "1/1", "2", "1/2", "3", "2/2", "4", "2/3", "5", "3/3"));
    }

    private final Map<String, Map<String, String>> maps;

    private SnMaps(Map<String, Map<String, String>> maps) {
        this.maps = maps;
    }

    public static SnMaps defaults() {
        return new SnMaps(copy(DEFAULTS));
    }

    /** Defaults overridden by the JSON file (SN_MAP_FILE). */
    public static SnMaps load(Path file) {
        try {
            JsonNode root = new ObjectMapper().readTree(Files.readString(file));
            Map<String, Map<String, String>> m = copy(DEFAULTS);
            root.fields().forEachRemaining(section -> {
                Map<String, String> target = m.get(section.getKey());
                if (target == null) {
                    throw new IllegalStateException("SN_MAP_FILE: unknown section " + section.getKey());
                }
                section.getValue().fields().forEachRemaining(e -> target.put(e.getKey(), e.getValue().asText()));
            });
            return new SnMaps(m);
        } catch (IOException e) {
            throw new IllegalStateException("cannot read SN_MAP_FILE: " + e.getMessage(), e);
        }
    }

    /** The instance value for a contract word; the word itself if the map has no entry. */
    public String toInstance(String section, String word) {
        if (word == null) {
            return null;
        }
        return maps.get(section).getOrDefault(word, word);
    }

    /** The contract word for an instance value; the value itself if the map has no entry. */
    public String toContract(String section, String value) {
        if (value == null || value.isEmpty()) {
            return null;
        }
        for (Map.Entry<String, String> e : maps.get(section).entrySet()) {
            if (e.getValue().equals(value)) {
                return e.getKey();
            }
        }
        return value;
    }

    /** Impact and urgency for a contract priority 1-5. */
    public String[] impactUrgency(int priority) {
        String v = maps.get(IMPACT_URGENCY).get(Integer.toString(priority));
        if (v == null || !v.matches("\\d/\\d")) {
            throw new IllegalStateException("no impact/urgency for priority " + priority);
        }
        return v.split("/");
    }

    public Map<String, String> section(String name) {
        return Map.copyOf(maps.get(name));
    }

    private static Map<String, String> ordered(String... kv) {
        Map<String, String> m = new LinkedHashMap<>();
        for (int i = 0; i < kv.length; i += 2) {
            m.put(kv[i], kv[i + 1]);
        }
        return m;
    }

    private static Map<String, Map<String, String>> copy(Map<String, Map<String, String>> src) {
        Map<String, Map<String, String>> m = new LinkedHashMap<>();
        src.forEach((k, v) -> m.put(k, new LinkedHashMap<>(v)));
        return m;
    }
}
