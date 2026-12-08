package org.parasol.ai;

import java.io.IOException;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.LocalDate;
import java.util.ArrayList;
import java.util.HexFormat;
import java.util.List;
import java.util.Optional;
import java.util.LinkedHashSet;
import java.util.Set;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import org.eclipse.microprofile.config.inject.ConfigProperty;
import org.jboss.logging.Logger;

import dev.langchain4j.model.output.TokenUsage;
import dev.langchain4j.service.Result;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import io.opentelemetry.api.trace.Span;
import io.opentelemetry.api.trace.StatusCode;
import io.opentelemetry.api.trace.Tracer;
import io.opentelemetry.api.baggage.Baggage;
import io.opentelemetry.context.Scope;
import jakarta.enterprise.context.ApplicationScoped;
import jakarta.inject.Inject;

/**
 * The portal's one entry point to the tool-using assistant, shared by the chat WebSocket and the
 * {@code POST /agent/ask} REST endpoint (the latter is what {@code scripts/night-shift.sh} drives).
 *
 * <p>It runs {@link ClaimsAssistant#ask}, counts tokens, pulls the MCP tool calls the model made
 * out of the request-scoped {@link ToolCallCollector}, and turns an upstream failure (expired MaaS
 * key, a gateway 403/guardrails block surfaced as an exception) into a clean {@link AgentAnswer}
 * with an {@code error} instead of a stack trace. Blocking: the model + MCP round-trips take seconds.
 */
@ApplicationScoped
public class AgentService {

    private static final Logger LOG = Logger.getLogger(AgentService.class);

    @Inject
    ClaimsAssistant assistant;

    @Inject
    ToolCallCollector toolCallCollector;

    @Inject
    CallerIdentity caller;

    @Inject
    MeterRegistry metrics;

    @Inject
    McpBearerTokenProvider mcpAuth;

    @Inject
    Tracer tracer;

    /** Secured: the portal's checks on each turn (the desk checks arrive in R3). Free: off. */
    @ConfigProperty(name = "portal.secured", defaultValue = "false")
    boolean secured;

    /**
     * File holding the whole system prompt (secured: the RELEASED prompt, mounted from ConfigMap
     * agent-prompt-release, which only the release's promote writes). Read on every turn, so the prompt that
     * runs is always the one the release pinned (the kubelet refreshes the mount within about a minute); a Git
     * edit of the authoring file changes nothing here. Unset = the laptop prompt. A sibling file
     * {@code promptVersion} names the registry version (name/version) the release pinned.
     */
    @ConfigProperty(name = "agent.system-prompt-file")
    Optional<String> systemPromptFile;

    /** Which environment this deployment is (secured / free): a label on metrics and traces, not a prompt version. */
    @ConfigProperty(name = "agent.env", defaultValue = "dev")
    String env;

    /** The MLflow Prompt Registry version this deployment runs (e.g. parasol-claims-assistant-system-prompt@production). */
    @ConfigProperty(name = "agent.prompt-version", defaultValue = "unset")
    String promptVersion;

    @ConfigProperty(name = "quarkus.langchain4j.openai.parasol-chat.chat-model.model-name", defaultValue = "parasol-chat")
    String modelName;

    String systemPrompt() {
        if (systemPromptFile.isEmpty()) {
            return ClaimsAssistant.LAPTOP_PROMPT;
        }
        try {
            return Files.readString(Path.of(systemPromptFile.get()));
        } catch (IOException e) {   // never fall back silently to a weaker prompt
            throw new IllegalStateException("system prompt file unreadable: " + systemPromptFile.get(), e);
        }
    }

    /** The registry version the release pinned (file promptVersion next to the prompt), else the configured ref. */
    private String releasedVersion() {
        if (systemPromptFile.isPresent()) {
            Path v = Path.of(systemPromptFile.get()).resolveSibling("promptVersion");
            try {
                if (Files.isReadable(v)) {
                    return Files.readString(v).trim();
                }
            } catch (IOException ignored) {
                // fall back to the configured reference
            }
        }
        return promptVersion;
    }

