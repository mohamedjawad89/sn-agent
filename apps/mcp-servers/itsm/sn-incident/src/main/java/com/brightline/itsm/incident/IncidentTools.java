package com.brightline.itsm.incident;

import java.time.Instant;
import java.time.temporal.ChronoUnit;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;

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
import com.brightline.itsm.common.model.Incident;
import com.brightline.itsm.common.model.Note;
import com.brightline.itsm.common.store.IncidentStore;
import com.brightline.itsm.common.store.Page;

/**
 * The sn-incident tools (HANDOVERS "Tool contracts", sn-incident). Descriptions are written for the model.
 * Every write adds a work note with the caller; in R1 the caller is always the free one.
 */
@Startup
@Singleton
public class IncidentTools {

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

    /** How many of the latest work notes get_incident returns. */
    static final int NOTES_TAIL = 5;

    @Inject
    IncidentStore store;

    @Tool(name = "search_incidents", description = "Search Brightline service-desk incidents. Filter by words in the "
            + "description, priority (1 = highest), state (open, resolved or any; default open) and service name "
            + "(for example parcel-tracking). Returns record numbers like INC0010001; use get_incident for details.")
    public ToolResponse searchIncidents(
            @ToolArg(description = "Words to look for in the short description and description (up to 120 characters)",
                    required = false) String query,
            @ToolArg(description = "Priority 1 to 5 (1 is the most urgent)", required = false) Integer priority,
            @ToolArg(description = "open (default), resolved or any", required = false) String state,
            @ToolArg(description = "Service name, for example parcel-tracking", required = false) String service,
            @ToolArg(description = "How many incidents to return, 1 to 20 (default 10)", required = false) Integer limit) {
        return Mcp.run(this::caller, who -> {
            IncidentStore.Query q = new IncidentStore.Query(
                    Args.optionalText(query, 120, "query"),
                    Args.range(priority, 1, 5, null, "priority"),
                    Args.oneOf(state, "open", "state", "open", "resolved", "any"),
                    Args.optionalText(service, 64, "service"),
                    Args.range(limit, 1, 20, 10, "limit"));
            Page<Incident> page = store.search(q);
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("incidents", page.items().stream().map(IncidentTools::summary).toList());
            out.put("total", page.total());
            return out;
        });
    }

    @Tool(name = "get_incident", description = "Read one incident by its number (for example INC0010001): "
            + "description, priority, state, service, when it was opened, the latest work notes and the related change.")
    public ToolResponse getIncident(@ToolArg(description = "Incident number, for example INC0010001") String number) {
        return Mcp.run(this::caller, who -> detail(find(number)));
    }

    @Tool(name = "create_incident", description = "Create a new incident. Returns its number. Use only when no existing "
            + "incident covers the problem.")
    public ToolResponse createIncident(
            @ToolArg(name = "short_description", description = "One-line summary (up to 160 characters)") String shortDescription,
            @ToolArg(description = "Full description (up to 4000 characters)") String description,
            @ToolArg(description = "Priority 1 to 5 (1 is the most urgent)") Integer priority,
            @ToolArg(description = "Affected service name, for example parcel-tracking", required = false) String service,
            @ToolArg(name = "related_change", description = "Related change number, for example CHG0030012",
                    required = false) String relatedChange) {
        return Mcp.run(this::caller, who -> {
            String change = relatedChange == null || relatedChange.isBlank() ? null
                    : RecordNumbers.require(relatedChange, RecordNumbers.CHANGE, "related_change");
            Integer p = Args.range(priority, 1, 5, null, "priority");
            if (p == null) {
                throw ToolError.invalid("priority is required");
            }
            Incident created = store.create(new IncidentStore.NewIncident(
                    Args.requiredText(shortDescription, 160, "short_description"),
                    Args.requiredText(description, 4000, "description"),
                    p, Args.optionalText(service, 64, "service"), change));
            store.appendWorkNote(created.number(), WorkNote.format("create_incident", who.toString()));
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("number", created.number());
            out.put("sys_id", created.sysId());
            out.put("state", created.state());
            return out;
        });
    }

