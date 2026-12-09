package com.brightline.itsm.common.memory;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;

import com.brightline.itsm.common.TextMatch;
import com.brightline.itsm.common.data.DataLoader;
import com.brightline.itsm.common.data.DataSet;
import com.brightline.itsm.common.model.Article;
import com.brightline.itsm.common.store.KnowledgeStore;

/** Articles in a map, loaded from {@code articles.json}. Read only. */
public final class MemoryKnowledgeStore implements KnowledgeStore, MemoryStore {

    private final DataLoader loader;
    private final Map<String, Article> byNumber = new LinkedHashMap<>();

    public MemoryKnowledgeStore(DataLoader loader) {
        this.loader = loader;
        reset();
    }

    @Override
    public synchronized void reset() {
        byNumber.clear();
        loader.load(DataSet.ARTICLES).articles().forEach(a -> byNumber.put(a.number(), a));
    }

    @Override
    public synchronized List<Article> search(String text, int limit) {
        List<String> words = TextMatch.words(text);
        record Hit(Article a, int score) {
        }
        List<Hit> hits = new ArrayList<>();
        for (Article a : byNumber.values()) {
            int s = TextMatch.score(words, a.number(), a.shortDescription(), a.text(), a.kbCategory());
            if (a.isPublished() && s > 0) {
                hits.add(new Hit(a, s));
            }
        }
        hits.sort(Comparator.comparingInt(Hit::score).reversed().thenComparing(h -> h.a().number()));
        return hits.stream().limit(limit).map(Hit::a).toList();
    }

    @Override
    public synchronized Optional<Article> get(String number) {
        return Optional.ofNullable(byNumber.get(number));
    }
}
