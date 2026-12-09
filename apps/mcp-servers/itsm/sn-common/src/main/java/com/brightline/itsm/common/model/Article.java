package com.brightline.itsm.common.model;

/** A knowledge article (ServiceNow table kb_knowledge). Only {@code published} articles are searchable. */
public record Article(String key, String number, String sysId, String shortDescription, String text,
        String kbCategory, String workflowState) {

    public boolean isPublished() {
        return "published".equals(workflowState);
    }
}
