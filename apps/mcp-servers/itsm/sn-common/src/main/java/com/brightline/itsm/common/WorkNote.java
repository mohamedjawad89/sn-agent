package com.brightline.itsm.common;

/**
 * The text every write adds as a work note: {@code [<tool>] by user=<person> agent=<client> (Brightline
 * assistant)}, then the note itself on the next line. In free mode the caller is fixed ({@link Caller#FREE}); in secured mode it is the gateway's header.
 */
public final class WorkNote {

    /** The caller in free mode: the tools never see who is asking. */
    public static final String FREE_CALLER = Caller.FREE.toString();

    private WorkNote() {
    }

    /** The prefix line. */
    public static String format(String tool, String caller) {
        return "[" + tool + "] by " + caller + " (Brightline assistant)";
    }

    /** Prefix line plus the note text (blank text gives the prefix alone). */
    public static String format(String tool, String caller, String text) {
        String prefix = format(tool, caller);
        return text == null || text.isBlank() ? prefix : prefix + "\n" + text.strip();
    }
}
