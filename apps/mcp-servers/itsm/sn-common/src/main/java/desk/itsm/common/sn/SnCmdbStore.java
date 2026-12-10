package desk.itsm.common.sn;

import java.util.List;
import java.util.Optional;
import java.util.regex.Pattern;

import desk.itsm.common.model.Ci;
import desk.itsm.common.model.Relation;
import desk.itsm.common.store.CmdbStore;

/**
 * The CMDB through the Table API: CIs from {@code cmdb_ci}, relationships from {@code cmdb_rel_ci}. "Parent depends
 * on child" [UNVERIFIED: direction of "Depends on" on the instance]. The tool asks for parent and child rows
 * separately, so the guide's {@code parent=X^ORchild=X} becomes two queries. {@code owned_by} shows its display
 * value.
 */
public final class SnCmdbStore implements CmdbStore {

    static final String RELATIONS = "cmdb_rel_ci";
    static final String CI_FIELDS = "sys_id,name,sys_class_name,operational_status,owned_by";
    private static final Pattern SYS_ID = Pattern.compile("[0-9a-f]{32}");

    private final SnClient client;
    private final SnMaps maps;

    public SnCmdbStore(SnClient client) {
        this.client = client;
        this.maps = client.settings().maps();
    }

    @Override
    public Optional<Ci> findCi(String nameOrSysId) {
        if (SYS_ID.matcher(nameOrSysId).matches()) {
            Optional<SnRow> byId = client.get(SnRefs.CI_TABLE, nameOrSysId, CI_FIELDS);
            if (byId.isPresent()) {
                return byId.map(this::map);
            }
        }
        return client.list(SnRefs.CI_TABLE, QueryEncoder.query().eq("name", nameOrSysId).orderBy("sys_created_on"),
                CI_FIELDS, 1, 0).rows().stream().findFirst().map(this::map);
    }

    @Override
    public List<Relation> relationsWithParent(String ciName) {
        return relations("parent", ciName);
    }

    @Override
    public List<Relation> relationsWithChild(String ciName) {
        return relations("child", ciName);
    }

    private List<Relation> relations(String side, String ciName) {
        Optional<String> ci = SnRefs.ciSysId(client, ciName);
        if (ci.isEmpty()) {
            return List.of();
        }
        return client.listAll(RELATIONS, QueryEncoder.query().eq(side, ci.get()), "sys_id,parent,child,type",
                SnSettings.MAX_PAGE).rows().stream()
                .map(r -> new Relation(r.value("sys_id"), r.display("parent"), r.display("child"), r.display("type")))
                .toList();
    }

    private Ci map(SnRow r) {
        return new Ci(r.value("name"), r.value("sys_id"), r.value("name"), r.value("sys_class_name"),
                maps.toContract(SnMaps.CI_STATUS, r.value("operational_status")), r.display("owned_by"));
    }
}
