package com.brightline.itsm.common.model;

/** A service or configuration item (ServiceNow table cmdb_ci_service). */
public record Ci(String key, String sysId, String name, String sysClassName, String operationalStatus,
        String ownedBy) {
}