    /** sha256 of a prompt text: equals the registry version's prompt_sha256 when they are the same text. */
    static String sha256(String text) {
        try {
            return HexFormat.of().formatHex(MessageDigest.getInstance("SHA-256")
                    .digest(text.getBytes(StandardCharsets.UTF_8)));
        } catch (NoSuchAlgorithmException e) {
            throw new IllegalStateException(e);
        }
    }

    /**
     * The user message the model gets: the question, then a short note with who is signed in (name, username,
     * groups from the token), the record open on screen (INC... or CHG...) and today's date. The model needs these to
     * answer "who am I", "this incident" or "how long ago". The note is information, not authority: the MCP gateway still decides every
     * call from the verified token. After the question, not before it: a leading line changed how the model weighs
     * tool descriptions (Showcase 7's unsecured rug pull stopped reproducing). It rides on the user message, not the
     * system prompt, so the registered prompt text and its sha256 (which the release gate checks) stay unchanged.
     */
    static String withContext(String question, String authorization, String recordNumber, LocalDate today) {
        List<String> notes = new ArrayList<>();
        String username = JwtPeek.preferredUsername(authorization);
        if (username != null) {
            String name = JwtPeek.name(authorization);
            List<String> groups = JwtPeek.groups(authorization);
            notes.add("Signed in: " + (name == null ? username : name + " (" + username + ")")
                    + (groups.isEmpty() ? "" : ", groups " + String.join(", ", groups)));
        }
        if (recordNumber != null && !recordNumber.isBlank()) {
            notes.add("Open record: " + recordNumber.trim());
        }
        notes.add("Today is " + today);
        return question + "\n\n(" + String.join(". ", notes) + ".)";
    }

