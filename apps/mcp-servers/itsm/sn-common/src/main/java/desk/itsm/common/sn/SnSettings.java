package desk.itsm.common.sn;

import java.net.URI;
import java.nio.file.Path;
import java.time.Duration;
import java.util.Locale;
import java.util.Optional;

import org.eclipse.microprofile.config.Config;

/**
 * How the ServiceNow store reaches the instance (HANDOVERS "Tool contracts", runtime table). Read from config,
 * so the environment variables map directly: {@code SN_URL} is {@code sn.url}, {@code SN_CLIENT_ID} is
 * {@code sn.client-id}, {@code ITSM_TAG} is {@code itsm.tag}, and so on.
 * <p>
 * Reads are scoped to the demo: incidents and changes by the tag ({@code correlation_id}), articles by the
 * knowledge base {@code SN_KB_BASE} ({@code sn.kb-base}) when it is set.
 * <p>
 * {@link #toString()} leaves out the client secret and the password: nothing here may reach a log.
 */
public record SnSettings(URI url, URI tokenUrl, Auth auth, String clientId, String clientSecret, String user,
        String password, Optional<String> scope, Duration timeout, int pageSize, String tag,
        Optional<String> callerId, SnMaps maps, Optional<String> kbBase,
        Optional<String> changeGroup) {

    /** {@code oauth} (default, client credentials) or {@code basic} (the stated fallback). */
    public enum Auth {
        OAUTH, BASIC
    }

    /** Hard cap on one Table API page (the guide's limit 1-50). */
    public static final int MAX_PAGE = 50;
    public static final String DEFAULT_TAG = "DEMO-ITSM";
    /** The assignment group a new change gets ({@code SN_CHANGE_GROUP}); {@code none} leaves it empty. */
    public static final String DEFAULT_CHANGE_GROUP = "Change Management";

    public static SnSettings from(Config c) {
        String url = c.getOptionalValue("sn.url", String.class).filter(s -> !s.isBlank())
                .orElseThrow(() -> new IllegalStateException("ITSM_BACKEND=servicenow needs SN_URL"));
        URI base = URI.create(url.endsWith("/") ? url.substring(0, url.length() - 1) : url);
        URI token = c.getOptionalValue("sn.token-url", String.class).filter(s -> !s.isBlank()).map(URI::create)
                .orElse(URI.create(base + "/oauth_token.do"));
        boolean allowHttp = c.getOptionalValue("sn.allow-http", Boolean.class).orElse(false);
        requireHttps(base, "SN_URL", allowHttp);
        requireHttps(token, "SN_TOKEN_URL", allowHttp);
        Auth auth = switch (c.getOptionalValue("sn.auth", String.class).orElse("oauth").trim().toLowerCase(Locale.ROOT)) {
            case "", "oauth" -> Auth.OAUTH;
            case "basic" -> Auth.BASIC;
            default -> throw new IllegalStateException("SN_AUTH must be oauth or basic");
        };
        String id = text(c, "sn.client-id");
        String secret = text(c, "sn.client-secret");
        String user = text(c, "sn.user");
        String password = text(c, "sn.password");
        if (auth == Auth.OAUTH && (id == null || secret == null)) {
            throw new IllegalStateException("SN_AUTH=oauth needs SN_CLIENT_ID and SN_CLIENT_SECRET");
        }
        if (auth == Auth.BASIC && (user == null || password == null)) {
            throw new IllegalStateException("SN_AUTH=basic needs SN_USER and SN_PASSWORD");
        }
        int timeout = c.getOptionalValue("sn.timeout-ms", Integer.class).orElse(8000);
        int rows = Math.max(1, Math.min(MAX_PAGE, c.getOptionalValue("sn.max-rows", Integer.class).orElse(20)));
        SnMaps maps = c.getOptionalValue("sn.map-file", String.class).filter(s -> !s.isBlank())
                .map(p -> SnMaps.load(Path.of(p))).orElse(SnMaps.defaults());
        return new SnSettings(base, token, auth, id, secret, user, password,
                Optional.ofNullable(text(c, "sn.scope")), Duration.ofMillis(timeout), rows,
                c.getOptionalValue("itsm.tag", String.class).filter(s -> !s.isBlank()).orElse(DEFAULT_TAG),
                Optional.ofNullable(text(c, "sn.caller-id")), maps, Optional.ofNullable(text(c, "sn.kb-base")),
                changeGroup(text(c, "sn.change-group")));
    }

    /**
     * Credentials and tokens travel only over https. {@code SN_ALLOW_HTTP=true} lifts this for the local Table API
     * mock in tests; never set it for an instance.
     */
    static void requireHttps(URI uri, String name, boolean allowHttp) {
        String scheme = uri.getScheme() == null ? "" : uri.getScheme().toLowerCase(Locale.ROOT);
        if (scheme.equals("https") || (allowHttp && scheme.equals("http"))) {
            return;
        }
        throw new IllegalStateException(name + " must be an https URL (SN_ALLOW_HTTP=true only for the local mock)");
    }

    static Optional<String> changeGroup(String configured) {
        if (configured == null) {
            return Optional.of(DEFAULT_CHANGE_GROUP);
        }
        return "none".equalsIgnoreCase(configured) ? Optional.empty() : Optional.of(configured);
    }

    private static String text(Config c, String name) {
        return c.getOptionalValue(name, String.class).map(String::trim).filter(s -> !s.isEmpty()).orElse(null);
    }

    /** Settings for OAuth client credentials (tests and tools). */
    public static SnSettings oauth(URI url, String clientId, String clientSecret, Optional<String> scope) {
        return new SnSettings(url, URI.create(url + "/oauth_token.do"), Auth.OAUTH, clientId, clientSecret, null, null,
                scope, Duration.ofMillis(8000), 20, DEFAULT_TAG, Optional.empty(), SnMaps.defaults(), Optional.empty(),
                Optional.of(DEFAULT_CHANGE_GROUP));
    }

    /** Settings for the basic-authentication fallback (tests). */
    public static SnSettings basic(URI url, String user, String password) {
        return new SnSettings(url, URI.create(url + "/oauth_token.do"), Auth.BASIC, null, null, user, password,
                Optional.empty(), Duration.ofMillis(8000), 20, DEFAULT_TAG, Optional.empty(), SnMaps.defaults(), Optional.empty(),
                Optional.of(DEFAULT_CHANGE_GROUP));
    }

    public SnSettings withTimeout(Duration t) {
        return new SnSettings(url, tokenUrl, auth, clientId, clientSecret, user, password, scope, t, pageSize, tag,
                callerId, maps, kbBase, changeGroup);
    }

    public SnSettings withPageSize(int rows) {
        return new SnSettings(url, tokenUrl, auth, clientId, clientSecret, user, password, scope, timeout,
                Math.max(1, Math.min(MAX_PAGE, rows)), tag, callerId, maps, kbBase, changeGroup);
    }

    public SnSettings withKbBase(String sysId) {
        return new SnSettings(url, tokenUrl, auth, clientId, clientSecret, user, password, scope, timeout, pageSize,
                tag, callerId, maps, Optional.ofNullable(sysId), changeGroup);
    }

    public SnSettings withChangeGroup(String name) {
        return new SnSettings(url, tokenUrl, auth, clientId, clientSecret, user, password, scope, timeout, pageSize,
                tag, callerId, maps, kbBase, Optional.ofNullable(name));
    }

    @Override
    public String toString() {
        return "SnSettings[url=" + url + ", tokenUrl=" + tokenUrl + ", auth=" + auth + ", scope set="
                + scope.isPresent() + ", timeout=" + timeout + ", pageSize=" + pageSize + ", tag=" + tag + ", kbBase set=" + kbBase.isPresent()
                + ", changeGroup=" + changeGroup.orElse("none") + "]";
    }
}
