package desk.itsm.common.sn;

import java.util.ArrayList;
import java.util.Comparator;
import java.util.List;
import java.util.Optional;

import desk.itsm.common.TextMatch;
import desk.itsm.common.ToolError;
import desk.itsm.common.model.Incident;
import desk.itsm.common.store.IncidentStore;
import desk.itsm.common.store.Page;

/**
 * Incidents in ServiceNow (table {@code incident}). Field mapping [UNVERIFIED until the instance confirms]:
 * {@code cmdb_ci} reference to the CI (name shown), {@code rfc} the related change (number shown),
 * {@code correlation_id} the demo tag (reads see tagged records only; writes refuse untagged ones), priority derived by the instance from {@code impact} and {@code urgency}.
 * Work notes are read from {@code sys_journal_field} and written by PATCH {@code work_notes}.
 */
public final class SnIncidentStore implements IncidentStore {

    static final String TABLE = "incident";
    static final String FIELDS = "sys_id,number,short_description,description,priority,state,cmdb_ci,opened_at,rfc,"
            + "close_code,close_notes,correlation_id";

    private final SnClient client;
    private final SnMaps maps;
    private volatile String defaultCaller;

    public SnIncidentStore(SnClient client) {
        this.client = client;
        this.maps = client.settings().maps();
    }

    @Override
    public Page<Incident> search(Query q) {
        QueryEncoder query = SnRefs.demo(client);
        if (q.priority() != null) {
            query.eq("priority", q.priority().toString());
        }
        if ("open".equals(q.state())) {
            query.notIn("state", List.of(state("resolved"), state("closed"), state("cancelled")));
        } else if ("resolved".equals(q.state())) {
            query.eq("state", state("resolved"));
        }
        if (q.service() != null) {
            Optional<String> ci = SnRefs.ciSysId(client, q.service());
            if (ci.isEmpty()) {
                return new Page<>(List.of(), 0);
            }
            query.eq("cmdb_ci", ci.get());
        }
        query.orderBy("priority").orderByDesc("opened_at").orderBy("number");
        List<String> words = TextMatch.words(q.text());
        if (words.isEmpty()) {
            SnClient.Page p = client.list(TABLE, query, FIELDS, q.limit(), 0);
            return new Page<>(sorted(p.rows().stream().map(r -> map(r, List.of())).toList()), p.total());
        }
        // Text matches short description and description: no OR in our queries, so the match runs here.
        List<Incident> hits = new ArrayList<>();
        for (SnRow r : client.listAll(TABLE, query, FIELDS, SnRefs.SCAN_ROWS).rows()) {
            if (TextMatch.score(words, r.value("short_description"), r.value("description")) > 0) {
                hits.add(map(r, List.of()));
            }
        }
        List<Incident> all = sorted(hits);
        return new Page<>(all.subList(0, Math.min(q.limit(), all.size())), all.size());
    }

    @Override
    public Optional<Incident> get(String number) {
        return SnRefs.demoByNumber(client, TABLE, number, FIELDS)
                .map(r -> map(r, SnRefs.workNotes(client, r.value("sys_id"))));
    }

    @Override
    public Incident create(NewIncident n) {
        String[] iu = maps.impactUrgency(n.priority());
        var body = client.body();
        body.put("short_description", n.shortDescription());
        body.put("description", n.description());
        body.put("impact", iu[0]);
        body.put("urgency", iu[1]);
        body.put("correlation_id", client.settings().tag());
        callerId().ifPresent(c -> body.put("caller_id", c));
        SnRefs.ciSysId(client, n.service()).ifPresent(ci -> body.put("cmdb_ci", ci));
        if (n.relatedChange() != null) {
            SnRefs.demoByNumber(client, SnChangeStore.TABLE, n.relatedChange(), "sys_id")
                    .ifPresent(c -> body.put("rfc", c.value("sys_id")));
        }
        SnRow created = client.create(TABLE, body);
        String sysId = created.value("sys_id");
        SnRow back = client.get(TABLE, sysId, FIELDS)
                .orElseThrow(() -> new ToolError(ToolError.WRITE_NOT_CONFIRMED, "The new incident could not be read back"));
        if (!client.settings().tag().equals(back.value("correlation_id"))
                || !Integer.toString(n.priority()).equals(back.value("priority"))) {
            throw new ToolError(ToolError.WRITE_NOT_CONFIRMED, "Incident " + back.value("number")
                    + " was created but its priority or tag did not read back as written");
        }
        return map(back, List.of());
    }

