package com.brightline.itsm.knowledge;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertTrue;
import static com.brightline.itsm.knowledge.McpWire.error;
import static com.brightline.itsm.knowledge.McpWire.ok;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;

import com.fasterxml.jackson.databind.JsonNode;

import io.quarkus.test.junit.QuarkusTest;
import jakarta.inject.Inject;

import org.junit.jupiter.api.Test;

@QuarkusTest
class KnowledgeToolsTest {

    @Inject
    KnowledgeTools tools;

    static List<String> fields(JsonNode n) {
        List<String> out = new ArrayList<>();
        n.fieldNames().forEachRemaining(out::add);
        return out;
    }

    @Test
    void theKnownErrorComesFirst() {
        JsonNode r = ok(tools.searchKnowledge("tracking page stale after release 4.18", null));
        JsonNode first = r.path("articles").get(0);
        assertEquals("KB0010007", first.path("number").asText());
        assertEquals(List.of("number", "sys_id", "short_description", "kb_category"), fields(first));
        assertEquals("Known error", first.path("kb_category").asText());
        assertTrue(r.path("articles").size() <= 5);
    }

    @Test
    void publishedOnly() {
        JsonNode r = ok(tools.searchKnowledge("tracking-db failover runbook", 10));
        r.path("articles").forEach(a -> assertTrue(!a.path("number").asText().equals("KB0010010")));
        assertEquals("NOT_FOUND", error(tools.getArticle("KB0010010")));
        assertEquals(0, ok(tools.searchKnowledge("zzzz qqqq", null)).path("articles").size());
    }

    @Test
    void getArticle() {
        JsonNode a = ok(tools.getArticle("kb0010007"));
        assertEquals(List.of("number", "short_description", "text"), fields(a));
        assertEquals("Tracking pages stale after release 4.18: roll back or flush the cache",
                a.path("short_description").asText());
        assertTrue(a.path("text").asText().contains("CHG0030012"));
        assertEquals("NOT_FOUND", error(tools.getArticle("KB0099999")));
        assertEquals("INVALID_ARGUMENT", error(tools.getArticle("INC0010001")));
    }

    @Test
    void argumentChecks() {
        assertEquals("INVALID_ARGUMENT", error(tools.searchKnowledge(null, null)));
        assertEquals("INVALID_ARGUMENT", error(tools.searchKnowledge("x".repeat(121), null)));
        assertEquals("INVALID_ARGUMENT", error(tools.searchKnowledge("tracking", 11)));
    }

    @Test
    void textIsCutTo12KbOnACharacterBoundary() {
        String cut = KnowledgeTools.cut("é".repeat(10_000));
        assertTrue(cut.getBytes(StandardCharsets.UTF_8).length <= KnowledgeTools.MAX_TEXT_BYTES);
        assertEquals(KnowledgeTools.MAX_TEXT_BYTES / 2, cut.length());
        assertEquals("short", KnowledgeTools.cut("short"));
    }
}
