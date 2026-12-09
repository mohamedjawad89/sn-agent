package com.brightline.itsm.common.store;

import java.util.List;
import java.util.Optional;

import com.brightline.itsm.common.model.Article;

/** The knowledge operations the sn-knowledge tools need. */
public interface KnowledgeStore {

    /** Published articles matching any word of {@code text}, best match first, at most {@code limit}. */
    List<Article> search(String text, int limit);

    Optional<Article> get(String number);
}
