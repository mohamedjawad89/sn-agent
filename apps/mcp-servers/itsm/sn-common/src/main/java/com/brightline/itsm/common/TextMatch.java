package com.brightline.itsm.common;

import java.util.Arrays;
import java.util.List;
import java.util.Locale;

/**
 * Word matching for the search tools: a record matches when any word of the query (three characters or
 * more, or any number such as "4.18") occurs in one of its fields, case-insensitive. The score is the
 * number of query words found, so the best match can come first.
 */
public final class TextMatch {

    private TextMatch() {
    }

    public static List<String> words(String query) {
        if (query == null || query.isBlank()) {
            return List.of();
        }
        return Arrays.stream(query.toLowerCase(Locale.ROOT).split("[^a-z0-9.]+"))
                .map(w -> w.replaceAll("^\\.+|\\.+$", ""))
                .filter(w -> w.length() >= 3 || (!w.isEmpty() && w.chars().allMatch(Character::isDigit)))
                .distinct()
                .toList();
    }

    /** How many of the words occur in the fields (0 = no match). */
    public static int score(List<String> words, String... fields) {
        StringBuilder all = new StringBuilder();
        for (String f : fields) {
            if (f != null) {
                all.append(f.toLowerCase(Locale.ROOT)).append('\n');
            }
        }
        String hay = all.toString();
        int n = 0;
        for (String w : words) {
            if (hay.contains(w)) {
                n++;
            }
        }
        return n;
    }
}
