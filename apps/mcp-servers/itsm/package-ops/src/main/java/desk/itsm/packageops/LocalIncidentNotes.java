package desk.itsm.packageops;

import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import jakarta.inject.Singleton;

/** Keeps the notes in this server's memory, per incident (until the note reaches sn-incident itself). */
@Singleton
public class LocalIncidentNotes implements IncidentNotes {

    private final Map<String, List<String>> notes = new LinkedHashMap<>();

    @Override
    public synchronized void add(String incident, String note) {
        notes.computeIfAbsent(incident, k -> new ArrayList<>()).add(note);
    }

    public synchronized List<String> of(String incident) {
        return List.copyOf(notes.getOrDefault(incident, List.of()));
    }
}
