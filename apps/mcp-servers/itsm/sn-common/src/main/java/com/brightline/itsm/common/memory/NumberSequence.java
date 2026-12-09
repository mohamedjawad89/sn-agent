package com.brightline.itsm.common.memory;

import java.util.concurrent.atomic.AtomicInteger;

/** Record numbers for new records: prefix plus seven digits (INC0010101, CHG0030101, KB0010101). */
final class NumberSequence {

    private final String prefix;
    private final int first;
    private final AtomicInteger next;

    NumberSequence(String prefix, int first) {
        this.prefix = prefix;
        this.first = first;
        this.next = new AtomicInteger(first);
    }

    String next() {
        return prefix + String.format("%07d", next.getAndIncrement());
    }

    void reset() {
        next.set(first);
    }
}
