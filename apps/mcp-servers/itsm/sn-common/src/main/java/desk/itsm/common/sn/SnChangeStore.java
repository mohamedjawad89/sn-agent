package desk.itsm.common.sn;

import java.time.Clock;
import java.time.Instant;
import java.util.ArrayList;
import java.util.Comparator;
import java.util.LinkedHashMap;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

import desk.itsm.common.ToolError;
import desk.itsm.common.model.Approval;
import desk.itsm.common.model.Change;
import desk.itsm.common.model.Note;
import desk.itsm.common.store.ChangeStore;

/**
 * Changes in ServiceNow through the Table API with choice values (never labels; KB0816149). Field mapping
 * [UNVERIFIED until the instance confirms]: {@code cmdb_ci} the service, {@code parent} the related incident
 * (number shown), {@code requested_by_date} is {@code requested_at}, {@code backout_plan} "Rollback of CHG…" records
 * {@code rollback_of}. Approvals are rows of {@code sysapproval_approver} ({@code sysapproval=<sys_id>}).
 * <p>
 * A new change gets the assignment group {@code SN_CHANGE_GROUP} (default "Change Management"), because the
 * instance's change model makes it mandatory before Scheduled. Approval moves a change along the model one step
 * at a time, never jumping: New to Authorize (the emergency model), or, when ServiceNow names that refusal as a
 * change-model one, an attempt through Assess (the normal model); then Scheduled. Each step is read back. A refusal
 * part way fails with SN_FORBIDDEN and tells the person the change may have moved, with the state it reads now; the
 * reason ServiceNow gave is logged by {@link SnClient}, redacted.
 */
public final class SnChangeStore implements ChangeStore {

    static final String TABLE = "change_request";
    static final String APPROVALS = "sysapproval_approver";
    static final String FIELDS = "sys_id,number,short_description,description,type,state,approval,cmdb_ci,start_date,"
            + "end_date,requested_by_date,sys_created_on,parent,backout_plan,correlation_id";
    private static final Pattern ROLLBACK = Pattern.compile("^" + SnSeedNames.ROLLBACK_PREFIX + "(CHG\\d{7})");

    private static final java.util.logging.Logger LOG = java.util.logging.Logger.getLogger(SnChangeStore.class.getName());

    private final SnClient client;
    private final SnMaps maps;
    private final Clock clock;

    public SnChangeStore(SnClient client, Clock clock) {
        this.client = client;
        this.maps = client.settings().maps();
        this.clock = clock;
    }

    @Override
    public List<Change> list(Query q) {
        String from = SnRow.format(clock.instant().minus(q.window()));
        Optional<String> ci = Optional.empty();
        if (q.service() != null) {
            ci = SnRefs.ciSysId(client, q.service());
            if (ci.isEmpty()) {
                return List.of();
            }
        }
        // start_date in the window, or no start_date and requested in the window: two queries, merged (no OR).
        QueryEncoder started = base(q, ci).gte("start_date", from);
        QueryEncoder requested = base(q, ci).isEmpty("start_date").gte("requested_by_date", from);
        Map<String, Change> merged = new LinkedHashMap<>();
        for (QueryEncoder query : List.of(started, requested)) {
            client.listAll(TABLE, query, FIELDS, SnRefs.SCAN_ROWS).rows()
                    .forEach(r -> merged.putIfAbsent(r.value("sys_id"), map(r, List.of(), List.of())));
        }
        List<Change> hits = new ArrayList<>(merged.values());
        hits.removeIf(c -> c.recentAt() == null);
        hits.sort(Comparator.comparing(Change::recentAt).reversed().thenComparing(Change::number));
        return List.copyOf(hits.subList(0, Math.min(q.limit(), hits.size())));
    }

    private QueryEncoder base(Query q, Optional<String> ci) {
        QueryEncoder query = SnRefs.demo(client);
        if ("requested".equals(q.approval())) {
            query.eq("approval", maps.toInstance(SnMaps.APPROVAL_STATE, "requested"));
        }
        ci.ifPresent(id -> query.eq("cmdb_ci", id));
        return query;
    }

    @Override
    public Optional<Change> get(String number) {
        return SnRefs.demoByNumber(client, TABLE, number, FIELDS).map(r -> {
            String sysId = r.value("sys_id");
            List<Note> notes = SnRefs.workNotes(client, sysId);
            return map(r, approvals(sysId), notes == null ? List.of() : notes);
        });
    }

