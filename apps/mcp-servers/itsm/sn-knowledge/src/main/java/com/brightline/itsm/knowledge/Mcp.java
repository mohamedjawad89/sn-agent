package com.brightline.itsm.knowledge;

import java.util.Map;
import java.util.function.Function;
import java.util.function.Supplier;

import io.quarkiverse.mcp.server.ToolResponse;

import com.brightline.itsm.common.Caller;
import com.brightline.itsm.common.ToolError;
import com.brightline.itsm.common.ToolJson;

/**
 * Runs a tool body for its caller: the caller is resolved first (secured mode refuses a call without a valid
 * gateway header with CALLER_MISSING), then the body's map becomes the JSON text result; a {@link ToolError}
 * becomes an isError result.
 */
final class Mcp {

    private Mcp() {
    }

    static ToolResponse run(Supplier<Caller> caller, Function<Caller, Map<String, ?>> body) {
        try {
            return ToolResponse.success(ToolJson.write(body.apply(caller.get())));
        } catch (ToolError e) {
            return ToolResponse.error(e.json());
        }
    }
}
