package desk.itsm.mock;

import java.util.Map;

import io.quarkus.test.common.QuarkusTestResourceLifecycleManager;

/** Starts the mock on a free port with the data set loaded; gives the app sn.url. */
public class SnMockResource implements QuarkusTestResourceLifecycleManager {

    private SnMock mock;

    @Override
    public Map<String, String> start() {
        mock = SnMock.start();
        MockSeed.load(mock);
        return Map.of("sn.url", mock.url().toString());
    }

    @Override
    public void stop() {
        if (mock != null) {
            mock.close();
        }
    }
}
