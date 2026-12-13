package desk.itsm.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import java.util.Optional;

import org.junit.jupiter.api.Test;

/** WP9: the caller header's parse rule and ITSM_MODE. */
class CallerTest {

    @Test
    void aValidHeaderNamesPersonAndAgent() {
        Caller c = Caller.parse("user=lena agent=parasol-claims-agent").orElseThrow();
        assertEquals("lena", c.user());
        assertEquals("parasol-claims-agent", c.agent());
        assertEquals("user=lena agent=parasol-claims-agent", c.toString());
        assertEquals(Optional.of(new Caller("omar.h", "a-1.b")), Caller.parse("user=omar.h agent=a-1.b"));
    }

    @Test
    void aKnownClientIsWrittenByItsLabelInNotes() {
        assertEquals("user=lena agent=desk-assistant",
                Caller.parse("user=lena agent=parasol-claims-agent").orElseThrow().forNote());
        assertEquals("user=lena agent=agent-lena", new Caller("lena", "agent-lena").forNote());   // unknown: as is
        assertEquals("user=unknown agent=shared-assistant", Caller.FREE.forNote());
    }

    @Test
    void everythingElseIsInvalid() {
        String v64 = "a".repeat(64);
        assertTrue(Caller.parse("user=" + v64 + " agent=x").isPresent());   // 64 characters is the limit
        for (String bad : List.of(
                "",                                         // empty
                "user=lena",                                // one pair
                "user=lena agent=x extra=1",                // extra pair
                "user=lena agent=x ",                       // trailing space = a third, empty pair
                "agent=x user=lena",                        // wrong order
                "user=Lena agent=x",                        // uppercase
                "user=lena agent=X",
                "user=" + "a".repeat(65) + " agent=x",      // 65 characters
                "user=lena agent=" + "a".repeat(65),
                "user= agent=x",                            // empty value
                "user=lena  agent=x",                       // two spaces
                "user=lena\tagent=x",                       // tab
                "user=le na agent=x",
                "user=lena;rm agent=x",                     // character outside the set
                "user=lena@corp agent=x",
                "name=lena agent=x")) {
            assertEquals(Optional.empty(), Caller.parse(bad), bad);
        }
        assertEquals(Optional.empty(), Caller.parse(null));     // missing
    }

    @Test
    void freeModeIgnoresTheHeader() {
        CallerPolicy free = new CallerPolicy("free");
        assertEquals(Caller.FREE, free.resolve(() -> "user=lena agent=x"));
        assertEquals(Caller.FREE, free.resolve(() -> null));
        assertEquals(Caller.FREE, free.resolve(() -> { throw new AssertionError("free mode must not read the header"); }));
        assertEquals("user=unknown agent=shared-assistant", WorkNote.FREE_CALLER);
    }

    @Test
    void securedModeRefusesAMissingOrInvalidHeader() {
        CallerPolicy secured = new CallerPolicy("secured");
        assertEquals(new Caller("lena", "parasol-claims-agent"), secured.resolve(() -> "user=lena agent=parasol-claims-agent"));
        for (String bad : new String[] {null, "", "user=Lena agent=x", "user=lena agent=x extra=1"}) {
            ToolError e = assertThrows(ToolError.class, () -> secured.resolve(() -> bad));
            assertTrue(e.getMessage().contains("\"code\":\"CALLER_MISSING\""), e.getMessage());
        }
    }

    @Test
    void anUnknownModeFailsAtStartup() {
        assertThrows(IllegalStateException.class, () -> new CallerPolicy("Secured"));
        assertThrows(IllegalStateException.class, () -> new CallerPolicy(""));
    }

    @Test
    void theSecuredCallerIsWrittenInTheWorkNote() {
        Caller c = new CallerPolicy("secured").resolve(() -> "user=omar agent=parasol-claims-agent");
        assertEquals("[approve_change] by user=omar agent=desk-assistant (MSG assistant)\nlooks fine",
                WorkNote.format("approve_change", c.toString(), "looks fine"));
    }

    /** Realm msg (ITSM_REALM=msg): the desk's agent is msg-desk-agent; the note reads desk-assistant, as with parasol. */
    @Test
    void theMsgRealmDeskAgentIsWrittenByTheSameLabel() {
        Caller c = Caller.parse("user=lena agent=msg-desk-agent").orElseThrow();
        assertEquals("user=lena agent=desk-assistant", c.forNote());
        assertEquals("user=lena agent=msg-desk-agent", c.toString());   // the exact caller keeps the client id
        Caller m = new CallerPolicy("secured").resolve(() -> "user=omar agent=msg-desk-agent");
        assertEquals("[approve_change] by user=omar agent=desk-assistant (MSG assistant)\nlooks fine",
                WorkNote.format("approve_change", m.toString(), "looks fine"));
    }
}
