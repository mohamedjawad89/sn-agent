package desk.itsm.common;

/**
 * The company name in what the tool servers write (work notes). Change it here only: packages, labels and ids are
 * company-neutral (the work-note label {@code desk-assistant} too).
 */
public final class Brand {

    public static final String COMPANY = "MSG";

    /** What MSG stands for, for text that spells the name out once. */
    public static final String COMPANY_FULL_NAME = "Mission Settled Group";

    private Brand() {
    }
}
