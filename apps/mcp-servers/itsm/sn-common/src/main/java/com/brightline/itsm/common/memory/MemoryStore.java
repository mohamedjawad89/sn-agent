package com.brightline.itsm.common.memory;

/** An in-memory store: {@link #reset()} reloads the data set (relative times re-anchored at now). */
public interface MemoryStore {

    void reset();
}
