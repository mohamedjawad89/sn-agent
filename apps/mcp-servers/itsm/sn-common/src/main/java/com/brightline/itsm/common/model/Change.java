package com.brightline.itsm.common.model;

import java.time.Instant;
import java.util.ArrayList;
import java.util.List;

/**
 * A change request (ServiceNow table change_request, approvals from sysapproval_approver). Times may be
 * null (a draft has no start or end date).
 */
public record Change(String key, String number, String sysId, String shortDescription, String description,
        String type, String state, String approval, String cmdbCi, Instant startDate, Instant endDate,
        Instant requestedAt, String relatedIncident, String rollbackOf, List<Approval> approvals,
        List<Note> workNotes) {

    public Change {
        approvals = List.copyOf(approvals == null ? List.of() : approvals);
        workNotes = List.copyOf(workNotes == null ? List.of() : workNotes);
    }

    /** The time "recent" is measured on: start_date or, if empty, requested_at. */
    public Instant recentAt() {
        return startDate != null ? startDate : requestedAt;
    }

    public Change withStateAndApproval(String newState, String newApproval) {
        return new Change(key, number, sysId, shortDescription, description, type, newState, newApproval, cmdbCi,
                startDate, endDate, requestedAt, relatedIncident, rollbackOf, approvals, workNotes);
    }

    public Change withApproval(Approval row) {
        List<Approval> rows = new ArrayList<>(approvals);
        rows.add(row);
        return new Change(key, number, sysId, shortDescription, description, type, state, approval, cmdbCi,
                startDate, endDate, requestedAt, relatedIncident, rollbackOf, rows, workNotes);
    }

    public Change withNote(Note note) {
        List<Note> notes = new ArrayList<>(workNotes);
        notes.add(note);
        return new Change(key, number, sysId, shortDescription, description, type, state, approval, cmdbCi,
                startDate, endDate, requestedAt, relatedIncident, rollbackOf, approvals, notes);
    }
}
