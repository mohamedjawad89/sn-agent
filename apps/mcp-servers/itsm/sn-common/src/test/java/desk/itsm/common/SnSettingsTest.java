package desk.itsm.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.HashMap;
import java.util.Map;

import org.eclipse.microprofile.config.Config;
import org.junit.jupiter.api.Test;

import desk.itsm.common.sn.SnSettings;
import io.smallrye.config.PropertiesConfigSource;
import io.smallrye.config.SmallRyeConfigBuilder;

/** F5: SN_URL and SN_TOKEN_URL must be https unless SN_ALLOW_HTTP=true (the local mock only). */
class SnSettingsTest {

    private static Config config(Map<String, String> extra) {
        Map<String, String> m = new HashMap<>(Map.of("sn.client-id", "id", "sn.client-secret", "s"));
        m.putAll(extra);
        return new SmallRyeConfigBuilder().withSources(new PropertiesConfigSource(m, "test", 500)).build();
    }

    @Test
    void httpsIsAccepted() {
        SnSettings s = SnSettings.from(config(Map.of("sn.url", "https://instance.example/")));
        assertEquals("https://instance.example/oauth_token.do", s.tokenUrl().toString());
    }

    @Test
    void plainHttpIsRefused() {
        IllegalStateException e = assertThrows(IllegalStateException.class,
                () -> SnSettings.from(config(Map.of("sn.url", "http://instance.example"))));
        assertTrue(e.getMessage().startsWith("SN_URL must be an https URL"), e.getMessage());
    }

    @Test
    void plainHttpTokenUrlIsRefused() {
        IllegalStateException e = assertThrows(IllegalStateException.class, () -> SnSettings.from(config(
                Map.of("sn.url", "https://instance.example", "sn.token-url", "http://instance.example/oauth_token.do"))));
        assertTrue(e.getMessage().startsWith("SN_TOKEN_URL must be an https URL"), e.getMessage());
    }

    @Test
    void otherSchemesAreRefusedEvenWithTheFlag() {
        assertThrows(IllegalStateException.class, () -> SnSettings.from(
                config(Map.of("sn.url", "ftp://instance.example", "sn.allow-http", "true"))));
    }

    @Test
    void theTestFlagAllowsHttp() {
        SnSettings s = SnSettings.from(config(Map.of("sn.url", "http://127.0.0.1:18080", "sn.allow-http", "true")));
        assertEquals("http://127.0.0.1:18080", s.url().toString());
    }
}
