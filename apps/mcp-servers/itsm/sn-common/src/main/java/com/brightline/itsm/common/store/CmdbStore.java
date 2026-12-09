package com.brightline.itsm.common.store;

import java.util.List;
import java.util.Optional;

import com.brightline.itsm.common.model.Ci;
import com.brightline.itsm.common.model.Relation;

/** The CMDB operations the sn-cmdb tools need. */
public interface CmdbStore {

    /** A CI by name (case-insensitive) or by sys_id. */
    Optional<Ci> findCi(String nameOrSysId);

    /** One hop: rows where {@code parent} is the CI (what it depends on). */
    List<Relation> relationsWithParent(String ciName);

    /** One hop: rows where {@code child} is the CI (what depends on it). */
    List<Relation> relationsWithChild(String ciName);
}
