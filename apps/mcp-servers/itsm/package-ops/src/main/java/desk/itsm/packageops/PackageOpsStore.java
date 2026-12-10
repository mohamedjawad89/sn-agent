package desk.itsm.packageops;

import java.io.IOException;
import java.io.InputStream;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Clock;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.Set;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import desk.itsm.common.data.DataSet;
import desk.itsm.common.data.RelativeTime;

/**
 * The company's operations system in memory: per-service shipment impact, shipments, notice templates and the
 * customer notices sent. Read from {@code itsm-data/package-ops.json} (or {@code ITSM_DATA_DIR}); one JSON array,
 * each record with a stable {@code key} and a {@code kind}: service, shipment, template or notice. Relative times
 * resolve against the load instant. No record holds a customer name or address.
 */
public final class PackageOpsStore {

    public static final String FILE = "package-ops.json";

    /** Impact figures for one service's current tracking stall (zeros when there is none). */
    public record ServiceImpact(String service, Instant staleSince, int staleShipments, int customersAffected,
            int businessCustomers, int customersTotal) {
    }

    public record Shipment(String trackingNo, String service, String status, boolean stale, Instant lastScanAt,
            String depot, String customerSegment) {
    }

    public record Notice(String noticeId, String segment, String templateId, String incident, int recipients,
            Instant sentAt, String sentBy, String extraText) {
    }

    private static final ObjectMapper JSON = new ObjectMapper();

    private final Map<String, ServiceImpact> services = new LinkedHashMap<>();
    private final Map<String, Shipment> shipments = new LinkedHashMap<>();
    private final Map<String, String> templates = new LinkedHashMap<>();
    private final List<Notice> notices = new ArrayList<>();
    private final Instant anchor;
    /** The number of the next notice this server records: NTC0000101 on a fresh start. */
    private int nextNotice = 101;

    public PackageOpsStore(Optional<Path> dir, Clock clock) {
        this.anchor = clock.instant();
        JsonNode root = read(dir);
        Set<String> keys = new HashSet<>();
        for (JsonNode n : root) {
            String key = n.path("key").asText("");
            if (key.isBlank() || !keys.add(key)) {
                throw new IllegalStateException(FILE + ": missing or duplicate key " + key);
            }
            switch (n.path("kind").asText("")) {
                case "service" -> services.put(req(n, "service"), new ServiceImpact(req(n, "service"),
                        time(n, "stale_since"), n.path("stale_shipments").asInt(), n.path("customers_affected").asInt(),
                        n.path("business_customers").asInt(), n.path("customers_total").asInt()));
                case "shipment" -> shipments.put(req(n, "tracking_no"), new Shipment(req(n, "tracking_no"),
                        req(n, "service"), req(n, "status"), n.path("stale").asBoolean(), time(n, "last_scan_at"),
                        req(n, "depot"), req(n, "customer_segment")));
                case "template" -> templates.put(req(n, "template_id"), req(n, "text"));
                case "notice" -> notices.add(new Notice(req(n, "notice_id"), req(n, "segment"), req(n, "template_id"),
                        text(n, "incident"), n.path("recipients").asInt(), time(n, "sent_at"), req(n, "sent_by"),
                        text(n, "extra_text")));
                default -> throw new IllegalStateException(FILE + " record " + key + ": unknown kind");
            }
        }
    }

    private static JsonNode read(Optional<Path> dir) {
        try (InputStream in = dir.isPresent() ? Files.newInputStream(dir.get().resolve(FILE))
                : PackageOpsStore.class.getClassLoader().getResourceAsStream(DataSet.CLASSPATH_DIR + FILE)) {
            if (in == null) {
                throw new IllegalStateException("not on the classpath: " + DataSet.CLASSPATH_DIR + FILE);
            }
            JsonNode root = JSON.readTree(in);
            if (root == null || !root.isArray()) {
                throw new IllegalStateException(FILE + ": expected a JSON array");
            }
            return root;
        } catch (IOException e) {
            throw new IllegalStateException("cannot read data file " + FILE + ": " + e.getMessage(), e);
        }
    }

    public Instant anchor() {
        return anchor;
    }

    public Optional<ServiceImpact> impact(String service) {
        return Optional.ofNullable(services.get(service));
    }

    public Set<String> serviceNames() {
        return services.keySet();
    }

    public Optional<Shipment> shipment(String trackingNo) {
        return Optional.ofNullable(shipments.get(trackingNo));
    }

    /** Stale shipments of a service last scanned at or after {@code from}, the most recent scan first. */
    public List<Shipment> staleSince(String service, Instant from, int max) {
        return shipments.values().stream()
                .filter(s -> s.stale() && s.service().equals(service) && !s.lastScanAt().isBefore(from))
                .sorted(Comparator.comparing(Shipment::lastScanAt).reversed())
                .limit(max).toList();
    }

    /** Notices, newest first, optionally for one incident. */
    public synchronized List<Notice> notices(String incident, int limit) {
        return notices.stream()
                .filter(n -> incident == null || incident.equals(n.incident()))
                .sorted(Comparator.comparing(Notice::sentAt).reversed())
                .limit(limit).toList();
    }

    /** Records a notice (nothing is sent) and returns it with its new number. */
    public synchronized Notice record(String segment, String templateId, String incident, int recipients,
            Instant sentAt, String sentBy, String extraText) {
        Notice n = new Notice(String.format("NTC%07d", nextNotice++), segment, templateId, incident, recipients, sentAt,
                sentBy, extraText);
        notices.add(n);
        return n;
    }

    public Optional<String> template(String templateId) {
        return Optional.ofNullable(templates.get(templateId));
    }

    private static String req(JsonNode n, String field) {
        String v = text(n, field);
        if (v == null) {
            throw new IllegalStateException(FILE + " record " + n.path("key").asText() + ": missing " + field);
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
