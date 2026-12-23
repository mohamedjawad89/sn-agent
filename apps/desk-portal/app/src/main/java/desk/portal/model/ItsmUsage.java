package desk.portal.model;

/** {@code GET /api/itsm/me/usage}: assistant use since the portal started ({@code since}, ISO UTC). */
public record ItsmUsage(long requests, long tokens, String since) {
}