    @Override
    public Change create(NewChange n) {
        var body = client.body();
        body.put("short_description", n.shortDescription());
        body.put("description", n.description());
        body.put("type", n.type());
        body.put("state", state("new"));
        body.put("approval", approval("requested"));
        body.put("requested_by_date", SnRow.format(clock.instant()));
        body.put("correlation_id", client.settings().tag());
        SnRefs.ciSysId(client, n.service()).ifPresent(ci -> body.put("cmdb_ci", ci));
        assignmentGroup().ifPresent(g -> body.put("assignment_group", g));
        if (n.relatedIncident() != null) {
            SnRefs.demoByNumber(client, SnIncidentStore.TABLE, n.relatedIncident(), "sys_id")
                    .ifPresent(i -> body.put("parent", i.value("sys_id")));
        }
        if (n.rollbackOf() != null) {
            body.put("backout_plan", SnSeedNames.ROLLBACK_PREFIX + n.rollbackOf());
        }
        SnRow created = client.create(TABLE, body);
        SnRow back = client.get(TABLE, created.value("sys_id"), FIELDS)
                .orElseThrow(() -> new ToolError(ToolError.WRITE_NOT_CONFIRMED, "The new change could not be read back"));
        if (!client.settings().tag().equals(back.value("correlation_id")) || !state("new").equals(back.value("state"))
                || !approval("requested").equals(back.value("approval"))) {
            throw new ToolError(ToolError.WRITE_NOT_CONFIRMED, "Change " + back.value("number")
                    + " was created but its state, approval or tag did not read back as written");
        }
        return map(back, List.of(), List.of());
    }

    @Override
    public Optional<Change> updateState(String number, String state, String approval) {
        Optional<SnRow> row = SnRefs.byNumber(client, TABLE, number, "sys_id,correlation_id,approval,state");
        if (row.isEmpty()) {
            return Optional.empty();
        }
        String sysId = guard(row.get(), number);
        if ("scheduled".equals(state)) {
            try {
                stepToAuthorize(sysId, number, maps.toContract(SnMaps.CHANGE_STATE, row.get().value("state")));
                return Optional.of(setState(sysId, number, state, approval, row.get()));
            } catch (ToolError e) {
                throw partway(e, sysId, number);
            }
        }
        return Optional.of(setState(sysId, number, state, approval, row.get()));
    }

    private Change setState(String sysId, String number, String state, String approval, SnRow row) {
        var body = client.body();
        body.put("state", state(state));
        if (!approval(approval).equals(row.value("approval"))) {
            body.put("approval", approval(approval));
        }
        client.patch(TABLE, sysId, body).orElseThrow(() -> ToolError.notFound("Change " + number));
        SnRow back = client.get(TABLE, sysId, FIELDS).orElseThrow(() -> ToolError.notFound("Change " + number));
        if (!state(state).equals(back.value("state")) || !approval(approval).equals(back.value("approval"))) {
            throw new ToolError(ToolError.WRITE_NOT_CONFIRMED, "Change " + number + " did not read back as state "
                    + state + ", approval " + approval);
        }
        return map(back, List.of(), List.of());
    }

    /**
     * An approval that failed somewhere: a step before the failure stays done in ServiceNow (nothing is undone), and
     * the last write may have committed even though its answer or read back failed. The person is told what the
     * change reads now, never more than that read supports, and what to do.
     */
    private ToolError partway(ToolError e, String sysId, String number) {
        Optional<SnRow> now;
        try {
            now = client.get(TABLE, sysId, "state,approval");
        } catch (ToolError again) {
            now = Optional.empty();
        }
        return new ToolError(e.code(), afterFailure(e.detail(), number, now, maps));
    }

