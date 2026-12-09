package com.brightline.itsm.common;

import java.util.function.Supplier;

import org.eclipse.microprofile.config.inject.ConfigProperty;

import jakarta.inject.Singleton;

/**
 * {@code ITSM_MODE}: {@code free} ignores the caller header (the caller is always {@link Caller#FREE});
 * {@code secured} refuses every tool call whose header is missing or invalid with {@code CALLER_MISSING}. Only the
 * gateway can reach the secured pods (NetworkPolicy); this is the second line of defence.
 */
@Singleton
public class CallerPolicy {

    public static final String FREE = "free";
    public static final String SECURED = "secured";

    final String mode;

    public CallerPolicy(@ConfigProperty(name = "itsm.mode", defaultValue = FREE) String mode) {
        if (!FREE.equals(mode) && !SECURED.equals(mode)) {
            throw new IllegalStateException("ITSM_MODE must be free or secured, not: " + mode);
        }
        this.mode = mode;
    }

    public boolean secured() {
        return SECURED.equals(mode);
    }

    /** The caller of this tool call; {@code header} is read only in secured mode. */
    public Caller resolve(Supplier<String> header) {
        if (!secured()) {
            return Caller.FREE;
        }
        return Caller.parse(header.get()).orElseThrow(() -> new ToolError(ToolError.CALLER_MISSING,
                "This tool server only answers calls through the MCP gateway, which names the caller."));
    }
}
