package com.brightline.itsm.common.model;

/** A CMDB relationship (ServiceNow table cmdb_rel_ci): {@code parent} depends on {@code child}. */
public record Relation(String key, String parent, String child, String type) {
}
