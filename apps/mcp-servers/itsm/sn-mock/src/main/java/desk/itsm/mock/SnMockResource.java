package desk.itsm.mock;

import java.util.Map;

import io.quarkus.test.common.QuarkusTestResourceLifecycleManager;

/** Starts the mock on a free port with the data set loaded; gives the app sn.url (plain http, so
 * sn.allow-http is set). */
public class SnMockResource implements QuarkusTestResourceLifecycleManager {

    private SnMock mock;

    @Override
    public Map<String, String> start() {
        mock = SnMock.start();
        MockSeed.load(mock);
        return Map.of("sn.url", mock.url().toString(), "sn.allow-http", "true");
    }

    @Override
    public void stop() {
        if (mock != null) {
            mock.close();
        }
    }
}