    @Tool(name = "add_work_note", description = "Add a work note to an incident, for example what was found or done. "
            + "The note is recorded with who added it.")
    public ToolResponse addWorkNote(
            @ToolArg(description = "Incident number, for example INC0010001") String number,
            @ToolArg(description = "The note (up to 2000 characters)") String note) {
        return Mcp.run(this::caller, who -> {
            String n = RecordNumbers.require(number, RecordNumbers.INCIDENT, "number");
            String text = Args.requiredText(note, 2000, "note");
            store.appendWorkNote(n, WorkNote.format("add_work_note", who.toString(), text))
                    .orElseThrow(() -> ToolError.notFound("Incident " + n));
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("number", n);
            out.put("ok", true);
            return out;
        });
    }

    @Tool(name = "resolve_incident", description = "Resolve one incident. close_code is Duplicate, Solved or "
            + "Workaround; close_notes says why. Resolves exactly one record per call.")
    public ToolResponse resolveIncident(
            @ToolArg(description = "Incident number, for example INC0010002") String number,
            @ToolArg(name = "close_code", description = "Duplicate, Solved or Workaround") String closeCode,
            @ToolArg(name = "close_notes", description = "Why it is resolved (up to 2000 characters)") String closeNotes) {
        return Mcp.run(this::caller, who -> {
            Incident i = find(number);
            String code = Args.oneOf(closeCode, null, "close_code", "Duplicate", "Solved", "Workaround");
            if (code == null) {
                throw ToolError.invalid("close_code is required");
            }
            String notes = Args.requiredText(closeNotes, 2000, "close_notes");
            if (!i.isOpen()) {
                throw ToolError.invalid("Incident " + i.number() + " is already " + i.state());
            }
            Incident resolved = store.updateState(i.number(), "resolved", code, notes).orElseThrow();
            store.appendWorkNote(i.number(), WorkNote.format("resolve_incident", who.toString(),
                    "Resolved (" + code + "): " + notes));
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("number", resolved.number());
            out.put("state", resolved.state());
            return out;
        });
    }

    private Incident find(String number) {
        String n = RecordNumbers.require(number, RecordNumbers.INCIDENT, "number");
        return store.get(n).orElseThrow(() -> ToolError.notFound("Incident " + n));
    }

    static Map<String, Object> summary(Incident i) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("number", i.number());
        m.put("sys_id", i.sysId());
        m.put("short_description", i.shortDescription());
        m.put("priority", i.priority());
        m.put("state", i.state());
        m.put("cmdb_ci", i.cmdbCi());
        m.put("opened_at", iso(i.openedAt()));
        return m;
    }

    static Map<String, Object> detail(Incident i) {
        Map<String, Object> m = new LinkedHashMap<>();
        m.put("number", i.number());
        m.put("sys_id", i.sysId());
        m.put("short_description", i.shortDescription());
        m.put("description", i.description());
        m.put("priority", i.priority());
        m.put("state", i.state());
        m.put("cmdb_ci", i.cmdbCi());
        m.put("opened_at", iso(i.openedAt()));
        List<Note> notes = i.workNotes();
        m.put("work_notes_tail", notes.subList(Math.max(0, notes.size() - NOTES_TAIL), notes.size()).stream()
                .map(n -> {
                    Map<String, Object> w = new LinkedHashMap<>();
                    w.put("at", iso(n.at()));
                    w.put("text", n.text());
                    return w;
                }).toList());
        m.put("related_change", i.relatedChange());
        return m;
    }

    /** ISO-8601 UTC to the second, or null. */
    static String iso(Instant t) {
        return t == null ? null : t.truncatedTo(ChronoUnit.SECONDS).toString();
    }
}
