package org.parasol.itsm.knowledge;

import java.util.Map;
import java.util.function.Supplier;

import io.quarkiverse.mcp.server.ToolResponse;

import org.parasol.itsm.common.ToolError;
import org.parasol.itsm.common.ToolJson;

/** Runs a tool body: its map becomes the JSON text result; a {@link ToolError} becomes an isError result. */
final class Mcp {

    private Mcp() {
    }

    static ToolResponse run(Supplier<Map<String, ?>> body) {
        try {
            return ToolResponse.success(ToolJson.write(body.get()));
        } catch (ToolError e) {
            return ToolResponse.error(e.json());
        }
    }
}