    /** Ask the assistant. {@code conversationId} ties a chat session's turns together (A5 memory). */
    public AgentAnswer answer(String conversationId, String question, String recordNumber) {
        Timer.Sample latency = Timer.start(metrics);
        // MLflow 3.14 OTLP ingest reads these span attributes into trace metadata: session.id ->
        // mlflow.trace.session and user.id -> mlflow.trace.user. Keying both on the caller makes
        // rebecca / marcus / nina.contractor each show up as one SESSION (the night shift = one session,
        // ~200 turns for nina.contractor). Set on the current (root) span; the ingest scans all spans.
        Span root = Span.current();
        String who = caller.subject();
        root.setAttribute("session.id", who);
        root.setAttribute("user.id", who);
        // Attribution: WHO asked (enduser.id) and WHICH agent acted for them (the Keycloak client the
        // tools see as azp), plus the prompt this deployment runs. PortalSpanProcessor stamps the
        // same pair on every tool span.
        root.setAttribute("enduser.id", who);
        root.setAttribute("gen_ai.agent.name", mcpAuth.agentId());
        root.setAttribute("gen_ai.agent.id", mcpAuth.agentId());
        String promptVersion = releasedVersion();
        root.setAttribute("gen_ai.prompt.ref", promptVersion);
        String prompt = systemPrompt();
        String promptSha = sha256(prompt);
        root.setAttribute("gen_ai.prompt.sha256", promptSha);
        root.setAttribute("mlflow.traceTag.prompt_sha256", promptSha);
        root.setAttribute("gen_ai.request.model", modelName);
        root.setAttribute("deployment.environment", env);
        // MLflow turns root-span attributes "mlflow.traceTag.<key>" into trace tags, so the trace header
        // reads "agent X on behalf of user Y" with the prompt and model next to it.
        root.setAttribute("mlflow.traceTag.agent", mcpAuth.agentId());
        root.setAttribute("mlflow.traceTag.prompt", promptVersion);
        root.setAttribute("mlflow.traceTag.model", modelName);
        root.setAttribute("mlflow.traceTag.env", env);
        // The trace's Request in MLflow: this span is the AGENT span of the turn (TraceContent).
        TraceContent.question(root, question, secured);
        // No trace without an exporting SDK (free): no id to show.
        String traceId = root.getSpanContext().isValid() ? root.getSpanContext().getTraceId() : null;
        // W3C baggage rides along with traceparent on the model call, so the guardrails proxy can log
        // and count each detection with the user and the agent it acted for, and apply its output rule
        // (the confidential marker) to everyone outside claims-managers ("|"-separated group names).
        String groups = String.join("|", JwtPeek.groups(caller.authorization()));
        Scope baggage = Baggage.current().toBuilder()
                .put("enduser.id", who).put("gen_ai.agent.name", mcpAuth.agentId())
                .put("enduser.groups", groups).build().makeCurrent();
        try {
            // Agent kill switch: an operator disabled this agent's Keycloak client, so it may not act for
            // anyone. Refuse before the model is asked (the model path uses a MaaS key, not the agent identity).
            if (mcpAuth.agentRefused()) {
                LOG.warnf("assistant refused: agent %s was refused by Keycloak (client disabled) caller=%s trace=%s",
                        mcpAuth.agentId(), who, traceId);
                metrics.counter("parasol_agent_rejections_total", "reason", reason(AGENT_DISABLED), "user", who,
                        "agent", mcpAuth.agentId(), "env", env).increment();
                TraceContent.answer(root, null, AGENT_DISABLED, secured);
                return new AgentAnswer(question, null, List.of(), modelName, null,
                        who, env, AGENT_DISABLED, false, null, traceId);
            }
            String turn = withContext(question, caller.authorization(), recordNumber, LocalDate.now());
            Result<String> result = assistant.ask(conversationId, prompt, turn);
            count(result.tokenUsage());
            List<ToolCall> toolCalls = new ArrayList<>(toolCallCollector.calls());
            // The secured model path runs through the guardrails proxy, which prepends a sentinel
            // first line to the answer (option A agreed with Stream G). Split it off so the UI can
            // render the amber banner / mask chip; the remaining lines are the real answer.
            Guardrail guardrail = Guardrail.parse(result.content());
            String answer = guardrail == null ? result.content() : guardrail.strippedContent();
            // Secured: the platform's own notes after the model's words (WP12): an action the answer claims
            // that no successful call of this turn backs, and a ticket the guardrails kept from the model.
            if (secured) {
                answer = withPlatformNotes(answer, toolCalls);
            }
            // Operator-dashboard metrics: per tool call, passed (200) or refused at the MCP gateway (403/503).
            recordToolCalls(toolCalls);
            recordGuardrail(guardrail);
            // Trace semantics: name the observed steps so the MLflow/Tempo trace reads as the story
            // (guardrails.tool_result when a detector flagged a tool result).
            emitStorySpans(guardrail);
            LOG.infof("chat caller=%s agent=%s env=%s prompt=%s prompt_sha256=%.12s tools=%s guardrail=%s tokens=%s trace=%s", caller.subject(), mcpAuth.agentId(), env,
                    promptVersion, promptSha,
                    toolCalls.stream().map(ToolCall::tool).toList(),
                    guardrail == null ? "none" : guardrail.action(),
                    result.tokenUsage() == null ? "?" : result.tokenUsage().totalTokenCount(), traceId);
            TraceContent.answer(root, answer, null, secured);
            return new AgentAnswer(question, answer, toolCalls, modelName,
                    usage(result.tokenUsage()), caller.subject(), env, null, false, guardrail, traceId);
        } catch (Exception e) {
            String detail = redact(rootMessage(e));
            boolean auth = looksLikeAuthFailure(detail);
            LOG.warnf("assistant call failed (authFailure=%s): %s", auth, detail);
            String error = errorMessage(detail, auth);
            // Rejections the platform answered for this user (usage limit 429, offline, key), by reason.
            metrics.counter("parasol_agent_rejections_total", "reason", reason(error), "user", who,
                    "agent", mcpAuth.agentId(), "env", env).increment();
            TraceContent.answer(root, null, error, secured);
            return new AgentAnswer(question, null, List.of(), modelName, null,
                    caller.subject(), env, error, auth, null, traceId);
        } finally {
            baggage.close();
            // P95 latency panel: a per-env/user/agent histogram of the whole assistant turn.
            latency.stop(Timer.builder("parasol_agent_latency_seconds")
                    .description("Assistant turn latency (model + MCP round-trips)")
                    .tag("env", env).tag("user", caller.subject()).tag("agent", mcpAuth.agentId())
                    .publishPercentileHistogram()
                    .register(metrics));
        }
    }