    @Override
    public Optional<Incident> updateState(String number, String state, String closeCode, String closeNotes) {
        Optional<SnRow> row = SnRefs.byNumber(client, TABLE, number, "sys_id,correlation_id");
        if (row.isEmpty()) {
            return Optional.empty();
        }
        String sysId = guard(row.get(), number);
        var body = client.body();
        body.put("state", state(state));
        if (closeCode != null) {
            body.put("close_code", maps.toInstance(SnMaps.CLOSE_CODE, closeCode));
        }
        if (closeNotes != null) {
            body.put("close_notes", closeNotes);
        }
        client.patch(TABLE, sysId, body).orElseThrow(() -> ToolError.notFound("Incident " + number));
        SnRow back = client.get(TABLE, sysId, FIELDS).orElseThrow(() -> ToolError.notFound("Incident " + number));
        if (!state(state).equals(back.value("state"))
                || closeCode != null && !maps.toInstance(SnMaps.CLOSE_CODE, closeCode).equals(back.value("close_code"))) {
            throw new ToolError(ToolError.WRITE_NOT_CONFIRMED, "Incident " + number + " did not read back as " + state);
        }
        return Optional.of(map(back, List.of()));
    }

    @Override
    public Optional<Incident> appendWorkNote(String number, String text) {
        Optional<SnRow> row = SnRefs.byNumber(client, TABLE, number, FIELDS);
        if (row.isEmpty()) {
            return Optional.empty();
        }
        String sysId = guard(row.get(), number);
        var body = client.body();
        body.put("work_notes", text);
        client.patch(TABLE, sysId, body).orElseThrow(() -> ToolError.notFound("Incident " + number));
        return Optional.of(map(row.get(), List.of()));
    }

    private String guard(SnRow row, String number) {
        TagGuard.check(row, client.settings().tag(), "Incident " + number);
        return row.value("sys_id");
    }

    private Optional<String> callerId() {
        if (client.settings().callerId().isPresent()) {
            return client.settings().callerId();
        }
        if (defaultCaller == null) {
            defaultCaller = SnRefs.userSysId(client, SnSeedNames.CALLER).orElse("");
        }
        return defaultCaller.isEmpty() ? Optional.empty() : Optional.of(defaultCaller);
    }

    private String state(String word) {
        return maps.toInstance(SnMaps.INCIDENT_STATE, word);
    }

    private Incident map(SnRow r, List<desk.itsm.common.model.Note> notes) {
        int priority;
        try {
            priority = Integer.parseInt(r.value("priority"));
        } catch (RuntimeException e) {
            priority = 5;
        }
        return new Incident(r.value("number"), r.value("number"), r.value("sys_id"), r.value("short_description"),
                r.value("description"), priority, maps.toContract(SnMaps.INCIDENT_STATE, r.value("state")),
                r.display("cmdb_ci"), r.time("opened_at"), r.display("rfc"),
                maps.toContract(SnMaps.CLOSE_CODE, r.value("close_code")), r.value("close_notes"), notes);
    }

    private static List<Incident> sorted(List<Incident> in) {
        List<Incident> out = new ArrayList<>(in);
        out.sort(Comparator.comparingInt(Incident::priority)
                .thenComparing(Incident::openedAt, Comparator.nullsLast(Comparator.reverseOrder()))
                .thenComparing(Incident::number));
        return out;
    }
}