    /**
     * The text of a failed approval, from the change's read back. "Approved" or "not approved" is said only when the
     * read back holds a known state and a known approval; otherwise only the known fields it holds are reported.
     */
    static String afterFailure(String detail, String number, Optional<SnRow> now, SnMaps maps) {
        String check = " Check it in ServiceNow before trying again; a change manager can continue or cancel it there.";
        String state = now.map(r -> known(maps, SnMaps.CHANGE_STATE, r.value("state"))).orElse(null);
        String approval = now.map(r -> known(maps, SnMaps.APPROVAL_STATE, r.value("approval"))).orElse(null);
        if (state == null || approval == null) {
            List<String> seen = new ArrayList<>();
            if (state != null) {
                seen.add("state " + state);
            }
            if (approval != null) {
                seen.add("approval " + approval);
            }
            String why = now.isEmpty() ? "it could not be read back"
                    : "its read back was incomplete" + (seen.isEmpty() ? "" : " (it shows only " + String.join(", ", seen) + ")");
            return detail + ". Whether change " + number + " was approved could not be confirmed: " + why
                    + ", and it may have moved part way or been approved." + check;
        }
        String reads = "it now reads state " + state + ", approval " + approval;
        if ("approved".equals(approval)) {
            return detail + ". Change " + number + " was approved in ServiceNow although that could not be confirmed"
                    + " at the time: " + reads + "." + check;
        }
        return detail + ". Change " + number + " is not approved, but it may have moved part way before the failure: "
                + reads + "." + check;
    }

    /** The contract word of an instance value the map knows; null when it is empty or not in the map. */
    private static String known(SnMaps maps, String section, String value) {
        return value != null && maps.section(section).containsValue(value) ? maps.toContract(section, value) : null;
    }

    /**
     * Before Scheduled, the change model wants Authorize. From New the store first tries New -> Authorize (the
     * emergency model). Only when ServiceNow names that refusal as a change-model one does it attempt the other path,
     * New -> Assess -> Authorize (the normal model); any other refusal stops the approval. Assess goes to Authorize.
     * Each step is read back before the next.
     */
    private void stepToAuthorize(String sysId, String number, String current) {
        if ("new".equals(current)) {
            try {
                step(sysId, number, "authorize");
                return;
            } catch (ToolError e) {
                if (!ToolError.SN_FORBIDDEN.equals(e.code()) || !e.detail().startsWith(SnClient.STATE_MODEL_REFUSAL)) {
                    throw e;
                }
                LOG.info("change model refused New -> Authorize for " + number + "; attempting New -> Assess -> Authorize");
            }
            step(sysId, number, "assess");
            step(sysId, number, "authorize");
        } else if ("assess".equals(current)) {
            step(sysId, number, "authorize");
        }
    }

    private void step(String sysId, String number, String state) {
        var body = client.body();
        body.put("state", state(state));
        client.patch(TABLE, sysId, body).orElseThrow(() -> ToolError.notFound("Change " + number));
        String got = client.get(TABLE, sysId, "state").map(r -> r.value("state")).orElse(null);
        if (!state(state).equals(got)) {
            throw new ToolError(ToolError.WRITE_NOT_CONFIRMED, "Change " + number + " did not read back as state "
                    + state + " after that step (it reads " + (got == null ? "nothing" : maps.toContract(SnMaps.CHANGE_STATE, got)) + ")");
        }
    }

    @Override
    public Optional<String> approvalPrerequisiteWarning(Change created) {
        Optional<String> group;
        try {
            group = client.get(TABLE, created.sysId(), "assignment_group")
                    .map(r -> r.value("assignment_group")).filter(g -> g != null && !g.isBlank());
        } catch (ToolError e) {   // advisory only: the change is created whatever this read does
            return Optional.of("Change " + created.number() + " was created, but its assignment group could not be"
                    + " checked. If it has none, the instance may refuse to approve it until a change manager sets one.");
        }
        if (group.isPresent()) {
            return Optional.empty();
        }
        String why = client.settings().changeGroup()
                .map(g -> "the assignment group '" + g + "' was not found in ServiceNow")
                .orElse("no assignment group is configured");
        return Optional.of("Change " + created.number() + " has no assignment group (" + why + "). The instance may "
                + "refuse to approve it until a change manager sets one in ServiceNow.");
    }

    /** sys_id of the configured assignment group; empty (and logged) when it is not set or not found. */
    private Optional<String> assignmentGroup() {
        Optional<String> name = client.settings().changeGroup();
        if (name.isEmpty()) {
            return Optional.empty();
        }
        Optional<String> id = client.list("sys_user_group", QueryEncoder.query().eq("name", name.get()), "sys_id", 1, 0)
                .rows().stream().map(r -> r.value("sys_id")).findFirst();
        if (id.isEmpty()) {
            LOG.warning("assignment group '" + name.get() + "' not found: the new change has none");
        }
        return id;
    }