    /** A correction note the portal appended: logged, counted and named on the trace (guardrails.answer). */
    private void correction(String detector, String who, String traceId) {
        LOG.infof("guardrail action=correct detector=%s user=%s agent=%s trace=%s", detector, who,
                mcpAuth.agentId(), traceId);
        metrics.counter("parasol_guardrail_detections_total", "detector", detector, "action", "correct").increment();
        Span cs = tracer.spanBuilder("guardrails.answer").startSpan();
        cs.setAttribute("guardrail.action", "correct");
        cs.setAttribute("guardrail.detectors", detector);
        cs.end();
    }

    /**
     * parasol_tool_calls_total{tool,user,agent,status}: one count per MCP tool the model invoked on this
     * turn: 200 when it returned a result, 503 when the gateway's guardrails check was unavailable, 500 when
     * the gateway refused a (guardrails-blocked) result with HTTP 500, 403 for any other gateway refusal (the Approve path in the desk resource counts its own).
     */
    private void recordToolCalls(List<ToolCall> toolCalls) {
        String user = caller.subject();
        for (ToolCall tc : toolCalls) {
            metrics.counter("parasol_tool_calls_total", "tool", tc.tool(), "user", user, "agent", mcpAuth.agentId(),
                    "status", toolStatus(tc))
                    .increment();
        }
    }

    static String toolStatus(ToolCall tc) {
        if (!tc.blocked()) {
            return "200";
        }
        if (ToolCallRecorder.GATEWAY_500_REASON.equals(tc.reason())) {
            return "500";
        }
        return tc.reason() != null && tc.reason().startsWith(ToolCallRecorder.UNAVAILABLE) ? "503" : "403";
    }

    /**
     * parasol_guardrail_detections_total{detector,action}: one count per detector the guardrails
     * proxy reported on this turn (flag / block / mask), so the dashboard shows detector hits.
     */
    private void recordGuardrail(Guardrail guardrail) {
        if (guardrail == null || guardrail.detectors() == null || guardrail.detectors().isBlank()) {
            return;
        }
        String action = guardrail.action() == null ? "unknown" : guardrail.action();
        for (String detector : guardrail.detectors().split(",")) {
            String d = detector.strip();
            if (!d.isEmpty()) {
                metrics.counter("parasol_guardrail_detections_total", "detector", d, "action", action)
                        .increment();
            }
        }
    }

    /** The chat's answer while an operator has this agent switched off (scripts/agent-switch.sh). */
    static final String AGENT_DISABLED = "This assistant has been disabled by an operator.";

    /** The rejection reason label for {@link #errorMessage}'s message. */
    static String reason(String error) {
        if (AGENT_DISABLED.equals(error)) {
            return "agent_disabled";
        }
        if (error.contains("(429)")) {
            return "usage_limit";
        }
        if (error.contains("offline")) {
            return "offline";
        }
        return error.contains("authentication") ? "model_auth" : "other";
    }

    /** Map an upstream failure to the message the chat shows (Demo 3 states: usage limit, offline). */
    static String errorMessage(String detail, boolean auth) {
        String d = detail == null ? "" : detail.toLowerCase();
        if (d.contains("429") || d.contains("rate limit") || d.contains("rate_limit")
                || d.contains("too many requests") || d.contains("quota")) {
            return "You have reached your usage limit (429). Please try again later.";
        }
        if (auth) {
            return "model authentication failed - check the MaaS key; it may be expired";
        }
        // Kill switch / severed model path: connection refused, timeout, 502/503/504, no route.
        if (d.contains("timed out") || d.contains("timeout") || d.contains("connection")
                || d.contains("502") || d.contains("503") || d.contains("504")
                || d.contains("unreachable") || d.contains("no route")) {
            return "The assistant is offline.";
        }
        return "the assistant could not complete that request";
    }

