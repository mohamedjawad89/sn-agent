package desk.itsm.common;

/**
 * The text every write adds as a work note: {@code [<tool>] by user=<person> agent=<label or client> (<company>
 * assistant)}, then the note itself on the next line. In free mode the caller is fixed ({@link Caller#FREE}); in secured mode it is the gateway's header.
 * A known agent client is written by its label ({@link Caller#forNote()}).
 */
public final class WorkNote {

    /** The caller in free mode: the tools never see who is asking. */
    public static final String FREE_CALLER = Caller.FREE.toString();

    private WorkNote() {
    }

    /** The prefix line. */
    public static String format(String tool, String caller) {
        String who = Caller.parse(caller).map(Caller::forNote).orElse(caller);
        return "[" + tool + "] by " + who + " (" + Brand.COMPANY + " assistant)";
    }

    /** Prefix line plus the note text (blank text gives the prefix alone). */
    public static String format(String tool, String caller, String text) {
        String prefix = format(tool, caller);
        return text == null || text.isBlank() ? prefix : prefix + "\n" + text.strip();
    }
}
