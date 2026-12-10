package desk.itsm.packageops;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assumptions.assumeTrue;

import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.List;
import java.util.regex.Pattern;
import java.util.stream.Stream;

import io.quarkus.test.junit.QuarkusTest;
import jakarta.inject.Inject;

import org.junit.jupiter.api.Test;

/**
 * Decision B (WP20b): package-ops records a notice and calls no other tool server. No MCP client is on its
 * classpath, the note hook writes nothing, and its sources make no outgoing HTTP call.
 */
@QuarkusTest
class NoIncidentCallTest {

    @Inject
    IncidentNotes incidentNotes;

    @Test
    void noMcpClientIsOnTheClasspath() {
        assertThrows(ClassNotFoundException.class, () -> Class.forName("dev.langchain4j.mcp.client.McpClient"));
        assertThrows(ClassNotFoundException.class,
                () -> Class.forName("io.quarkiverse.langchain4j.mcp.runtime.McpClientName"));
    }

    @Test
    void theNoteHookWritesNothing() {
        assertEquals(NoIncidentNotes.class, incidentNotes.getClass());   // @Singleton: not proxied
    }

    @Test
    void theSourcesMakeNoOutgoingCall() throws IOException {
        Path main = Path.of("src/main/java");
        assumeTrue(Files.isDirectory(main), "repository checkout only");
        Pattern outgoing = Pattern.compile("sn-incident|http://|https://|HttpClient|WebClient|RestClient|McpClient");
        try (Stream<Path> files = Files.walk(main)) {
            List<String> hits = files.filter(f -> f.toString().endsWith(".java")).filter(f -> {
                try {
                    return outgoing.matcher(Files.readString(f)).find();
                } catch (IOException e) {
                    throw new IllegalStateException(e);
                }
            }).map(Path::toString).toList();
            assertEquals(List.of(), hits);
        }
    }
}
