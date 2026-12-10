package desk.itsm.cmdb;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.TestProfile;

import desk.itsm.mock.ServiceNowProfile;

/** Every {@link CmdbToolsTest} test again, against the ServiceNow store (OAuth client credentials) and the Table API mock. */
@QuarkusTest
@TestProfile(ServiceNowProfile.class)
class CmdbToolsSnTest extends CmdbToolsTest {
}
