package desk.itsm.common.model;

import java.time.Instant;
import java.util.List;
import java.util.Set;

/**
 * An incident (ServiceNow table incident). {@code key} is the stable data-set key; {@code cmdbCi} the
 * service or CI name; {@code relatedChange} a change number or null.
 */
public record Incident(String key, String number, String sysId, String shortDescription, String description,
        int priority, String state, String cmdbCi, Instant openedAt, String relatedChange,
        String closeCode, String closeNotes, List<Note> workNotes) {

    /** States that count as not open. */
    public static final Set<String> CLOSED_STATES = Set.of("resolved", "closed", "cancelled");
    /** Every state the store accepts. */
    public static final Set<String> STATES = Set.of("new", "in_progress", "on_hold", "resolved", "closed", "cancelled");

    public Incident {
        workNotes = workNotes == null ? null : List.copyOf(workNotes);   // null: the store could not read the notes (R4)
    }

    /** Open = state not resolved, closed or cancelled. */
    public boolean isOpen() {
        return !CLOSED_STATES.contains(state);
    }

    public Incident withState(String newState, String newCloseCode, String newCloseNotes) {
        return new Incident(key, number, sysId, shortDescription, description, priority, newState, cmdbCi, openedAt,
                relatedChange, newCloseCode, newCloseNotes, workNotes);
    }

    public Incident withNote(Note note) {
        List<Note> notes = new java.util.ArrayList<>(workNotes == null ? List.of() : workNotes);
        notes.add(note);
        return new Incident(key, number, sysId, shortDescription, description, priority, state, cmdbCi, openedAt,
                relatedChange, closeCode, closeNotes, notes);
    }
}
