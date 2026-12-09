package com.brightline.itsm.common;

import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;

/**
 * Tool results as JSON text. A result stays under {@link #MAX_BYTES}: list fields lose items from the end,
 * then the longest text field is cut, and {@code "truncated": true} is added.
 */
public final class ToolJson {

    public static final int MAX_BYTES = 16 * 1024;

    private static final ObjectMapper JSON = new ObjectMapper();

    private ToolJson() {
    }

    public static String write(Map<String, ?> result) {
        String s = raw(result);
        if (bytes(s) < MAX_BYTES) {
            return s;
        }
        Map<String, Object> cut = new LinkedHashMap<>(result);
        cut.put("truncated", true);
        for (Map.Entry<String, Object> e : cut.entrySet()) {
            if (e.getValue() instanceof List<?> list) {
                List<Object> items = new ArrayList<>(list);
                while (!items.isEmpty() && bytes(raw(cut)) >= MAX_BYTES) {
                    items.remove(items.size() - 1);
                    e.setValue(new ArrayList<>(items));
                }
            }
        }
        while (bytes(s = raw(cut)) >= MAX_BYTES) {
            Map.Entry<String, Object> longest = null;
            for (Map.Entry<String, Object> e : cut.entrySet()) {
                if (e.getValue() instanceof String v
                        && (longest == null || v.length() > ((String) longest.getValue()).length())) {
                    longest = e;
                }
            }
            if (longest == null || ((String) longest.getValue()).isEmpty()) {
                break;
            }
            String v = (String) longest.getValue();
            longest.setValue(v.substring(0, v.length() - Math.max(1, Math.min(v.length(), bytes(s) - MAX_BYTES + 64))));
        }
        return s;
    }

    private static String raw(Object o) {
        try {
            return JSON.writeValueAsString(o);
        } catch (JsonProcessingException e) {
            throw new IllegalStateException(e);
        }
    }

    private static int bytes(String s) {
        return s.getBytes(StandardCharsets.UTF_8).length;
    }
}
