package desk.portal;

import static io.restassured.RestAssured.given;
import static org.hamcrest.Matchers.anyOf;
import static org.hamcrest.Matchers.is;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.security.KeyPair;
import java.security.KeyPairGenerator;
import java.security.Signature;
import java.security.interfaces.RSAPublicKey;
import java.time.Instant;
import java.util.Base64;
import java.util.List;
import java.util.Map;

import org.junit.jupiter.api.Test;
import desk.portal.ai.AgentService;

import com.sun.net.httpserver.HttpServer;

import io.quarkus.test.InjectMock;
import io.quarkus.test.common.QuarkusTestResource;
import io.quarkus.test.common.QuarkusTestResourceLifecycleManager;
import io.quarkus.test.junit.QuarkusTest;
import io.restassured.http.ContentType;
import io.restassured.specification.RequestSpecification;

/** The assistant's REST endpoint needs a signed-in user, with the sign-in settings of both environments (hybrid). */
@QuarkusTest
@QuarkusTestResource(value = AgentAccessTest.SignIn.class, restrictToAnnotatedClass = true)
class AgentAccessTest {

    @InjectMock
    AgentService agent;

    static RequestSpecification question() {
        return given().redirects().follow(false).contentType(ContentType.JSON).body("{\"question\": \"Is package tracking healthy?\"}");
    }

    @Test
    void noTokenIsRefused() {
        question().post("/agent/ask").then().statusCode(anyOf(is(302), is(401)));   // 302: to the login page
        verify(agent, never()).answer(any(), any(), any());
    }

    @Test
    void aTokenThatIsNotValidIsRefused() throws Exception {
        String good = SignIn.token(SignIn.ISSUER.keys, 300);
        KeyPair other = SignIn.newKeys();
        for (String bad : List.of("x", SignIn.token(other, 300), SignIn.token(SignIn.ISSUER.keys, -300), good.substring(0, good.lastIndexOf('.') + 1))) {
            question().header("Authorization", "Bearer " + bad).post("/agent/ask").then().statusCode(401);
        }
        verify(agent, never()).answer(any(), any(), any());
    }

    @Test
    void aValidTokenIsAnswered() throws Exception {
        when(agent.answer(any(), any(), any())).thenReturn(new AgentService.AgentAnswer(null, "Yes.", List.of(), null, null, "lena", "test", null, false, null, null));
        question().header("Authorization", "Bearer " + SignIn.token(SignIn.ISSUER.keys, 300)).post("/agent/ask")
                .then().statusCode(200).body("answer", is("Yes."));
    }

    @Test
    void healthStaysPublic() {
        given().redirects().follow(false).get("/q/health/live").then().statusCode(200);
    }

    /** A made-up sign-in service on this machine: its settings page and its public key. */
    public static class SignIn implements QuarkusTestResourceLifecycleManager {
        static SignIn ISSUER;
        KeyPair keys;
        String url;
        HttpServer server;

        static KeyPair newKeys() throws Exception {
            KeyPairGenerator g = KeyPairGenerator.getInstance("RSA");
            g.initialize(2048);
            return g.generateKeyPair();
        }

        static String b64(byte[] b) {
            return Base64.getUrlEncoder().withoutPadding().encodeToString(b);
        }

        static String unsigned(java.math.BigInteger n) {
            byte[] b = n.toByteArray();
            return b64(b[0] == 0 ? java.util.Arrays.copyOfRange(b, 1, b.length) : b);
        }

        static String token(KeyPair signer, long seconds) throws Exception {
            long now = Instant.now().getEpochSecond();
            String head = b64("{\"alg\":\"RS256\",\"typ\":\"JWT\",\"kid\":\"k\"}".getBytes(StandardCharsets.UTF_8));
            String body = b64("{\"iss\":\"%s\",\"sub\":\"lena\",\"preferred_username\":\"lena\",\"iat\":%d,\"exp\":%d}"
                    .formatted(ISSUER.url, now - 600, now + seconds).getBytes(StandardCharsets.UTF_8));
            Signature s = Signature.getInstance("SHA256withRSA");
            s.initSign(signer.getPrivate());
            s.update((head + "." + body).getBytes(StandardCharsets.US_ASCII));
            return head + "." + body + "." + b64(s.sign());
        }

        void page(String path, String json) {
            server.createContext(path, exchange -> {
                byte[] b = json.getBytes(StandardCharsets.UTF_8);
                exchange.getResponseHeaders().set("Content-Type", "application/json");
                exchange.sendResponseHeaders(200, b.length);
                exchange.getResponseBody().write(b);
                exchange.close();
            });
        }

        @Override
        public Map<String, String> start() {
            try {
                ISSUER = this;
                keys = newKeys();
                server = HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
                url = "http://localhost:" + server.getAddress().getPort() + "/realms/test";
                RSAPublicKey key = (RSAPublicKey) keys.getPublic();
                page("/realms/test/.well-known/openid-configuration",
                        "{\"issuer\":\"%1$s\",\"authorization_endpoint\":\"%1$s/auth\",\"token_endpoint\":\"%1$s/token\",\"jwks_uri\":\"%1$s/certs\",\"end_session_endpoint\":\"%1$s/logout\"}".formatted(url));
                page("/realms/test/certs", "{\"keys\":[{\"kty\":\"RSA\",\"use\":\"sig\",\"alg\":\"RS256\",\"kid\":\"k\",\"n\":\"%s\",\"e\":\"%s\"}]}"
                        .formatted(unsigned(key.getModulus()), unsigned(key.getPublicExponent())));
                server.start();
                return Map.of("quarkus.oidc.auth-server-url", url, "quarkus.oidc.client-id", "portal",
                        "quarkus.oidc.credentials.secret", "made-up-value-for-this-test-only", "quarkus.oidc.application-type", "hybrid",
                        "quarkus.quinoa", "false", "quarkus.otel.sdk.disabled", "true");
            } catch (Exception e) {
                throw new IllegalStateException(e);
            }
        }

        @Override
        public void stop() {
            server.stop(0);
        }
    }
}
