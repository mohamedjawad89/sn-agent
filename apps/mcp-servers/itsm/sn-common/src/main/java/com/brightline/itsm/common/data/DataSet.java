package com.brightline.itsm.common.data;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.charset.StandardCharsets;
import java.time.Instant;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import java.util.function.Function;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import com.brightline.itsm.common.model.Approval;
import com.brightline.itsm.common.model.Article;
import com.brightline.itsm.common.model.Change;
import com.brightline.itsm.common.model.Ci;
import com.brightline.itsm.common.model.Health;
import com.brightline.itsm.common.model.Incident;
import com.brightline.itsm.common.model.Note;
import com.brightline.itsm.common.model.Relation;

/**
 * The synthetic desk, read from {@code itsm-data/<file>.json} on the classpath or from a directory
 * ({@code ITSM_DATA_DIR}). Each file is a JSON array of records with snake_case fields and a stable
 * {@code key}. Relative times are resolved against {@link #anchor()}; every record's {@code sys_id} is
 * derived from its key, so it is the same on every load. A server loads only the files it needs.
 */
public final class DataSet {

    public static final String INCIDENTS = "incidents.json";
    public static final String CHANGES = "changes.json";
    public static final String ARTICLES = "articles.json";
    public static final String SERVICES = "services.json";
    public static final String RELATIONS = "relations.json";
    public static final String HEALTH = "health.json";

    /** Classpath folder of the packaged data set. */
    public static final String CLASSPATH_DIR = "itsm-data/";

    private static final ObjectMapper JSON = new ObjectMapper();

    private final Instant anchor;
    private final Map<String, JsonNode> files;

    private DataSet(Instant anchor, Map<String, JsonNode> files) {
        this.anchor = anchor;
        this.files = files;
    }

    /**
     * Loads the named files.
     *
     * @param dir    a directory to read instead of the packaged set, or empty
     * @param anchor the instant relative times count from
     */
    public static DataSet load(Optional<Path> dir, Instant anchor, String... names) {
        Map<String, JsonNode> loaded = new LinkedHashMap<>();
        for (String name : names) {
            try (InputStream in = open(dir, name)) {
                JsonNode root = JSON.readTree(in);
                if (root == null || !root.isArray()) {
                    throw new IllegalStateException(name + ": expected a JSON array");
                }
                loaded.put(name, root);
            } catch (IOException e) {
                throw new IllegalStateException("cannot read data file " + name + ": " + e.getMessage(), e);
            }
        }
        return new DataSet(anchor, loaded);
    }

    private static InputStream open(Optional<Path> dir, String name) throws IOException {
        if (dir.isPresent()) {
            return Files.newInputStream(dir.get().resolve(name));
        }
        InputStream in = Thread.currentThread().getContextClassLoader().getResourceAsStream(CLASSPATH_DIR + name);
        if (in == null) {
            in = DataSet.class.getClassLoader().getResourceAsStream(CLASSPATH_DIR + name);
        }
        if (in == null) {
            throw new IOException("not on the classpath: " + CLASSPATH_DIR + name);
        }
        return in;
    }

    public Instant anchor() {
        return anchor;
    }

    /** A stable 32-hex sys_id from a key (ServiceNow's sys_id shape). */
    public static String sysId(String key) {
        UUID u = UUID.nameUUIDFromBytes(("itsm:" + key).getBytes(StandardCharsets.UTF_8));
        return HexFormat.of().formatHex(java.nio.ByteBuffer.allocate(16)
                .putLong(u.getMostSignificantBits()).putLong(u.getLeastSignificantBits()).array());
    }

    public List<Incident> incidents() {
        return records(INCIDENTS, n -> new Incident(key(n), req(n, "number"), sysId(key(n)),
                req(n, "short_description"), text(n, "description"), n.path("priority").asInt(),
                req(n, "state"), req(n, "cmdb_ci"), time(n, "opened_at"), text(n, "related_change"),
                text(n, "close_code"), text(n, "close_notes"), notes(n)));
    }

    public List<Change> changes() {
        return records(CHANGES, n -> {
            List<Approval> approvals = new ArrayList<>();
            n.path("approvals").forEach(a -> approvals.add(new Approval(a.path("approver").asText(),
                    a.path("state").asText())));
            return new Change(key(n), req(n, "number"), sysId(key(n)), req(n, "short_description"),
                    text(n, "description"), req(n, "type"), req(n, "state"), req(n, "approval"), req(n, "cmdb_ci"),
                    time(n, "start_date"), time(n, "end_date"), time(n, "requested_at"),
                    text(n, "related_incident"), text(n, "rollback_of"), approvals, notes(n));
        });
    }

    public List<Article> articles() {
        return records(ARTICLES, n -> new Article(key(n), req(n, "number"), sysId(key(n)),
                req(n, "short_description"), req(n, "text"), req(n, "kb_category"), req(n, "workflow_state")));
    }

    public List<Ci> services() {
        return records(SERVICES, n -> new Ci(key(n), sysId(key(n)), req(n, "name"), req(n, "sys_class_name"),
                req(n, "operational_status"), req(n, "owned_by")));
    }

    public List<Relation> relations() {
        return records(RELATIONS, n -> new Relation(key(n), req(n, "parent"), req(n, "child"), req(n, "type")));
    }

    public List<Health> health() {
        return records(HEALTH, n -> new Health(key(n), req(n, "name"), req(n, "status"), time(n, "since"),
                n.path("error_rate").asDouble(), text(n, "cause_change")));
    }

    /** The raw record of a file by its stable key (tests, the R4 seed). */
    public Optional<JsonNode> byKey(String file, String key) {
        for (JsonNode n : file(file)) {
            if (key.equals(n.path("key").asText())) {
                return Optional.of(n);
            }
        }
        return Optional.empty();
    }

    private JsonNode file(String name) {
        JsonNode n = files.get(name);
        if (n == null) {
            throw new IllegalStateException(name + " was not loaded");
        }
        return n;
    }

    private <T> List<T> records(String file, Function<JsonNode, T> map) {
        List<T> out = new ArrayList<>();
        java.util.Set<String> keys = new java.util.HashSet<>();
        for (JsonNode n : file(file)) {
            String k = key(n);
            if (!keys.add(k)) {
                throw new IllegalStateException(file + ": duplicate key " + k);
            }
            try {
                out.add(map.apply(n));
            } catch (RuntimeException e) {
                throw new IllegalStateException(file + " record " + k + ": " + e.getMessage(), e);
            }
        }
        return out;
    }

    private List<Note> notes(JsonNode n) {
        List<Note> out = new ArrayList<>();
        n.path("work_notes").forEach(w -> out.add(new Note(RelativeTime.resolve(w.path("at").asText(null), anchor),
                w.path("text").asText())));
        return out;
    }

    private static String key(JsonNode n) {
        String k = n.path("key").asText(null);
        if (k == null || k.isBlank()) {
            throw new IllegalStateException("record without a key: " + n);
        }
        return k;
    }

    private static String req(JsonNode n, String field) {
        String v = text(n, field);
        if (v == null) {
            throw new IllegalStateException("missing " + field);
        }
        return v;
    }

    private static String text(JsonNode n, String field) {
        JsonNode v = n.get(field);
        return v == null || v.isNull() || v.asText().isEmpty() ? null : v.asText();
    }

    private Instant time(JsonNode n, String field) {
        return RelativeTime.resolve(text(n, field), anchor);
    }
}
