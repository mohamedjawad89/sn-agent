package com.brightline.itsm.common.model;

/** One approval row of a change (ServiceNow: sysapproval_approver). */
public record Approval(String approver, String state) {
}
