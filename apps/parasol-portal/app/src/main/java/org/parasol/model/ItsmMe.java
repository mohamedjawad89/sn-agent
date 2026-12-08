package org.parasol.model;

import java.util.List;

/** {@code GET /api/itsm/me}: the signed-in person for the top bar and the profile. */
public record ItsmMe(String username, String name, List<String> groups, String role, boolean isChangeManager) {
}
