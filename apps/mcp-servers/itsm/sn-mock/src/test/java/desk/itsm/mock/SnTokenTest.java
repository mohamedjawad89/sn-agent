package desk.itsm.mock;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.net.http.HttpClient;
import java.time.Clock;
import java.time.Duration;
import java.time.Instant;
import java.time.ZoneId;
import java.time.ZoneOffset;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.logging.Handler;
import java.util.logging.Level;
import java.util.logging.LogRecord;
import java.util.logging.Logger;

import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.BeforeAll;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;

import desk.itsm.common.ToolError;
import desk.itsm.common.sn.QueryEncoder;
import desk.itsm.common.sn.SnClient;
import desk.itsm.common.sn.SnSettings;

/** OAuth client credentials against the mock's /oauth_token.do (WP14 "token tests"). */
class SnTokenTest {

    static SnMock mock;

    /** A clock the test moves forward. */
    static final class MovingClock extends Clock {
        Instant now = Instant.now();

        @Override
        public ZoneId getZone() {
            return ZoneOffset.UTC;
        }

        @Override
        public Clock withZone(ZoneId zone) {
            return this;
        }

        @Override
        public Instant instant() {
            return now;
        }
    }

    @BeforeAll
    static void start() {
        mock = SnMock.start();
    }

    @AfterAll
    static void stop() {
        mock.close();
    }

    @BeforeEach
    void seed() {
        mock.reset();
        mock.tokenLifetime(1800);
        mock.clientSecret(SnMock.CLIENT_SECRET);
        MockSeed.load(mock);
    }

    static SnClient client(Optional<String> scope, MovingClock clock) {
        return client(SnMock.CLIENT_SECRET, scope, clock);
    }

    static SnClient client(String secret, Optional<String> scope, MovingClock clock) {
        return new SnClient(SnSettings.oauth(mock.url(), SnMock.CLIENT_ID, secret, scope), HttpClient.newHttpClient(),
                clock);
    }

    static void read(SnClient c) {
        c.list("incident", QueryEncoder.query().eq("number", "INC0010001"), "number", 1, 0);
    }

    @Test
    void tokenFetchedOnceAndReused() {
        SnClient c = client(Optional.empty(), new MovingClock());
        read(c);
        read(c);
        read(c);
        assertEquals(1, c.tokens().requests());
        assertEquals(1, mock.tokenForms().size());
        assertEquals(0, mock.missingJsonHeaders());
    }

    @Test
    void refreshedBeforeExpiry() {
        mock.tokenLifetime(120);
        MovingClock clock = new MovingClock();
        SnClient c = client(Optional.empty(), clock);
        read(c);
        clock.now = clock.now.plusSeconds(59);    // 61 s left: still good
        read(c);
        assertEquals(1, c.tokens().requests());
        clock.now = clock.now.plusSeconds(2);     // 59 s left: renewed before use
        read(c);
        assertEquals(2, c.tokens().requests());
        assertEquals(2, mock.issuedTokens().size());
        assertNotEquals(mock.issuedTokens().get(0), mock.issuedTokens().get(1));
    }

    @Test
    void oneRetryAfter401ThenForbidden() {
        SnClient c = client(Optional.empty(), new MovingClock());
        read(c);
        mock.revokeTokens();                       // the instance forgot the token: one new token, call succeeds
        read(c);
        assertEquals(2, c.tokens().requests());
        mock.rejectBearer(true);                   // every token refused: one refresh, then SN_FORBIDDEN
        ToolError e = assertThrows(ToolError.class, () -> read(c));
        assertEquals(ToolError.SN_FORBIDDEN, e.code());
        assertEquals(3, c.tokens().requests());
    }

    @Test
    void badSecretIsForbidden() {
        SnClient c = client("wrong", Optional.empty(), new MovingClock());
        assertEquals(ToolError.SN_FORBIDDEN, assertThrows(ToolError.class, () -> read(c)).code());
        assertTrue(mock.requests().stream().noneMatch(r -> r.startsWith("GET /api/now/table")));
    }

    @Test
    void scopeSentOnlyWhenSet() {
        read(client(Optional.empty(), new MovingClock()));
        read(client(Optional.of("desk_rest_api"), new MovingClock()));
        List<Map<String, String>> forms = mock.tokenForms();
        assertEquals(List.of("grant_type", "client_id", "client_secret"), List.copyOf(forms.get(0).keySet()));
        assertEquals("client_credentials", forms.get(0).get("grant_type"));
        assertEquals("desk_rest_api", forms.get(1).get("scope"));
        assertEquals(4, forms.get(1).size());
    }

    @Test
    void neitherSecretNorTokenIsLogged() {
        String secret = "s3cr3t-Value-Xy9-not-for-logs";
        mock.clientSecret(secret);
        List<String> lines = new ArrayList<>();
        Handler capture = new Handler() {
            @Override
            public void publish(LogRecord r) {
                lines.add(r.getLoggerName() + " " + r.getMessage() + " " + r.getThrown());
            }

            @Override
            public void flush() {
            }

            @Override
            public void close() {
            }
        };
        Logger root = Logger.getLogger("");
        Level before = root.getLevel();
        root.setLevel(Level.ALL);
        Logger.getLogger("desk.itsm").setLevel(Level.ALL);
        root.addHandler(capture);
        List<String> errors = new ArrayList<>();
        try {
            SnClient c = client(secret, Optional.of("desk_rest_api"), new MovingClock());
            read(c);
            mock.revokeTokens();
            read(c);
            mock.failNext("incident", 403);
            errors.add(assertThrows(ToolError.class, () -> read(c)).json());
            mock.rejectBearer(true);
            errors.add(assertThrows(ToolError.class, () -> read(c)).json());
            mock.rejectBearer(false);
            errors.add(assertThrows(ToolError.class, () -> read(client("wrong-" + secret, Optional.empty(),
                    new MovingClock()))).json());
            SnClient slow = new SnClient(SnSettings.oauth(mock.url(), SnMock.CLIENT_ID, secret, Optional.empty())
                    .withTimeout(Duration.ofMillis(300)), HttpClient.newHttpClient(), new MovingClock());
            mock.delayNext(1000);
            errors.add(assertThrows(ToolError.class, () -> read(slow)).json());
            assertFalse(c.settings().toString().contains(secret));
        } finally {
            root.removeHandler(capture);
            root.setLevel(before);
        }
        assertFalse(lines.isEmpty(), "the flows above log warnings");
        List<String> tokens = mock.issuedTokens();
        assertFalse(tokens.isEmpty());
        for (String text : concat(lines, errors)) {
            assertFalse(text.contains(secret), "secret in: " + text);
            for (String t : tokens) {
                assertFalse(text.contains(t), "token in: " + text);
            }
        }
    }

    private static List<String> concat(List<String> a, List<String> b) {
        List<String> out = new ArrayList<>(a);
        out.addAll(b);
        return out;
    }
}