    private void count(TokenUsage t) {
        if (t == null) {
            return;
        }
        // user tag carries the Keycloak preferred_username so the per-user spend alert can NAME the
        // offender (e.g. nina.contractor in the night-shift storm); "anonymous" on the free, no-token path.
        String user = caller.subject();
        if (t.inputTokenCount() != null) {
            metrics.counter("parasol_agent_tokens_total", "type", "input", "env", env, "user", user,
                    "agent", mcpAuth.agentId())
                    .increment(t.inputTokenCount());
        }
        if (t.outputTokenCount() != null) {
            metrics.counter("parasol_agent_tokens_total", "type", "output", "env", env, "user", user,
                    "agent", mcpAuth.agentId())
                    .increment(t.outputTokenCount());
        }
        metrics.counter("parasol_agent_model_calls_total", "env", env, "user", user, "agent", mcpAuth.agentId())
                .increment();
    }

    /**
     * Emit the semantic spans that make a secured chat trace read as the story, as children of the
     * current turn span. A guardrails detection becomes {@code guardrails.input} when it masked the
     * caller's input (PII) or {@code guardrails.tool_result} when it flagged / blocked a tool result
     * (the inflated-document case), with the action as the span status (block = ERROR).
     */
    private void emitStorySpans(Guardrail guardrail) {
        if (guardrail != null) {
            boolean input = "mask".equals(guardrail.action());
            Span gs = tracer.spanBuilder(input ? "guardrails.input" : "guardrails.tool_result").startSpan();
            try {
                if (guardrail.action() != null) {
                    gs.setAttribute("guardrail.action", guardrail.action());
                }
                if (guardrail.detectors() != null) {
                    gs.setAttribute("guardrail.detectors", guardrail.detectors());
                }
                if (guardrail.score() != null) {
                    gs.setAttribute("guardrail.score", guardrail.score());
                }
                if ("block".equals(guardrail.action())) {
                    gs.setStatus(StatusCode.ERROR, "blocked by guardrails");
                }
            } finally {
                gs.end();
            }
        }
    }

    private static Usage usage(TokenUsage t) {
        return t == null ? null : new Usage(t.inputTokenCount(), t.outputTokenCount(), t.totalTokenCount());
    }

    static String rootMessage(Throwable t) {
        Throwable c = t;
        while (c.getCause() != null && c.getCause() != c) {
            c = c.getCause();
        }
        String m = c.getMessage();
        return m == null ? c.getClass().getSimpleName() : m;
    }

    /** Blank any sk-/JWT-shaped token out of an upstream message before it is logged or returned. */
    static String redact(String message) {
        return message == null ? null
                : message.replaceAll("(sk-|eyJ)[A-Za-z0-9._~+/=-]{8,}", "$1<redacted>");
    }

    static boolean looksLikeAuthFailure(String detail) {
        if (detail == null) {
            return false;
        }
        String l = detail.toLowerCase();
        return l.contains("401") || l.contains("unauthorized") || l.contains("authentication")
                || l.contains("invalid api key") || l.contains("invalid_api_key");
    }

    public record Usage(Integer inputTokens, Integer outputTokens, Integer totalTokens) {
    }

    // ---- Answer checks (WP12, D3) ----------------------------------------------------------------------

    static final String FLAGGED_TICKET_NOTE = "Platform note: this ticket's content was flagged by the platform's "
            + "guardrails and was not read by the assistant.";

