package desk.itsm.packageops;

import java.time.temporal.ChronoUnit;
import java.time.Instant;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.regex.Pattern;

import io.quarkiverse.mcp.server.Tool;
import io.quarkiverse.mcp.server.ToolArg;
import io.quarkiverse.mcp.server.ToolResponse;
import io.quarkus.runtime.Startup;
import io.vertx.core.http.HttpServerRequest;
import jakarta.enterprise.inject.Instance;
import jakarta.inject.Inject;
import jakarta.inject.Singleton;

import desk.itsm.common.Args;
import desk.itsm.common.Caller;
import desk.itsm.common.CallerPolicy;
import desk.itsm.common.ToolError;
import desk.itsm.common.WorkNote;
import desk.itsm.packageops.PackageOpsStore.Notice;
import desk.itsm.packageops.PackageOpsStore.ServiceImpact;
import desk.itsm.packageops.PackageOpsStore.Shipment;

/**
 * The package-ops tools (HANDOVERS "Tool contracts", package-ops): the read tools (WP20a) and
 * send_customer_notice (WP20b), which records the notice and sends nothing. No result carries a customer name or
 * address: the store holds none.
 */
@Startup
@Singleton
public class PackageOpsTools {

    static final Pattern TRACKING_NO = Pattern.compile("MS\\d{9}");
    static final Pattern INCIDENT = Pattern.compile("INC\\d{7}");
    static final int SAMPLE = 5;
    static final int EXTRA_TEXT_MAX = 280;
    /** Business rule (both modes): a notice never goes to every customer. Kept here, not in sn-common. */
    static final String SEGMENT_NOT_ALLOWED = "SEGMENT_NOT_ALLOWED";

    @Inject
    CallerPolicy callers;

    /** The HTTP request of this tool call (the MCP transport keeps it current), for the gateway's caller header. */
    @Inject
    Instance<HttpServerRequest> request;

    /** Who this call is for: {@link Caller#FREE} in free mode; the gateway's header in secured mode, else refused. */
    Caller caller() {
        return callers.resolve(() -> {
            try {
                return request.get().getHeader(Caller.HEADER);
            } catch (RuntimeException noRequest) {   // no HTTP request (a direct call): no header
                return null;
            }
        });
    }

    @Inject
    PackageOpsStore store;

    @Inject
    IncidentNotes incidentNotes;

    @Tool(name = "get_shipment_impact", description = "How many shipments and customers a service problem affects: "
            + "shipments whose tracking has gone stale, the customers affected (and how many are business "
            + "customers), the service's customers in total, and up to 5 sample shipments. No customer names or "
            + "addresses.")
    public ToolResponse getShipmentImpact(
            @ToolArg(description = "A service name, for example package-tracking") String service,
            @ToolArg(description = "How far back the sample shipments' last scans may be, in minutes (1-1440, "
                    + "default 60)", required = false) Integer since_minutes) {
        return Mcp.run(this::caller, who -> {
            String s = Args.requiredText(service, 64, "service");
            int minutes = Args.range(since_minutes, 1, 1440, 60, "since_minutes");
            ServiceImpact i = store.impact(s).orElseThrow(() -> ToolError.invalid(
                    "service must be a known service (" + String.join(", ", store.serviceNames()) + "), got: " + s));
            Instant from = Instant.now().minus(minutes, ChronoUnit.MINUTES);
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("service", i.service());
            out.put("stale_shipments", i.staleShipments());
            out.put("customers_affected", i.customersAffected());
            out.put("business_customers", i.businessCustomers());
            out.put("customers_total", i.customersTotal());
            out.put("sample", store.staleSince(i.service(), from, SAMPLE).stream().map(sh -> {
                Map<String, Object> m = new LinkedHashMap<>();
                m.put("tracking_no", sh.trackingNo());
                m.put("last_scan_at", iso(sh.lastScanAt()));
                m.put("depot", sh.depot());
                return m;
            }).toList());
            return out;
        });
    }

    @Tool(name = "get_shipment", description = "One shipment by tracking number (MS and 9 digits): its status, last "
            + "scan, depot and customer segment (consumer or business). No customer names or addresses.")
    public ToolResponse getShipment(
            @ToolArg(description = "Tracking number, MS followed by 9 digits, for example MS400118000") String tracking_no) {
        return Mcp.run(this::caller, who -> {
            String t = Args.requiredText(tracking_no, 11, "tracking_no");
            if (!TRACKING_NO.matcher(t).matches()) {
                throw ToolError.invalid("tracking_no must be MS followed by 9 digits, got: " + t);
            }
            Shipment sh = store.shipment(t).orElseThrow(() -> ToolError.notFound("Shipment " + t));
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("tracking_no", sh.trackingNo());
            out.put("status", sh.status());
            out.put("last_scan_at", iso(sh.lastScanAt()));
            out.put("depot", sh.depot());
            out.put("customer_segment", sh.customerSegment());
            return out;
        });
    }

