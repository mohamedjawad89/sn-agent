package desk.itsm.incident;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.TestProfile;

import desk.itsm.mock.ServiceNowProfile;

/** Every {@link IncidentToolsTest} test again, against the ServiceNow store with the basic-authentication fallback. */
@QuarkusTest
@TestProfile(ServiceNowProfile.Basic.class)
class IncidentToolsSnBasicTest extends IncidentToolsTest {
}
