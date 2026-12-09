package com.brightline.itsm.common.store;

import java.util.List;

/** One page of a search: the items returned and the total that matched before the limit. */
public record Page<T>(List<T> items, int total) {
    public Page {
        items = List.copyOf(items);
    }
}