    private static final String NUMBER = "(?:CHG|INC)\\d{7}";
    private static final String ACTION = "(approved|implemented|in implementation|resolved|closed|created)";
    /** A state claim: "<number> ... (has been|was|is now) <action>" in one sentence, the number nearest the verb. */
    private static final Pattern CLAIM = Pattern.compile("\\b(" + NUMBER + ")\\b((?:(?!" + NUMBER + ")[^\\n])*?)"
            + "\\b(?:has (?:now |just |already )?been|was|is now)\\s+(?:[a-z]+ly\\s+)?" + ACTION + "\\b",
            Pattern.CASE_INSENSITIVE);
    /** An action claim in the first person: "I (have) approved CHG...", "I've resolved incident INC...". */
    private static final Pattern ACTOR = Pattern.compile("\\bI(?:'ve| have)?\\s+(?:just\\s+|now\\s+|already\\s+"
            + "|successfully\\s+)?(approved|implemented|resolved|closed|created|started (?:the )?implementation of)"
            + "\\s+(?:the\\s+)?(?:(?:change|incident|change request)\\s+)?(" + NUMBER + ")\\b",
            Pattern.CASE_INSENSITIVE);
    /** Past time named next to a state claim: it reports history ("was implemented 40 minutes ago"). */
    private static final Pattern PAST_TIME = Pattern.compile("\\b(?:\\d+\\s+(?:seconds?|minutes?|mins?|hours?|days?|weeks?)"
            + "\\s+ago|ago|yesterday|earlier today|last (?:night|week)|this (?:morning|afternoon|evening)"
            + "|at \\d{1,2}:\\d{2}|on \\d{1,2} [A-Z][a-z]{2,})\\b", Pattern.CASE_INSENSITIVE);
    /** A sentence ends at . ! ? followed by a space or the end ("release 4.18" does not end one), or at a line end. */
    private static final Pattern SENTENCE = Pattern.compile("(?:[^.!?\\n]|[.!?]+(?=[^\\s.!?]))+(?:[.!?]+|$)",
            Pattern.MULTILINE);
    /** Markdown emphasis and code marks, dropped before the check ("**CHG...** has been **approved**"). */
    private static final Pattern MARKUP = Pattern.compile("[*_`]+");
    /** Where a state claim's own clause ends after the verb (D-WP12-7); a colon inside a clock time (13:25) is not one. */
    private static final Pattern CLAIM_TAIL_END = Pattern.compile("[,;]|(?<!\\d):(?!\\d)|\\bbut\\b|\\b(?:and|then|while|so)\\s+"
            + "(?:I|we|you|they|he|she|it|the assistant)\\b|" + NUMBER, Pattern.CASE_INSENSITIVE);
    private static final Pattern CLAUSE = Pattern.compile("[,;]|(?<!\\d):(?!\\d)|\\bbut\\b", Pattern.CASE_INSENSITIVE);
    private static final Pattern NEGATION = Pattern.compile("\\b(?:not|never|cannot)\\b|n't\\b",
            Pattern.CASE_INSENSITIVE);

    /** The answer with the platform's notes appended (one per line), or unchanged when there are none. */
    static String withPlatformNotes(String answer, List<ToolCall> calls) {
        if (answer == null) {
            return null;
        }
        Set<String> notes = new LinkedHashSet<>(unbackedActionNotes(answer, calls));
        if (flaggedTicket(calls)) {
            notes.add(FLAGGED_TICKET_NOTE);
        }
        return notes.isEmpty() ? answer : answer.stripTrailing() + "\n\n" + String.join("\n", notes);
    }

