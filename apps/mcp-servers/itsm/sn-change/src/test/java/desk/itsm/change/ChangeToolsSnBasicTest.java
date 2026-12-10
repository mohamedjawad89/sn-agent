package desk.itsm.change;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.TestProfile;

import desk.itsm.mock.ServiceNowProfile;

/** Every {@link ChangeToolsTest} test again, against the ServiceNow store with the basic-authentication fallback. */
@QuarkusTest
@TestProfile(ServiceNowProfile.Basic.class)
class ChangeToolsSnBasicTest extends ChangeToolsTest {
}
