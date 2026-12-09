package com.brightline.itsm.change;

import static io.restassured.RestAssured.given;

import java.util.ArrayList;
import java.util.List;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;

import io.quarkiverse.mcp.server.TextContent;
import io.quarkiverse.mcp.server.ToolResponse;
import io.restassured.response.Response;

/** Test helpers: read a ToolResponse, and speak MCP Streamable HTTP to /mcp the way a client does. */
final class McpWire {

    static final ObjectMapper JSON = new ObjectMapper();

    private McpWire() {
    }

    /** The JSON of a successful result (fails the test on an error result). */
    static JsonNode ok(ToolResponse r) {
        if (r.isError()) {
            throw new AssertionError("expected success, got error: " + text(r));
        }
        return parse(text(r));
    }

    /** The error code of an error result (fails the test on a success). */
    static String error(ToolResponse r) {
        if (!r.isError()) {
            throw new AssertionError("expected an error, got: " + text(r));
        }
        JsonNode e = parse(text(r));
        if (!e.hasNonNull("message")) {
            throw new AssertionError("error without message: " + e);
        }
        return e.path("code").asText();
    }

    static String text(ToolResponse r) {
        return ((TextContent) r.content().get(0)).text();
    }

    static JsonNode parse(String s) {
        try {
            return JSON.readTree(s);
        } catch (Exception e) {
            throw new AssertionError("not JSON: " + s, e);
        }
    }

    /** initialize + notifications/initialized; returns the session id. */
    static String initialize() {
        Response r = post(null, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{"
                + "\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},"
                + "\"clientInfo\":{\"name\":\"itsm-test\",\"version\":\"1\"}}}");
        String session = r.getHeader("Mcp-Session-Id");
        if (r.statusCode() != 200 || session == null) {
            throw new AssertionError("initialize failed: " + r.statusCode() + " " + r.asString());
        }
        post(session, "{\"jsonrpc\":\"2.0\",\"method\":\"notifications/initialized\"}");
        return session;
    }

    /** One JSON-RPC request; returns its result. */
    static JsonNode call(String session, int id, String method, String params) {
        Response r = post(session, "{\"jsonrpc\":\"2.0\",\"id\":" + id + ",\"method\":\"" + method + "\",\"params\":"
                + params + "}");
        JsonNode msg = parse(body(r));
        if (!msg.has("result")) {
            throw new AssertionError(method + " failed: " + msg);
        }
        return msg.get("result");
    }

    static List<String> toolNames(String session) {
        List<String> names = new ArrayList<>();
        call(session, 2, "tools/list", "{}").path("tools").forEach(t -> names.add(t.path("name").asText()));
        return names;
    }

    /** The x-parasol-caller header to send (as the gateway would), or null for none. */
    static String caller;

    private static Response post(String session, String body) {
        var spec = given().contentType("application/json").accept("application/json, text/event-stream").body(body);
        if (caller != null) {
            spec = spec.header("x-parasol-caller", caller);
        }
        if (session != null) {
            spec = spec.header("Mcp-Session-Id", session);
        }
        return spec.when().post("/mcp");
    }

    /** A JSON body, or the data line of a one-message SSE body. */
    private static String body(Response r) {
        String s = r.asString().trim();
        if (s.startsWith("{")) {
            return s;
        }
        for (String line : s.split("\\R")) {
            if (line.startsWith("data:")) {
                return line.substring(5).trim();
            }
        }
        throw new AssertionError("unexpected response: " + r.statusCode() + " " + s);
    }
}
