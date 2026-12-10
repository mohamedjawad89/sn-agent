package desk.itsm.cmdb;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.TestProfile;

import desk.itsm.mock.ServiceNowProfile;

/** Every {@link CmdbToolsTest} test again, against the ServiceNow store with the basic-authentication fallback. */
@QuarkusTest
@TestProfile(ServiceNowProfile.Basic.class)
class CmdbToolsSnBasicTest extends CmdbToolsTest {
}
