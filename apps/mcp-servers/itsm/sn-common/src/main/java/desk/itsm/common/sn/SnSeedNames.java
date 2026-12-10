package desk.itsm.common.sn;

/**
 * Names the seed and the store agree on. [ASSUMED] until the human confirms them on the instance: the demo
 * caller and the approvers must exist as users ({@code user_name}); the seed does not create users.
 */
public final class SnSeedNames {

    /** Default {@code caller_id} on create_incident when SN_CALLER_ID is not set. */
    public static final String CALLER = "desk.caller";
    /** Relationship type the data set uses. */
    public static final String DEPENDS_ON = "Depends on::Used by";
    /** Prefix of the backout plan that records which change a rollback undoes (no standard field for it). */
    public static final String ROLLBACK_PREFIX = "Rollback of ";

    private SnSeedNames() {
    }
}
