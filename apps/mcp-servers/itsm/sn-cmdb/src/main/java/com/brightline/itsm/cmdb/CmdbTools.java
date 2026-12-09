package com.brightline.itsm.cmdb;

import java.util.ArrayDeque;
import java.util.ArrayList;
import java.util.Deque;
import java.util.HashSet;
import java.util.LinkedHashMap;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Locale;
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
import com.brightline.itsm.common.ToolError;
import com.brightline.itsm.common.model.Ci;
import com.brightline.itsm.common.model.Relation;
import com.brightline.itsm.common.store.CmdbStore;

/**
 * The sn-cmdb tools (HANDOVERS "Tool contracts", sn-cmdb). A relation's {@code parent} depends on its
 * {@code child}: downstream of X = rows with parent X (what X needs); upstream = rows with child X (what needs X).
 */
@Startup
@Singleton
public class CmdbTools {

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
    CmdbStore store;

    @Tool(name = "get_ci", description = "Read one service or configuration item from Brightline's service map by "
            + "name (for example parcel-tracking) or sys_id: class, operational status and owning team.")
    public ToolResponse getCi(
            @ToolArg(description = "CI name, for example parcel-tracking", required = false) String name,
            @ToolArg(name = "sys_id", description = "CI sys_id (32 hex characters)", required = false) String sysId) {
        return Mcp.run(this::caller, who -> {
            String n = Args.optionalText(name, 64, "name");
            String id = Args.optionalText(sysId, 32, "sys_id");
            if (n == null && id == null) {
                throw ToolError.invalid("give name or sys_id");
            }
            String key = n != null ? n : id;
            Ci ci = store.findCi(key).orElseThrow(() -> ToolError.notFound("CI " + key));
            Map<String, Object> m = new LinkedHashMap<>();
            m.put("sys_id", ci.sysId());
            m.put("name", ci.name());
            m.put("sys_class_name", ci.sysClassName());
            m.put("operational_status", ci.operationalStatus());
            m.put("owned_by", ci.ownedBy());
            return m;
        });
    }

    @Tool(name = "get_ci_relationships", description = "What a service depends on (downstream) and what depends on "
            + "it (upstream), from Brightline's service map. Use it to see what a change or an outage touches. "
            + "In each relation the parent depends on the child.")
    public ToolResponse getCiRelationships(
            @ToolArg(description = "CI name, for example parcel-tracking") String name,
            @ToolArg(description = "upstream, downstream or both (default both)", required = false) String direction,
            @ToolArg(description = "1 or 2 hops (default 1)", required = false) Integer depth) {
        return Mcp.run(this::caller, who -> {
            String n = Args.requiredText(name, 64, "name");
            String dir = Args.oneOf(direction, "both", "direction", "upstream", "downstream", "both");
            int hops = Args.range(depth, 1, 2, 1, "depth");
            Ci ci = store.findCi(n).orElseThrow(() -> ToolError.notFound("CI " + n));
            Set<Relation> rows = new LinkedHashSet<>();
            if (!dir.equals("upstream")) {
                rows.addAll(walk(ci.name(), hops, true));
            }
            if (!dir.equals("downstream")) {
                rows.addAll(walk(ci.name(), hops, false));
            }
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("ci", ci.name());
            out.put("relations", rows.stream().map(r -> {
                Map<String, Object> m = new LinkedHashMap<>();
                m.put("parent", r.parent());
                m.put("child", r.child());
                m.put("type", r.type());
                return m;
            }).toList());
            return out;
        });
    }

    /** Breadth-first, {@code hops} deep, with a visited set so a loop in the map cannot repeat. */
    private List<Relation> walk(String start, int hops, boolean downstream) {
        List<Relation> out = new ArrayList<>();
        Set<String> visited = new HashSet<>();
        visited.add(start.toLowerCase(Locale.ROOT));
        Deque<String> frontier = new ArrayDeque<>(List.of(start));
        for (int level = 0; level < hops && !frontier.isEmpty(); level++) {
            Deque<String> next = new ArrayDeque<>();
            for (String ci : frontier) {
                for (Relation r : downstream ? store.relationsWithParent(ci) : store.relationsWithChild(ci)) {
                    out.add(r);
                    String other = downstream ? r.child() : r.parent();
                    if (visited.add(other.toLowerCase(Locale.ROOT))) {
                        next.add(other);
                    }
                }
            }
            frontier = next;
        }
        return out;
    }
}
