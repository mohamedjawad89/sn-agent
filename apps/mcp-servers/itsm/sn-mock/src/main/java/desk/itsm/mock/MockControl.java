package desk.itsm.mock;

import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;

import org.eclipse.microprofile.config.ConfigProvider;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import desk.itsm.common.memory.MemoryStore;

/**
 * Drives the running mock over its {@code /mock/*} control routes from a Quarkus test (the mock's URL is the
 * test's {@code sn.url}). {@link #reset(Object)} is what every tool test calls before each test: it reloads a
 * memory store, or reseeds the mock behind a ServiceNow store.
 */
public final class MockControl {

    private static final HttpClient HTTP = HttpClient.newHttpClient();
    private static final ObjectMapper JSON = new ObjectMapper();

    private MockControl() {
    }

    /** Back to the seeded data set, whichever store is behind the tools. */
    public static void reset(Object store) {
        if (store instanceof MemoryStore m) {
            m.reset();
        } else {
            call("reseed");
        }
    }

    /** Adds untagged records that belong to someone else (writes must refuse them). */
    public static void foreign() {
        call("foreign");
    }

    public static void failNext(String table, int status) {
        call("fail?table=" + table + "&status=" + status);
    }

    public static void failNext(String method, String table, int status) {
        call("fail?method=" + method + "&table=" + table + "&status=" + status);
    }

    public static void deny(String table) {
        call("deny?table=" + table);
    }

    /** DELETE refused with 403 and cancelling by the state models, as for the integration user's roles. */
    public static void noDelete(boolean on) {
        call("nodelete?on=" + on);
    }

    public static void revokeTokens() {
        call("revoke");
    }

    public static void rejectBearer(boolean on) {
        call("reject?on=" + on);
    }

    public static JsonNode snapshot(String table) {
        return call("snapshot?table=" + table);
    }

    public static JsonNode requests() {
        return call("requests");
    }

    private static JsonNode call(String action) {
        String base = ConfigProvider.getConfig().getValue("sn.url", String.class);
        try {
            HttpResponse<String> r = HTTP.send(HttpRequest.newBuilder(URI.create(base + "/mock/" + action))
                    .POST(HttpRequest.BodyPublishers.noBody()).build(), HttpResponse.BodyHandlers.ofString());
            if (r.statusCode() != 200) {
                throw new IllegalStateException("mock control " + action + ": " + r.statusCode());
            }
            return JSON.readTree(r.body());
        } catch (IOException e) {
            throw new IllegalStateException("mock control " + action + ": " + e.getMessage(), e);
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException(e);
        }
    }
}
