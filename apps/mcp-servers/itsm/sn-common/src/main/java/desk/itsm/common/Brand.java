package desk.itsm.common;

import java.util.Locale;

/**
 * The company name in what the tool servers write (work notes). Change it here only: packages, labels and ids are
 * company-neutral.
 */
public final class Brand {

    public static final String COMPANY = "MSG";

    /** The work-note label of the desk assistant's client, e.g. {@code msg-desk-assistant}. */
    public static final String DESK_ASSISTANT = COMPANY.toLowerCase(Locale.ROOT) + "-desk-assistant";

    private Brand() {
    }
}
