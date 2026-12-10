package desk.itsm.packageops;

import jakarta.inject.Singleton;

/**
 * Writes nothing (god's decision B for WP20b): the notice keeps its own record (incident, sender, template,
 * segment, recipients, time) and no tool server calls another around the gateway. A note writer that reaches
 * the incident tool server can replace this after 17 Dec.
 */
@Singleton
public class NoIncidentNotes implements IncidentNotes {

    @Override
    public void add(String incident, String note) {
        // intentionally empty
    }
}
