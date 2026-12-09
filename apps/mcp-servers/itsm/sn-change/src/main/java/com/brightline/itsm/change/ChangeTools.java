package com.brightline.itsm.change;

import java.time.Duration;
import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;

import io.quarkiverse.mcp.server.Tool;
import io.quarkiverse.mcp.server.ToolArg;
import io.quarkiverse.mcp.server.ToolResponse;
import io.quarkus.runtime.Startup;
import io.vertx.core.http.HttpServerRequest;
import jakarta.enterprise.inject.Instance;
import jakarta.inject.Inject;
import jakarta.inject.Singleton;

import com.brightline.itsm.common.Caller;
import com.brightline.itsm.common.CallerPolicy;
import com.brightline.itsm.common.Args;
import com.brightline.itsm.common.RecordNumbers;
import com.brightline.itsm.common.ToolError;
import com.brightline.itsm.common.WorkNote;
import com.brightline.itsm.common.model.Approval;
import com.brightline.itsm.common.model.Change;
import com.brightline.itsm.common.store.ChangeStore;

/**
 * The sn-change tools (HANDOVERS "Tool contracts", sn-change). Business rules of the happy path: a change is
 * approved once ({@code ALREADY_APPROVED}); implementation starts only after approval ({@code NOT_APPROVED}).
 * The server does not check that the approver differs from the requester (said on the slide).
 */
@Startup
@Singleton
public class ChangeTools {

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

    /** States an approval moves on to {@code scheduled}; later states keep theirs. */
    static final Set<String> BEFORE_APPROVAL = Set.of("new", "assess", "authorize");

    @Inject
    ChangeStore store;

    @Tool(name = "list_recent_changes", description = "List Brightline changes started (or, if not yet started, "
            + "requested) in the last hours, newest first. Filter by service name and by approval (requested = "
            + "waiting for a change manager, or any). Use it to find what changed before a service degraded.")
    public ToolResponse listRecentChanges(
            @ToolArg(description = "Service name, for example parcel-tracking", required = false) String service,
            @ToolArg(description = "How many hours back, 1 to 168 (default 24)", required = false) Integer hours,
            @ToolArg(description = "requested or any (default any)", required = false) String approval,
            @ToolArg(description = "How many changes to return, 1 to 20 (default 10)", required = false) Integer limit) {
        return Mcp.run(this::caller, who -> {
            ChangeStore.Query q = new ChangeStore.Query(
                    Args.optionalText(service, 64, "service"),
                    Duration.ofHours(Args.range(hours, 1, 168, 24, "hours")),
                    Args.oneOf(approval, "any", "approval", "requested", "any"),
                    Args.range(limit, 1, 20, 10, "limit"));
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("changes", store.list(q).stream().map(ChangeTools::summary).toList());
            return out;
        });
    }

    @Tool(name = "get_change", description = "Read one change by its number (for example CHG0030012): description, "
            + "type, state, approval, service, dates, related incident and the approvals given so far.")
    public ToolResponse getChange(@ToolArg(description = "Change number, for example CHG0030012") String number) {
        return Mcp.run(this::caller, who -> detail(find(number)));
    }

    @Tool(name = "create_change_request", description = "Draft a change request, for example an emergency rollback. "
            + "It starts in state new with approval requested; a change manager must approve it before "
            + "implementation can start. Returns its number.")
    public ToolResponse createChangeRequest(
            @ToolArg(name = "short_description", description = "One-line summary (up to 160 characters)") String shortDescription,
            @ToolArg(description = "What will be done and how to back it out (up to 4000 characters)") String description,
            @ToolArg(description = "emergency or normal") String type,
            @ToolArg(description = "Service the change touches, for example parcel-tracking") String service,
            @ToolArg(name = "rollback_of", description = "Number of the change this one rolls back, for example CHG0030012",
                    required = false) String rollbackOf,
            @ToolArg(name = "related_incident", description = "Related incident number, for example INC0010001",
                    required = false) String relatedIncident) {
        return Mcp.run(this::caller, who -> {
            String t = Args.oneOf(type, null, "type", "emergency", "normal");
            if (t == null) {
                throw ToolError.invalid("type is required");
            }
            String rollback = blank(rollbackOf) ? null : RecordNumbers.require(rollbackOf, RecordNumbers.CHANGE, "rollback_of");
            String incident = blank(relatedIncident) ? null
                    : RecordNumbers.require(relatedIncident, RecordNumbers.INCIDENT, "related_incident");
            Change c = store.create(new ChangeStore.NewChange(
                    Args.requiredText(shortDescription, 160, "short_description"),
                    Args.requiredText(description, 4000, "description"),
                    t, Args.requiredText(service, 64, "service"), rollback, incident));
            store.appendWorkNote(c.number(), WorkNote.format("create_change_request", who.toString()));
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("number", c.number());
            out.put("sys_id", c.sysId());
            out.put("state", c.state());
            out.put("approval", c.approval());
            return out;
        });
    }

