/* The seven controls the secured side adds, each with what it does, its limit and the claims behind it. */
var CD = window.CD = window.CD || {};

CD.controlsTitle = "Seven controls";
CD.controlsLede = "What the secured side adds around the same assistant. Each control says where it stops; "
  + "a configured control is proven in code, which is not proof that a deployment enforces it.";

CD.controls = [
  { id: "network", title: "Network boundaries",
    what: "The secured tool servers accept traffic from the MCP gateway pods and from namespace mcp-system only.",
    limit: "Two sources are allowed, one of them a whole namespace. It is not isolation of every workload.",
    claims: ["k-network"] },
  { id: "identity", title: "Person and agent identity",
    what: "Each turn the agent exchanges the person's session token for one naming both the person and the agent. If the exchange fails, no bearer token is sent. Calls with no signed-in person, such as startup tool discovery, use the agent's own service identity.",
    limit: "The exact audience of the exchanged token in a deployment is not verified. No token content is shown here.",
    claims: ["k-identity", "k-identity-aud", "b-button"] },
  { id: "authz", title: "Tool authorization",
    what: "Three separate rules: the tools a virtual server lists, the gateway's decision per call, and the tool server's own state rules. The gateway stamps the person and the agent on every allowed call.",
    limit: "The Approve button still acts through the agent's identity; it is not a direct call with the person's token.",
    claims: ["k-authz", "gw-tool-check", "k-caller", "b-no-approve", "b-ceiling", "c-broker"] },
  { id: "content", title: "Content checks",
    what: "Different checks at different hops: the person's message is checked before the model, incident results at the gateway, and the answer against the turn's tool calls.",
    limit: "Only incident results get the result check. The answer check matches patterns. None of them is a guarantee.",
    claims: ["c-input-rails", "c-result-check", "c-result-scope", "c-answer-check", "c-no-guarantee"] },
  { id: "model", title: "Model access",
    what: "The secured portal reaches the model through the guardrails proxy, with a staff or a contractor key chosen per person.",
    limit: "What the model service enforces for budgets and subscriptions is not verified, so it is not demonstrated.",
    claims: ["k-model", "k-model-budget"] },
  { id: "signing", title: "Delivery and signing",
    what: "A pipeline builds the portal image; an admission policy template accepts only images signed by the pipeline. The desk's release script re-checks the signature before promotion.",
    limit: "A policy definition is not proof of live admission. The desk release is a bypass: no evaluation of these scenes gates it.",
    claims: ["k-signing", "k-signing-live", "e-deploy"] },
  { id: "trace", title: "Trace and attribution",
    what: "Work notes name the person and the agent; desk API answers carry a trace id; the trace records who acted through which agent.",
    limit: "Trace links and work notes live in different places. Nothing joins them into one tamper-proof audit record.",
    claims: ["worknote", "k-trace", "k-trace-join"] }
];
