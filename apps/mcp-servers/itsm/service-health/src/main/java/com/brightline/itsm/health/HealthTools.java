package com.brightline.itsm.health;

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
import com.brightline.itsm.common.ToolError;
import com.brightline.itsm.common.model.Health;
import com.brightline.itsm.common.store.HealthStore;

/** The service-health tool (HANDOVERS "Tool contracts", service-health). Always in memory. */
@Startup
@Singleton
public class HealthTools {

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
    HealthStore store;

    @Tool(name = "get_service_health", description = "Current health of Brightline's services: up, degraded or down, "
            + "since when, the error rate and, when known, the change that caused it. Give a service name (for "
            + "example parcel-tracking) or all.")
    public ToolResponse getServiceHealth(
            @ToolArg(description = "A service name, for example parcel-tracking, or all (default all)",
                    required = false) String service) {
        return Mcp.run(this::caller, who -> {
            String s = Args.optionalText(service, 64, "service");
            List<Health> rows = s == null || s.equalsIgnoreCase("all") ? store.all()
                    : List.of(store.get(s).orElseThrow(() -> ToolError.notFound("Service " + s)));
            Map<String, Object> out = new LinkedHashMap<>();
            out.put("services", rows.stream().map(h -> {
                Map<String, Object> m = new LinkedHashMap<>();
                m.put("name", h.name());
                m.put("status", h.status());
                m.put("since", h.since() == null ? null : h.since().truncatedTo(ChronoUnit.SECONDS).toString());
                m.put("error_rate", h.errorRate());
                m.put("cause_change", h.causeChange());
                return m;
            }).toList());
            return out;
        });
    }
}
