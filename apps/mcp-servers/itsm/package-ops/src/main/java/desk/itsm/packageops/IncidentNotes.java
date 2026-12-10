package desk.itsm.packageops;

/**
 * Where send_customer_notice writes its work note on the incident. The incident lives in sn-incident (in R4:
 * ServiceNow), not here; how the note gets there is open (god's decision on WP20b), so the tool only uses this.
 */
public interface IncidentNotes {

    /** Adds the full work-note text (prefix line included) to the incident. */
    void add(String incident, String note);
}
