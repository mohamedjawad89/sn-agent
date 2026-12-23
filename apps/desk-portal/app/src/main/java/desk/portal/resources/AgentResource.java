package desk.portal.resources;

import java.util.UUID;

import desk.portal.ai.AgentService;

import io.quarkus.security.Authenticated;
import io.quarkus.security.identity.SecurityIdentity;
import io.smallrye.common.annotation.Blocking;
import jakarta.inject.Inject;
import jakarta.ws.rs.Consumes;
import jakarta.ws.rs.POST;
import jakarta.ws.rs.Path;
import jakarta.ws.rs.Produces;
import jakarta.ws.rs.core.MediaType;
import jakarta.ws.rs.core.Response;

/**
 * REST surface for the portal's assistant, kept for scripts and tests (the audience uses the chat
 * WebSocket). {@code POST /agent/ask} needs a signed-in user: the scripts send that user's token in an
 * {@code Authorization: Bearer <token>} header (scripts/itsm-smoke.sh, scripts/evidence/itsm-lib.sh).
 * {@link desk.portal.ai.CallerIdentity} captures the token and forwards it to the MCP gateway; the free
 * environment sends no token on to the tools.
 */
@Path("/agent")
@Produces(MediaType.APPLICATION_JSON)
@Consumes(MediaType.APPLICATION_JSON)
public class AgentResource {

    @Inject
    AgentService agent;

    @Inject
    SecurityIdentity identity;

    @POST
    @Path("/ask")
    @Authenticated
    @Blocking
    public Response ask(AskRequest request) {
        if (request == null || request.question() == null || request.question().isBlank()) {
            return Response.status(Response.Status.BAD_REQUEST)
                    .entity(new ErrorBody("question is required")).build();
        }
        AgentService.AgentAnswer answer = agent.answer(UUID.randomUUID().toString(), request.question(), null);
        if (answer.error() != null) {
            return Response.status(Response.Status.BAD_GATEWAY).entity(answer).build();
        }
        return Response.ok(answer).build();
    }

    public record AskRequest(String question) {
    }

    public record ErrorBody(String error) {
    }
}