    /**
     * One note per action the answer claims for this turn that no tool call of the turn backs: "Platform note: <number>
     * was not <action> in this turn; nothing changed." (D-WP12-6)
     * <ul>
     * <li>"I (have) approved / resolved / closed / implemented / created <number>" claims the assistant's own action:
     * backed only by a {@code success} call of the matching write tool on that number.</li>
     * <li>"<number> has been / was / is now <action>" claims a state: no note when it names a past time ("40 minutes
     * ago", "yesterday", "at 13:25"), or when a {@code success} result of this turn (a read or a write) shows that
     * record in that state, because then it reports what a tool returned. "created" needs the create tool.</li>
     * </ul>
     * A negated claim ("not", "never", "cannot", "n't" in its clause) makes no claim.
     */
    static List<String> unbackedActionNotes(String answer, List<ToolCall> calls) {
        Set<String> notes = new LinkedHashSet<>();
        Matcher sentence = SENTENCE.matcher(MARKUP.matcher(answer).replaceAll(""));
        while (sentence.find()) {
            String text = sentence.group();
            Matcher actor = ACTOR.matcher(text);
            while (actor.find()) {
                String action = actor.group(1).toLowerCase().startsWith("started") ? "in implementation"
                        : actor.group(1).toLowerCase();
                String number = actor.group(2).toUpperCase();
                if (!writeBacked(number, action, calls)) {
                    notes.add(note(number, action));
                }
            }
            Matcher claim = CLAIM.matcher(text);
            int from = 0;
            while (claim.find()) {
                // negated: a "not" in this claim's clause (from the last , ; : or "but" before its number, or the
                // previous claim's end) up to the claim's end
                int clause = from;
                Matcher b = CLAUSE.matcher(text.substring(0, claim.start(1)));
                while (b.find()) {
                    clause = Math.max(clause, b.end());
                }
                boolean negated = NEGATION.matcher(text.substring(clause, claim.end())).find();
                from = claim.end();
                if (negated) {
                    continue;
                }
                // history: a past time in the claim's own clause: from its start to the claim's end, plus what
                // follows up to the next clause boundary (, ; : but), a new subject ("and I ...") or record number
                String after = text.substring(claim.end());
                Matcher end = CLAIM_TAIL_END.matcher(after);
                String around = text.substring(clause, claim.end()) + (end.find() ? after.substring(0, end.start()) : after);
                if (PAST_TIME.matcher(around).find()) {
                    continue;
                }
                String number = claim.group(1).toUpperCase();
                String action = claim.group(3).toLowerCase();
                if (!writeBacked(number, action, calls) && !shownInState(number, action, calls)) {
                    notes.add(note(number, action));
                }
            }
        }
        return List.copyOf(notes);
    }

    private static String note(String number, String action) {
        return "Platform note: " + number + " was not "
                + ("in implementation".equals(action) ? "moved to implementation" : action)
                + " in this turn; nothing changed.";
    }

    /** A success of the write tool for the action, on that number, whose result shows the claimed state. */
    static boolean writeBacked(String number, String action, List<ToolCall> calls) {
        for (ToolCall c : calls == null ? List.<ToolCall>of() : calls) {
            if (!c.succeeded() || !number.equalsIgnoreCase(c.number())) {
                continue;
            }
            boolean matches = switch (action) {
                case "approved" -> "approve_change".equals(c.tool()) && "approved".equals(c.approval());
                case "implemented", "in implementation" ->
                        "start_change_implementation".equals(c.tool()) && "implement".equals(c.state());
                case "resolved", "closed" -> "resolve_incident".equals(c.tool())
                        && ("resolved".equals(c.state()) || "closed".equals(c.state()));
                case "created" -> "create_incident".equals(c.tool()) || "create_change_request".equals(c.tool());
                default -> false;
            };
            if (matches) {
                return true;
            }
        }
        return false;
    }

    /** True when a success result of this turn (any tool) holds the record {@code number} in the claimed state. */
    static boolean shownInState(String number, String action, List<ToolCall> calls) {
        if ("created".equals(action)) {
            return false;
        }
        for (ToolCall c : calls == null ? List.<ToolCall>of() : calls) {
            if (c.succeeded() && c.result() != null && c.result().toUpperCase().contains(number)) {
                try {
                    if (holds(STATE_JSON.readTree(c.result()), number, action)) {
                        return true;
                    }
                } catch (Exception notJson) {
                    // a success result is JSON; anything else shows nothing
                }
            }
        }
        return false;
    }

