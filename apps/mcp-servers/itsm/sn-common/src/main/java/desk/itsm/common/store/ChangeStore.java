package desk.itsm.common.store;

import java.time.Duration;
import java.util.List;
import java.util.Optional;

import desk.itsm.common.model.Approval;
import desk.itsm.common.model.Change;

/** The change operations the sn-change tools need. Arguments arrive validated by the tool. */
public interface ChangeStore {

    /**
     * @param service  CI name or null
     * @param window   how far back from now on start_date or, if empty, requested_at (future dates count)
     * @param approval {@code requested} or {@code any}
     * @param limit    1-20
     */
    record Query(String service, Duration window, String approval, int limit) {
    }

    record NewChange(String shortDescription, String description, String type, String service,
            String rollbackOf, String relatedIncident) {
    }

    /** Matches, newest first. */
    List<Change> list(Query query);

    Optional<Change> get(String number);

    /** Creates a change in state {@code new}, approval {@code requested}, with the next number. */
    Change create(NewChange change);

    /**
     * A warning for the caller when a new change lacks something its approval will need (on ServiceNow: the
     * assignment group); empty when nothing is missing.
     */
    default Optional<String> approvalPrerequisiteWarning(Change created) {
        return Optional.empty();
    }

    /** Sets state and approval. Empty if the number is unknown. */
    Optional<Change> updateState(String number, String state, String approval);

    /** Appends a work note. Empty if the number is unknown. */
    Optional<Change> appendWorkNote(String number, String text);

    /** The approval rows of a change. Empty if the number is unknown. */
    Optional<List<Approval>> listApprovals(String number);

    /** Appends an approval row. Empty if the number is unknown. */
    Optional<Change> addApproval(String number, Approval approval);
}
