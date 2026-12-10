package desk.itsm.mock;

import java.util.List;
import java.util.Map;

import io.quarkus.test.junit.QuarkusTestProfile;

/** Runs a server's tests with ITSM_BACKEND=servicenow against the mock, OAuth client credentials. */
public class ServiceNowProfile implements QuarkusTestProfile {

    @Override
    public Map<String, String> getConfigOverrides() {
        return Map.of("itsm.backend", "servicenow", "sn.auth", "oauth",
                "sn.client-id", SnMock.CLIENT_ID, "sn.client-secret", SnMock.CLIENT_SECRET);
    }

    @Override
    public List<TestResourceEntry> testResources() {
        return List.of(new TestResourceEntry(SnMockResource.class));
    }

    /** The stated fallback: basic authentication with the integration user. */
    public static class Basic extends ServiceNowProfile {
        @Override
        public Map<String, String> getConfigOverrides() {
            return Map.of("itsm.backend", "servicenow", "sn.auth", "basic",
                    "sn.user", SnMock.USER, "sn.password", SnMock.PASSWORD);
        }
    }
}
