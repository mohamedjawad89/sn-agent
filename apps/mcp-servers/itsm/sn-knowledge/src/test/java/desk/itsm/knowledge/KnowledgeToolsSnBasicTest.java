package desk.itsm.knowledge;

import io.quarkus.test.junit.QuarkusTest;
import io.quarkus.test.junit.TestProfile;

import desk.itsm.mock.ServiceNowProfile;

/** Every {@link KnowledgeToolsTest} test again, against the ServiceNow store with the basic-authentication fallback. */
@QuarkusTest
@TestProfile(ServiceNowProfile.Basic.class)
class KnowledgeToolsSnBasicTest extends KnowledgeToolsTest {
}
