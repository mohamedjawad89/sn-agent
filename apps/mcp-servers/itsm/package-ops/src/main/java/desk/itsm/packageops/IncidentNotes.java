package desk.itsm.packageops;

/**
 * Where send_customer_notice could write a work note on the incident, which lives in sn-incident (in R4: ServiceNow).
 * Today {@link NoIncidentNotes}: nothing is written to the incident (decision B); the notice carries the incident.
 */
public interface IncidentNotes {

    /** Adds the full work-note text (prefix line included) to the incident. */
    void add(String incident, String note);
}
