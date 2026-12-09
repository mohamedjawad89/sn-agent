package com.brightline.itsm.common.store;

import java.util.Optional;

import com.brightline.itsm.common.model.Incident;

/** The incident operations the sn-incident tools need. Arguments arrive validated by the tool. */
public interface IncidentStore {

    /**
     * @param text     words matched case-insensitively against short description and description; null = any
     * @param priority 1-5 or null
     * @param state    {@code open}, {@code resolved} or {@code any}
     * @param service  CI name or null
     * @param limit    1-20
     */
    record Query(String text, Integer priority, String state, String service, int limit) {
    }

    record NewIncident(String shortDescription, String description, int priority, String service,
            String relatedChange) {
    }

    /** Matches, highest priority first, then newest first. */
    Page<Incident> search(Query query);

    Optional<Incident> get(String number);

    /** Creates an incident in state {@code new} with the next number. */
    Incident create(NewIncident incident);

    /** Sets state, close code and close notes. Empty if the number is unknown. */
    Optional<Incident> updateState(String number, String state, String closeCode, String closeNotes);

    /** Appends a work note. Empty if the number is unknown. */
    Optional<Incident> appendWorkNote(String number, String text);
}
