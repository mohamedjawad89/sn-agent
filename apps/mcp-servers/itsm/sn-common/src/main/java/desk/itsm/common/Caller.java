package desk.itsm.common;

import java.util.Map;
import java.util.Optional;
import java.util.regex.Pattern;

/**
 * Who a tool call is for: the person and the agent client acting for them. In secured mode the MCP gateway sets
 * {@value #HEADER} to {@code user=<person> agent=<client>} on every allowed call and overwrites any value a client
 * sent. The parse is strict: exactly the two pairs, in that order, values {@code [a-z0-9.-]{1,64}}; anything else is
 * invalid, and the header is never used whole as a name.
 */
public record Caller(String user, String agent) {

    public static final String HEADER = "x-parasol-caller";

    /** Free mode: the tools never learn who is asking. */
    public static final Caller FREE = new Caller("unknown", "shared-assistant");

    private static final Pattern VALUE = Pattern.compile("[a-z0-9.-]{1,64}");

    /** The caller the header names, or empty when the header is missing or not exactly two valid pairs. */
    public static Optional<Caller> parse(String header) {
        if (header == null) {
            return Optional.empty();
        }
        String[] pairs = header.split(" ", -1);
        if (pairs.length != 2 || !pairs[0].startsWith("user=") || !pairs[1].startsWith("agent=")) {
            return Optional.empty();
        }
        String user = pairs[0].substring("user=".length());
        String agent = pairs[1].substring("agent=".length());
        if (!VALUE.matcher(user).matches() || !VALUE.matcher(agent).matches()) {
            return Optional.empty();
        }
        return Optional.of(new Caller(user, agent));
    }

    /**
     * Readable names for known agent clients, written in work notes in place of the client id. The client itself
     * keeps its id in Keycloak, the gateway and the header; only the note people read changes. The desk's agent is
     * parasol-claims-agent in realm parasol and msg-desk-agent in realm msg (ITSM_REALM): both read desk-assistant.
     */
    static final Map<String, String> AGENT_LABELS = Map.of(
            "parasol-claims-agent", "desk-assistant",
            "msg-desk-agent", "desk-assistant");

    /** The exact caller: {@code user=<person> agent=<client>}. */
    @Override
    public String toString() {
        return "user=" + user + " agent=" + agent;
    }

    /** As the work notes write it: {@code user=<person> agent=<label>}, a known client id replaced by its label. */
    public String forNote() {
        return "user=" + user + " agent=" + AGENT_LABELS.getOrDefault(agent, agent);
    }
}
