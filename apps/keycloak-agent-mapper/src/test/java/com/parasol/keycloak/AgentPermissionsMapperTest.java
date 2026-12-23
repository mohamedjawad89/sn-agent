package com.parasol.keycloak;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertFalse;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.util.List;
import java.util.Map;
import java.util.Set;
import java.util.function.Predicate;

import org.junit.jupiter.api.Test;

import com.parasol.keycloak.AgentPermissionsMapper.ToolRole;

/** The six live checks of the agent mapper, on its pure decision logic (owner rights ∩ ceiling ∩ ticks, fail closed). */
class AgentPermissionsMapperTest {

    static final String CHANGE = "itsm-secured/sn-change";
    static final String INCIDENT = "itsm-secured/sn-incident";
    static final ToolRole GET_CHANGE = new ToolRole(CHANGE, "tool:get_change");
    static final ToolRole START = new ToolRole(CHANGE, "tool:start_change_implementation");
    static final ToolRole APPROVE_CHANGE = new ToolRole(CHANGE, "tool:approve_change");
    static final ToolRole GET_INCIDENT = new ToolRole(INCIDENT, "tool:get_incident");

    /** The ceiling an admin set: everything but approve_change. */
    static final List<ToolRole> CEILING = List.of(GET_CHANGE, START, GET_INCIDENT);
    /** What the owner holds today (through their group), approve_change included. */
    static final Set<ToolRole> OWNER_HOLDS = Set.of(GET_CHANGE, START, GET_INCIDENT, APPROVE_CHANGE);
    static final List<String> ALL_TICKS = List.of("get_change", "start_change_implementation", "get_incident", "approve_change");

    static Map<String, List<String>> tools(List<ToolRole> ceiling, Predicate<ToolRole> holds, List<String> ticks) {
        return AgentPermissionsMapper.effectiveTools(true, ceiling, holds, ticks);
    }

    @Test
    void check1BaselineGroupsToolRolesByServerAndLeavesOutWhatTheCeilingLacks() {
        assertEquals(Map.of(CHANGE, List.of("tool:get_change", "tool:start_change_implementation"), INCIDENT, List.of("tool:get_incident")),
                tools(CEILING, OWNER_HOLDS::contains, ALL_TICKS));
    }

    @Test
    void check2OwnerLosesARoleAndTheAgentLosesItToo() {
        assertEquals(Map.of(CHANGE, List.of("tool:get_change")),
                tools(CEILING, Set.of(GET_CHANGE, APPROVE_CHANGE)::contains, ALL_TICKS));
        assertEquals(Map.of(), tools(CEILING, r -> false, ALL_TICKS));
    }

    @Test
    void check3AdminNarrowsTheCeiling() {
        assertEquals(Map.of(CHANGE, List.of("tool:get_change")), tools(List.of(GET_CHANGE), OWNER_HOLDS::contains, ALL_TICKS));
        assertEquals(Map.of(), tools(List.of(), OWNER_HOLDS::contains, ALL_TICKS));
    }

    @Test
    void check4OwnerUnticksAToolAndNoTicksMeansNothing() {
        assertEquals(Map.of(CHANGE, List.of("tool:get_change"), INCIDENT, List.of("tool:get_incident")),
                tools(CEILING, OWNER_HOLDS::contains, List.of("get_change", "get_incident", "approve_change")));
        assertEquals(Map.of(), tools(CEILING, OWNER_HOLDS::contains, List.of()));
    }

    @Test
    void check5DisabledMissingOrNonHumanOwnerGrantsNothing() {
        assertFalse(AgentPermissionsMapper.ownerActive(true, false, false));   // disabled
        assertFalse(AgentPermissionsMapper.ownerActive(false, true, false));   // no such user
        assertFalse(AgentPermissionsMapper.ownerActive(true, true, true));     // another agent / service account
        assertTrue(AgentPermissionsMapper.ownerActive(true, true, false));
        assertEquals(Map.of(), AgentPermissionsMapper.effectiveTools(false, CEILING, OWNER_HOLDS::contains, ALL_TICKS));
    }

    @Test
    void check6OnlyAnAgentPrincipalWithAnAdminSetOwnerIsMapped() {
        assertTrue(AgentPermissionsMapper.isAgent(true, null, "omar"));     // service account of an agent client
        assertTrue(AgentPermissionsMapper.isAgent(false, "agent", "omar")); // user typed agent by an admin
        assertFalse(AgentPermissionsMapper.isAgent(false, null, "omar"));   // a person naming an owner
        assertFalse(AgentPermissionsMapper.isAgent(true, null, null));        // an agent without owner
        assertFalse(AgentPermissionsMapper.isAgent(true, null, ""));
    }
}
