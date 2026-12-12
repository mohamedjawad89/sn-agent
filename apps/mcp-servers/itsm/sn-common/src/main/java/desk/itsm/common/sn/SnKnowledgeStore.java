package desk.itsm.common.sn;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Optional;

import desk.itsm.common.TextMatch;
import desk.itsm.common.model.Article;
import desk.itsm.common.store.KnowledgeStore;

/**
 * Knowledge through the Table API {@code kb_knowledge}, {@code workflow_state=published} only (the guide's
 * fallback to the Knowledge API; the demo articles sit in one knowledge base with no user criteria). The body
 * ({@code text}, HTML) is returned as plain text; {@code kb_category} shows its display value.
 */
public final class SnKnowledgeStore implements KnowledgeStore {

    static final String TABLE = "kb_knowledge";
    static final String FIELDS = "sys_id,number,short_description,text,kb_category,workflow_state";

    private final SnClient client;

    public SnKnowledgeStore(SnClient client) {
        this.client = client;
    }

    @Override
    public List<Article> search(String text, int limit) {
        List<String> words = TextMatch.words(text);
        record Hit(Article a, int score) {
        }
        List<Hit> hits = new ArrayList<>();
        for (SnRow r : client.listAll(TABLE, scope().eq("workflow_state", "published"), FIELDS,
                SnRefs.SCAN_ROWS).rows()) {
            Article a = map(r);
            int s = TextMatch.score(words, a.number(), a.shortDescription(), a.text(), a.kbCategory());
            if (a.isPublished() && s > 0) {
                hits.add(new Hit(a, s));
            }
        }
        hits.sort(Comparator.comparingInt(Hit::score).reversed().thenComparing(h -> h.a().number()));
        return hits.stream().limit(limit).map(Hit::a).toList();
    }

    /** By number; the tool shows it only if it is published (re-checked on every read). */
    @Override
    public Optional<Article> get(String number) {
        return client.list(TABLE, scope().eq("number", number), FIELDS, 1, 0).rows().stream().findFirst()
                .map(SnKnowledgeStore::map);
    }

    /** Articles have no demo tag: with {@code SN_KB_BASE} set, only the demo knowledge base is read. */
    private QueryEncoder scope() {
        QueryEncoder q = QueryEncoder.query();
        client.settings().kbBase().ifPresent(kb -> q.eq("kb_knowledge_base", kb));
        return q;
    }

    private static Article map(SnRow r) {
        return new Article(r.value("number"), r.value("number"), r.value("sys_id"), r.value("short_description"),
                SnRefs.plainText(r.value("text")), r.display("kb_category"), r.value("workflow_state"));
    }
}