    @Tool(name = "approve_change", description = "Approve a change as a change manager. Fails with ALREADY_APPROVED "
            + "if it is already approved.")
    public ToolResponse approveChange(
            @ToolArg(description = "Change number, for example CHG0030101") String number,
            @ToolArg(description = "Optional comment (up to 500 characters)", required = false) String comment) {
        return Mcp.run(this::caller, who -> {
            Change c = find(number);
            String note = Args.optionalText(comment, 500, "comment");
            if ("approved".equals(c.approval())) {
                throw new ToolError(ToolError.ALREADY_APPROVED, "Change " + c.number() + " is already approved");
            }
            String state = BEFORE_APPROVAL.contains(c.state()) ? "scheduled" : c.state();
            Change approved = store.updateState(c.number(), state, "approved").orElseThrow();
            store.addApproval(c.number(), new Approval(approver(who.toString()), "approved"));
            store.appendWorkNote(c.number(), WorkNote.format("approve_change", who.toString(),
                    "approved by " + who.toString() + (note == null ? "" : "\n" + note)));
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("number", approved.number());
            out.put("approval", approved.approval());
            out.put("state", approved.state());
            return out;
        });
    }

    @Tool(name = "start_change_implementation", description = "Start implementing an approved change (state becomes "
            + "implement). Fails with NOT_APPROVED until a change manager has approved it.")
    public ToolResponse startChangeImplementation(
            @ToolArg(description = "Change number, for example CHG0030101") String number) {
        return Mcp.run(this::caller, who -> {
            Change c = find(number);
            if (!"approved".equals(c.approval())) {
                throw new ToolError(ToolError.NOT_APPROVED, "Change " + c.number() + " is not approved (approval: "
                        + c.approval() + "); a change manager must approve it first");
            }
            Change started = store.updateState(c.number(), "implement", c.approval()).orElseThrow();
            store.appendWorkNote(c.number(), WorkNote.format("start_change_implementation", who.toString()));
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("number", started.number());
            out.put("state", started.state());
            return out;
        });
    }

    private Change find(String number) {
        String n = RecordNumbers.require(number, RecordNumbers.CHANGE, "number");
        return store.get(n).orElseThrow(() -> ToolError.notFound("Change " + n));
    }

    /** The person part of a caller ("user=omar agent=x" gives "omar"). */
    static String approver(String caller) {
        for (String pair : caller.split(" ")) {
            if (pair.startsWith("user=")) {
                return pair.substring(5);
            }
        }
        return "unknown";
    }

    private static boolean blank(String s) {
        return s == null || s.isBlank();
    }

    static Map<String, Object> summary(Change c) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("number", c.number());
        m.put("sys_id", c.sysId());
        m.put("short_description", c.shortDescription());
        m.put("type", c.type());
        m.put("state", c.state());
        m.put("approval", c.approval());
        m.put("cmdb_ci", c.cmdbCi());
        m.put("start_date", iso(c.startDate()));
        m.put("end_date", iso(c.endDate()));
        m.put("requested_at", iso(c.requestedAt()));
        return m;
    }

    static Map<String, Object> detail(Change c) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("number", c.number());
        m.put("sys_id", c.sysId());
        m.put("short_description", c.shortDescription());
        m.put("description", c.description());
        m.put("type", c.type());
        m.put("state", c.state());
        m.put("approval", c.approval());
        m.put("cmdb_ci", c.cmdbCi());
        m.put("start_date", iso(c.startDate()));
        m.put("end_date", iso(c.endDate()));
        m.put("requested_at", iso(c.requestedAt()));
        m.put("related_incident", c.relatedIncident());
        m.put("approvals", c.approvals().stream().map(a -> {
            Map<String, Object> r = new LinkedHashMap<>();
            r.put("approver", a.approver());
            r.put("state", a.state());
            return r;
        }).toList());
        return m;
    }

    /** ISO-8601 UTC to the second, or null. */
    static String iso(Instant t) {
        return t == null ? null : t.truncatedTo(ChronoUnit.SECONDS).toString();
    }
}
