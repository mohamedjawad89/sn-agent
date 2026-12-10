package desk.itsm.packageops;

/**
 * Where send_customer_notice could write a work note on the incident, which lives in the incident tool server (in R4: ServiceNow).
 * Today {@link NoIncidentNotes}: nothing is written to the incident (decision B); the notice carries the incident.
 */
public interface IncidentNotes {

    /** Adds the full work-note text (prefix line included) to the incident. */
    void add(String incident, String note);
}
