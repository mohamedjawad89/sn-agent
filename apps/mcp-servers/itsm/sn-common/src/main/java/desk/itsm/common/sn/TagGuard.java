package desk.itsm.common.sn;

import desk.itsm.common.ToolError;

/**
 * Tag-before-write: a write touches only records whose {@code correlation_id} is the demo tag ({@code ITSM_TAG}).
 * The guard GETs {@code sys_id,correlation_id} first and refuses with {@code NOT_DEMO_RECORD} before any PATCH.
 */
public final class TagGuard {

    private TagGuard() {
    }

    /** @return the row read; throws NOT_FOUND or NOT_DEMO_RECORD. */
    public static SnRow requireDemo(SnClient client, String table, String sysId, String what) {
        SnRow row = client.get(table, sysId, "sys_id,correlation_id")
                .orElseThrow(() -> ToolError.notFound(what));
        check(row, client.settings().tag(), what);
        return row;
    }

    /** Refuses a row already read whose tag is not the demo tag. */
    public static void check(SnRow row, String tag, String what) {
        if (!tag.equals(row.value("correlation_id"))) {
            throw new ToolError(ToolError.NOT_DEMO_RECORD, what + " is not a demo record; only records tagged "
                    + tag + " can be changed");
        }
    }
}
