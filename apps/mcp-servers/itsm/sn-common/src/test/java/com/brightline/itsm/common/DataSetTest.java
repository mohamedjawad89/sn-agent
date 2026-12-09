package com.brightline.itsm.common;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNotEquals;
import static org.junit.jupiter.api.Assertions.assertThrows;
import static org.junit.jupiter.api.Assertions.assertTrue;

import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Instant;
import java.util.Optional;

import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.io.TempDir;
import com.brightline.itsm.common.data.DataSet;
import com.brightline.itsm.common.model.Change;
import com.brightline.itsm.common.model.Incident;

class DataSetTest {

    @Test
    void loadsOnlyTheNamedFilesAndResolvesTimes() {
        DataSet d = Fixture.loader().load(DataSet.INCIDENTS);
        Incident a = d.incidents().get(0);
        assertEquals("INC0000001", a.number());
        assertEquals(Fixture.NOW.minusSeconds(30 * 60), a.openedAt());
        assertEquals(Fixture.NOW.minusSeconds(25 * 60), a.workNotes().get(0).at());
        assertThrows(IllegalStateException.class, d::changes);   // not loaded
    }

    @Test
    void changesKeepEmptyTimesAndApprovals() {
        Change b = Fixture.loader().load(DataSet.CHANGES).changes().get(1);
        assertEquals(null, b.startDate());
        assertEquals(Fixture.NOW.minusSeconds(3 * 3600), b.recentAt());
        Change a = Fixture.loader().load(DataSet.CHANGES).changes().get(0);
        assertEquals("chris", a.approvals().get(0).approver());
    }

    @Test
    void sysIdIsStableAndShapedLikeServiceNow() {
        assertEquals(DataSet.sysId("inc-a"), DataSet.sysId("inc-a"));
        assertNotEquals(DataSet.sysId("inc-a"), DataSet.sysId("inc-b"));
        assertTrue(DataSet.sysId("inc-a").matches("[0-9a-f]{32}"));
        assertEquals(DataSet.sysId("inc-a"), Fixture.loader().load(DataSet.INCIDENTS).incidents().get(0).sysId());
    }

    @Test
    void stableKeysResolveToRecords() {
        DataSet d = Fixture.loader().load(DataSet.CHANGES);
        assertEquals("CHG0000002", d.byKey(DataSet.CHANGES, "chg-b").orElseThrow().path("number").asText());
        assertTrue(d.byKey(DataSet.CHANGES, "nope").isEmpty());
    }

    @Test
    void duplicateKeysAndMissingFieldsAreRefused(@TempDir Path dir) throws Exception {
        Files.writeString(dir.resolve(DataSet.RELATIONS),
                "[{\"key\":\"r\",\"parent\":\"a\",\"child\":\"b\",\"type\":\"t\"},"
                        + "{\"key\":\"r\",\"parent\":\"a\",\"child\":\"c\",\"type\":\"t\"}]");
        Files.writeString(dir.resolve(DataSet.HEALTH), "[{\"key\":\"h\",\"status\":\"up\"}]");
        DataSet d = DataSet.load(Optional.of(dir), Instant.EPOCH, DataSet.RELATIONS, DataSet.HEALTH);
        assertTrue(assertThrows(IllegalStateException.class, d::relations).getMessage().contains("duplicate key r"));
        assertTrue(assertThrows(IllegalStateException.class, d::health).getMessage().contains("missing name"));
    }
}