    @Override
    public Optional<Change> appendWorkNote(String number, String text) {
        Optional<SnRow> row = SnRefs.byNumber(client, TABLE, number, FIELDS);
        if (row.isEmpty()) {
            return Optional.empty();
        }
        String sysId = guard(row.get(), number);
        var body = client.body();
        body.put("work_notes", text);
        client.patch(TABLE, sysId, body).orElseThrow(() -> ToolError.notFound("Change " + number));
        return Optional.of(map(row.get(), List.of(), List.of()));
    }

    @Override
    public Optional<List<Approval>> listApprovals(String number) {
        return SnRefs.demoByNumber(client, TABLE, number, "sys_id").map(r -> approvals(r.value("sys_id")));
    }

    /**
     * Records an approval as the approval test is expected to show [ASSUMED until the human's test]: a waiting
     * row of the change is set to approved; with no waiting row (no approval engine ran) a row is added for the
     * approver's user, if the instance has one.
     */
    @Override
    public Optional<Change> addApproval(String number, Approval approval) {
        Optional<SnRow> row = SnRefs.byNumber(client, TABLE, number, "sys_id,correlation_id");
        if (row.isEmpty()) {
            return Optional.empty();
        }
        String sysId = guard(row.get(), number);
        String target = approval(approval.state());
        List<SnRow> waiting = client.list(APPROVALS, QueryEncoder.query().eq("sysapproval", sysId)
                .eq("state", approval("requested")).orderBy("sys_created_on"), "sys_id", 1, 0).rows();
        String approvalId;
        if (!waiting.isEmpty()) {
            approvalId = waiting.get(0).value("sys_id");
            var body = client.body();
            body.put("state", target);
            client.patch(APPROVALS, approvalId, body).orElseThrow(() -> ToolError.notFound("Approval of " + number));
        } else {
            var body = client.body();
            body.put("sysapproval", sysId);
            body.put("state", target);
            SnRefs.userSysId(client, approval.approver()).ifPresent(u -> body.put("approver", u));
            approvalId = client.create(APPROVALS, body).value("sys_id");
        }
        SnRow back = client.get(APPROVALS, approvalId, "sys_id,state")
                .orElseThrow(() -> new ToolError(ToolError.WRITE_NOT_CONFIRMED, "The approval of " + number
                        + " could not be read back"));
        if (!target.equals(back.value("state"))) {
            throw new ToolError(ToolError.WRITE_NOT_CONFIRMED, "The approval of " + number + " did not read back as "
                    + approval.state());
        }
        return get(number);
    }

    private List<Approval> approvals(String sysId) {
        List<Approval> out = new ArrayList<>();
        client.listAll(APPROVALS, QueryEncoder.query().eq("sysapproval", sysId).orderBy("sys_created_on"),
                "approver,state", SnSettings.MAX_PAGE).rows().forEach(a -> {
                    String who = a.display("approver");
                    out.add(new Approval(who == null ? "unknown" : who,
                            maps.toContract(SnMaps.APPROVAL_STATE, a.value("state"))));
                });
        return out;
    }

    private String guard(SnRow row, String number) {
        TagGuard.check(row, client.settings().tag(), "Change " + number);
        return row.value("sys_id");
    }

    private String state(String word) {
        return maps.toInstance(SnMaps.CHANGE_STATE, word);
    }

    private String approval(String word) {
        return maps.toInstance(SnMaps.APPROVAL_STATE, word);
    }

    private Change map(SnRow r, List<Approval> approvals, List<Note> notes) {
        Instant requested = r.time("requested_by_date");
        if (requested == null) {
            requested = r.time("sys_created_on");
        }
        String backout = r.value("backout_plan");
        Matcher m = backout == null ? null : ROLLBACK.matcher(backout);
        return new Change(r.value("number"), r.value("number"), r.value("sys_id"), r.value("short_description"),
                r.value("description"), r.value("type"), maps.toContract(SnMaps.CHANGE_STATE, r.value("state")),
                maps.toContract(SnMaps.APPROVAL_STATE, r.value("approval")), r.display("cmdb_ci"),
                r.time("start_date"), r.time("end_date"), requested, r.display("parent"),
                m != null && m.find() ? m.group(1) : null, approvals, notes);
    }
}
