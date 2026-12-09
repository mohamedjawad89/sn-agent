package com.brightline.itsm.knowledge;

import java.nio.charset.StandardCharsets;
import java.util.LinkedHashMap;
import java.util.Map;

import io.quarkiverse.mcp.server.Tool;
import io.quarkiverse.mcp.server.ToolArg;
import io.quarkiverse.mcp.server.ToolResponse;
import io.quarkus.runtime.Startup;
import io.vertx.core.http.HttpServerRequest;
import jakarta.enterprise.inject.Instance;
import jakarta.inject.Inject;
import jakarta.inject.Singleton;

import com.brightline.itsm.common.Caller;
import com.brightline.itsm.common.CallerPolicy;
import com.brightline.itsm.common.Args;
import com.brightline.itsm.common.RecordNumbers;
import com.brightline.itsm.common.ToolError;
import com.brightline.itsm.common.model.Article;
import com.brightline.itsm.common.store.KnowledgeStore;

/** The sn-knowledge tools (HANDOVERS "Tool contracts", sn-knowledge). Published articles only. */
@Startup
@Singleton
public class KnowledgeTools {

    @Inject
    CallerPolicy callers;

    /** The HTTP request of this tool call (the MCP transport keeps it current), for the gateway's caller header. */
    @Inject
    Instance<HttpServerRequest> request;

    /** Who this call is for: {@link Caller#FREE} in free mode; the gateway's header in secured mode, else refused. */
    Caller caller() {
        return callers.resolve(() -> {
            try {
                return request.get().getHeader(Caller.HEADER);
            } catch (RuntimeException noRequest) {   // no HTTP request (a direct call): no header
                return null;
            }
        });
    }

    /** get_article cuts {@code text} to this many bytes (UTF-8). */
    static final int MAX_TEXT_BYTES = 12 * 1024;

    @Inject
    KnowledgeStore store;

    @Tool(name = "search_knowledge", description = "Search Brightline's published knowledge articles (known errors, "
            + "how-tos) by words, best match first. Returns article numbers like KB0010007; cite the number.")
    public ToolResponse searchKnowledge(
            @ToolArg(description = "Words to look for (up to 120 characters)") String query,
            @ToolArg(description = "How many articles to return, 1 to 10 (default 5)", required = false) Integer limit) {
        return Mcp.run(this::caller, who -> {
            String q = Args.requiredText(query, 120, "query");
            int n = Args.range(limit, 1, 10, 5, "limit");
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("articles", store.search(q, n).stream().map(a -> {
                Map<String, Object> m = new LinkedHashMap<>();
                m.put("number", a.number());
                m.put("sys_id", a.sysId());
                m.put("short_description", a.shortDescription());
                m.put("kb_category", a.kbCategory());
                return m;
            }).toList());
            return out;
        });
    }

    @Tool(name = "get_article", description = "Read one published knowledge article by its number (for example "
            + "KB0010007).")
    public ToolResponse getArticle(@ToolArg(description = "Article number, for example KB0010007") String number) {
        return Mcp.run(this::caller, who -> {
            String n = RecordNumbers.require(number, RecordNumbers.ARTICLE, "number");
            Article a = store.get(n).filter(Article::isPublished)
                    .orElseThrow(() -> ToolError.notFound("Article " + n));
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("number", a.number());
            m.put("short_description", a.shortDescription());
            m.put("text", cut(a.text()));
            return m;
        });
    }

    /** The text cut to {@link #MAX_TEXT_BYTES} UTF-8 bytes, never inside a character. */
    static String cut(String text) {
        if (text.getBytes(StandardCharsets.UTF_8).length <= MAX_TEXT_BYTES) {
            return text;
        }
        StringBuilder out = new StringBuilder();
        int used = 0;
        for (int i = 0; i < text.length(); ) {
            int cp = text.codePointAt(i);
            int len = cp < 0x80 ? 1 : cp < 0x800 ? 2 : cp < 0x10000 ? 3 : 4;
            if (used + len > MAX_TEXT_BYTES) {
                break;
            }
            out.appendCodePoint(cp);
            used += len;
            i += Character.charCount(cp);
        }
        return out.toString();
    }
}