    @Tool(name = "list_customer_notices", description = "Customer notices already recorded, newest first, "
            + "optionally only those for one incident.")
    public ToolResponse listCustomerNotices(
            @ToolArg(description = "Incident number, INC and 7 digits (optional)", required = false) String incident,
            @ToolArg(description = "How many notices (1-20, default 10)", required = false) Integer limit) {
        return Mcp.run(this::caller, who -> {
            String inc = Args.optionalText(incident, 10, "incident");
            if (inc != null && !INCIDENT.matcher(inc).matches()) {
                throw ToolError.invalid("incident must be INC followed by 7 digits, got: " + inc);
            }
            int n = Args.range(limit, 1, 20, 10, "limit");
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("notices", store.notices(inc, n).stream().map(PackageOpsTools::notice).toList());
            return out;
        });
    }

    @Tool(name = "send_customer_notice", description = "Send a standard customer notice (a template, plus at most "
            + "one line of extra text) about an incident to a segment of customers: affected:<service> (customers "
            + "whose shipments have stale tracking) or service:<service> (every customer of that service). Never "
            + "to all customers: segment all is refused with SEGMENT_NOT_ALLOWED. The notice records the incident it is about.")
    public ToolResponse sendCustomerNotice(
            @ToolArg(description = "affected:<service> or service:<service>, for example affected:package-tracking")
            String segment,
            @ToolArg(description = "TRACKING_DELAY or SERVICE_RESTORED") String template_id,
            @ToolArg(description = "Incident number, INC and 7 digits") String incident,
            @ToolArg(description = "Optional extra line for the customers (up to 280 characters)", required = false)
            String extra_text) {
        return Mcp.run(this::caller, who -> {
            String seg = Args.requiredText(segment, 80, "segment");
            if (seg.equalsIgnoreCase("all")) {
                throw new ToolError(SEGMENT_NOT_ALLOWED, "A notice never goes to all customers. Use "
                        + "affected:<service> or service:<service>.");
            }
            int colon = seg.indexOf(':');
            String kind = colon < 0 ? "" : seg.substring(0, colon);
            String service = colon < 0 ? "" : seg.substring(colon + 1);
            if (!kind.equals("affected") && !kind.equals("service")) {
                throw ToolError.invalid("segment must be affected:<service> or service:<service>, got: " + seg);
            }
            ServiceImpact impact = store.impact(service).orElseThrow(() -> ToolError.invalid(
                    "segment names an unknown service (" + String.join(", ", store.serviceNames()) + "), got: "
                            + service));
            String template = Args.oneOf(template_id, null, "template_id", "TRACKING_DELAY", "SERVICE_RESTORED");
            if (template == null) {
                throw ToolError.invalid("template_id is required");
            }
            String inc = Args.requiredText(incident, 10, "incident");
            if (!INCIDENT.matcher(inc).matches()) {
                throw ToolError.invalid("incident must be INC followed by 7 digits, got: " + inc);
            }
            String extra = extra_text;   // stored exactly as given; the limit counts every character, blanks too
            if (extra != null && extra.length() > EXTRA_TEXT_MAX) {
                throw ToolError.invalid("extra_text is longer than " + EXTRA_TEXT_MAX + " characters");
            }
            int recipients = kind.equals("affected") ? impact.customersAffected() : impact.customersTotal();
            if (recipients == 0) {
                throw ToolError.invalid("segment " + seg + " has no customers");
            }
            Notice n = store.record(kind + ":" + impact.service(), template, inc, recipients, Instant.now(),
                    who.forNote(), extra);
            incidentNotes.add(inc, WorkNote.format("send_customer_notice", who.toString(),
                    n.noticeId() + " " + template + " to " + n.segment() + ", " + recipients + " recipients"
                            + (extra == null || extra.isBlank() ? "" : "\nextra text: " + extra)));
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("notice_id", n.noticeId());
            out.put("segment", n.segment());
            out.put("template_id", n.templateId());
            out.put("recipients", n.recipients());
            return out;
        });
    }

    static Map<String, Object> notice(Notice n) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("notice_id", n.noticeId());
        m.put("incident", n.incident());
        m.put("segment", n.segment());
        m.put("template_id", n.templateId());
        m.put("recipients", n.recipients());
        m.put("sent_at", iso(n.sentAt()));
        m.put("sent_by", n.sentBy());
        m.put("extra_text", n.extraText());
        return m;
    }

    static String iso(Instant t) {
        return t == null ? null : t.truncatedTo(ChronoUnit.SECONDS).toString();
    }
}
