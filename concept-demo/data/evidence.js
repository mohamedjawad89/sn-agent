/*
 * One approval followed back: omar's approval of seeded CHG0030014, link by link. Each link says what the code
 * provides; joinClaims say whether this link is tied to the one before it for that historical approval. Examples are
 * illustrative placeholders, never real identifiers.
 */
var CD = window.CD = window.CD || {};

CD.chainTitle = "One approval followed back";
CD.chainLede = "omar's approval of CHG0030014, reported as HTTP 200 on 2026-12-15, traced back link by link. "
  + "Solid joins are proven in code; dotted joins need evidence that is not available in the evidence reviewed. The separate runs are not stitched into one trace.";

CD.chain = [
  { id: "decision", title: "Decision",
    what: "omar confirms Approve. The portal posts to the desk API, which calls approve_change over MCP and answers with the change and a trace id.",
    example: "POST /api/itsm/changes/CHG0030014/approve -> 200 { approval: approved, approvedBy: omar, traceId: <trace id> }",
    claims: ["e-decision", "b-seeded-200"] },
  { id: "identity", title: "Identity",
    what: "The desk API acts with omar's session; the agent exchanges it for a token naming omar and the agent, and the gateway checks both.",
    example: "caller: user=omar agent=desk-assistant (no token is shown or kept)",
    gap: "No token from that run is available in the evidence reviewed, so its exact claims are not known.",
    claims: ["k-identity", "b-button"], joinClaims: ["k-identity-aud"] },
  { id: "permission", title: "Permission",
    what: "The gateway allows tool:approve_change for omar, a change manager, through an approved agent whose ceiling includes the tool.",
    gap: "No gateway decision record joined to the 200 is available in the evidence reviewed.",
    claims: ["gw-tool-check", "b-ceiling", "roles", "k-caller"], joinClaims: ["b-seeded-join"] },
  { id: "write", title: "Business write",
    what: "approve_change writes state and approval and reads them back, then adds an approval record and a work note naming omar.",
    gap: "The steps are not atomic: if a later step fails, an earlier write stays and the work note may be missing.",
    claims: ["e-write", "worknote", "e-atomic"] },
  { id: "trace", title: "Trace",
    what: "The desk API answer carries the trace id, and the trace records who acted through which agent.",
    example: "traceId: <trace id> (illustrative)",
    gap: "The work note holds no trace id; matching the note to the trace and the gateway decision is manual.",
    claims: ["k-trace"], joinClaims: ["k-trace-join"] },
  { id: "deploy", title: "Deployment",
    what: "The portal image is built by the pipeline, signed, re-checked by the release script and promoted by digest.",
    example: "image: parasol-portal@sha256:<digest> (illustrative)",
    gap: "Which digest served that request, and its admission event, need deployment evidence that is not available in the evidence reviewed. Signing does not prove the model is safe.",
    claims: ["e-deploy", "k-signing"], joinClaims: ["k-signing-live", "e-deploy-join"] }
];