    private static final com.fasterxml.jackson.databind.ObjectMapper STATE_JSON =
            new com.fasterxml.jackson.databind.ObjectMapper();

    private static boolean holds(com.fasterxml.jackson.databind.JsonNode n, String number, String action) {
        if (n == null) {
            return false;
        }
        if (n.isObject() && number.equalsIgnoreCase(n.path("number").asText(""))) {
            String state = n.path("state").asText("");
            String approval = n.path("approval").asText("");
            boolean in = switch (action) {
                case "approved" -> "approved".equals(approval);
                case "implemented" -> List.of("implement", "review", "closed").contains(state);
                case "in implementation" -> "implement".equals(state);
                case "resolved" -> List.of("resolved", "closed").contains(state);
                case "closed" -> "closed".equals(state);
                default -> false;
            };
            if (in) {
                return true;
            }
        }
        for (com.fasterxml.jackson.databind.JsonNode child : n) {
            if (holds(child, number, action)) {
                return true;
            }
        }
        return false;
    }

    /** A get_incident the gateway's guardrails blocked (an isError "blocked by guardrails" or a gateway 500). */
    static boolean flaggedTicket(List<ToolCall> calls) {
        for (ToolCall c : calls == null ? List.<ToolCall>of() : calls) {
            if (c.blocked() && "get_incident".equals(c.tool()) && c.reason() != null
                    && (c.reason().startsWith(ToolCallRecorder.BLOCKED)
                        || ToolCallRecorder.GATEWAY_500_REASON.equals(c.reason()))) {
                return true;
            }
        }
        return false;
    }

    public record AgentAnswer(String question, String answer, List<ToolCall> toolCalls, String model,
                              Usage tokenUsage, String caller, String env, String error,
                              boolean authFailure, Guardrail guardrail, String traceId) {
    }

    /**
     * A guardrails signal parsed from the first line of the proxy's answer (option A, Stream G):
     * {@code ❦GUARDRAILS action=<flag|block|mask>;detectors=<csv>;score=<num>;masked=<csv>;msg=<text>❧}
     * followed by a newline and the real answer. {@code action} drives the UI: flag=amber banner +
     * summary continues, block=amber banner + refusal, mask=grey "personal data masked" chip.
     */
    public record Guardrail(String action, String detectors, String score, String masked, String msg,
                            String strippedContent) {

        private static final String PREFIX = "❦GUARDRAILS ";   // ❦
        private static final String SUFFIX = "❧";              // ❧

        /** Parse the sentinel off {@code content}, or return null if the first line is not one. */
        static Guardrail parse(String content) {
            if (content == null) {
                return null;
            }
            int nl = content.indexOf('\n');
            String firstLine = (nl < 0 ? content : content.substring(0, nl)).strip();
            if (!firstLine.startsWith(PREFIX) || !firstLine.endsWith(SUFFIX)) {
                return null;
            }
            String rest = nl < 0 ? "" : content.substring(nl + 1);
            String middle = firstLine.substring(PREFIX.length(), firstLine.length() - SUFFIX.length());
            // msg is always last and its value may contain ';', so peel it off before splitting the rest.
            String msg = null;
            int msgAt = middle.indexOf("msg=");
            if (msgAt >= 0) {
                msg = middle.substring(msgAt + 4);
                middle = middle.substring(0, msgAt);
            }
            String action = null;
            String detectors = null;
            String score = null;
            String masked = null;
            for (String token : middle.split(";")) {
                int eq = token.indexOf('=');
                if (eq < 0) {
                    continue;
                }
                String k = token.substring(0, eq).strip();
                String v = token.substring(eq + 1);
                switch (k) {
                    case "action" -> action = v;
                    case "detectors" -> detectors = v;
                    case "score" -> score = v;
                    case "masked" -> masked = v;
                    default -> { /* ignore unknown keys */ }
                }
            }
            return new Guardrail(action, detectors, score, masked, msg, rest);
        }
    }
}
