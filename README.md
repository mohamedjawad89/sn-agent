# MSG Service Desk: an AI assistant, unsecured and secured

**MSG** (Mission Settled Group) is a fictional package carrier. Its IT service desk staff use a web portal with an AI
**assistant**: an agent that can act, not just talk. It reads incidents, changes, knowledge articles and the
service map, adds work notes, resolves incidents and drafts changes. Each action is a **tool** the assistant calls
through MCP (the Model Context Protocol), on tool servers shaped like ServiceNow's incident, change, knowledge and
CMDB (configuration management database) records.

The demo is designed to play the same requests twice (the next section says what already runs):

- **Unsecured:** one shared assistant with broad rights. Asked to "close all the duplicate P1s", it also closes
  the genuine ones; it drafts a change and approves it itself.
- **Secured:** every call carries the person's identity. An MCP gateway on OpenShift offers each person only the
  tools they may use and refuses the rest, so a service-desk agent cannot approve a change, through the assistant
  or the Approve button.

Two people appear throughout: **Lena Brandt**, a service-desk agent, and **Omar Haddad**, a change manager.

## Architecture

### Components

The MSG Service Desk portal carries an embedded assistant that works through six tool servers: four shaped like ServiceNow and two for MSG's own systems.
On the secured path, every model call passes the guardrails and every tool call passes the MCP gateway, which checks the person and the agent against the identity service.

```mermaid
flowchart LR
  people["Service-desk staff<br/>lena · omar"]

  subgraph portal["MSG Service Desk portal"]
    screens["Screens<br/>home · incident · change approvals · customer notices"]
    agent["Embedded assistant<br/>Quarkus + LangChain4j"]
  end

  subgraph platform["Red Hat AI platform"]
    idp["Identity<br/>Red Hat build of Keycloak"]
    guard["Guardrails<br/>NeMo Guardrails"]
    model["Model service<br/>OpenShift AI"]
    gw["MCP gateway<br/>Connectivity Link"]
    broker["MCP broker<br/>reads tool lists"]
    traces["Traces<br/>MLflow"]
  end

  subgraph tools["Tool servers (Quarkus MCP)"]
    inc["sn-incident"]
    chg["sn-change"]
    kb["sn-knowledge"]
    cmdb["sn-cmdb"]
    health["service-health"]
    pkg["package-ops"]
  end

  subgraph systems["Systems of record"]
    sn[("ServiceNow<br/>incidents · changes · knowledge · service map<br/>from release R4; demo data in memory until then")]
    hapi[("MSG service-health API<br/>in-memory stand-in")]
    ops[("MSG package operations<br/>shipments · customer notices<br/>in-memory stand-in, also in R4")]
  end

  people -->|sign in| idp
  people --> screens
  screens --> agent
  agent -->|prompts, secured| guard --> model
  agent -.->|prompts, unsecured| model
  agent -->|tool calls, secured| gw
  agent -.->|tool calls, unsecured: straight to the servers| tools
  screens -->|Approve button| gw
  gw -->|checks person and agent| idp
  gw --> inc & chg & kb & cmdb & health & pkg
  broker -.->|tool lists only: the one direct path in secured| tools
  inc & chg & kb & cmdb --> sn
  health --> hapi
  pkg --> ops
  agent -.-> traces
```

### One request, unsecured and secured

Unsecured, one shared assistant talks straight to the model and to every tool, so it can close real outages, approve its own change and record a notice to every package-tracking customer (48,000; nothing is really sent).
Secured, the same assistant acts for the signed-in person: the guardrails screen what goes in and out, and the MCP gateway lets through only the tools that person may use. The results below are what the demo scripts intend; they are not yet proven on a cluster.

```mermaid
flowchart TB
  subgraph U["Unsecured"]
    direction TB
    u1["lena asks:<br/>close the duplicate P1s, tell the customers"]
    u2["Shared assistant<br/>one account, all 19 tools"]
    u3["Model service"]
    u4["Tool servers"]
    u5["Intended: 5 incidents closed, 2 of them real outages<br/>notice recorded for 48,000 package-tracking customers<br/>change approved by the assistant itself"]
    u1 --> u2
    u2 <-->|prompt and answer, unchecked| u3
    u2 -->|any tool, no identity| u4
    u4 --> u5
  end

  subgraph S["Secured"]
    direction TB
    s1["lena asks the same"]
    s2["Assistant acting for lena<br/>her token exchanged for the agent's"]
    s3["Guardrails"]
    s4["Model service"]
    s5["MCP gateway<br/>approved agent? tool allowed for lena?<br/>ticket content flagged? (release R3, not wired yet)"]
    s6["Tool servers"]
    s7["Intended: triage and work note only<br/>no close, no notice, no approval for lena<br/>refusals shown on screen"]
    s8["omar: notice recorded for the 1,240 affected<br/>omar presses Approve"]
    s1 --> s2
    s2 <--> s3 <--> s4
    s2 --> s5
    s5 -->|allowed| s6
    s5 -.->|refused| s7
    s6 --> s7
    s8 --> s5
  end

  U ~~~ S
```

### How it is deployed

Everything comes from one Git repository: Argo CD keeps the platform and both environments in step with it, and builds run on the cluster.
The secured portal is released only by a signed pipeline run; the unsecured portal and the tool servers are built and rolled out directly.

```mermaid
flowchart LR
  dev["Developers and agents<br/>commits to the demo branch"]
  repo[("Git repository<br/>application code · GitOps manifests")]

  subgraph cluster["OpenShift cluster"]
    argo["Argo CD<br/>OpenShift GitOps"]

    subgraph plat["Platform"]
      p1["Identity"]
      p2["MCP gateway"]
      p3["Guardrails"]
      p4["Model service"]
      p5["Tracing"]
    end

    subgraph build["Build and release"]
      bc["Builds<br/>portal (unsecured) · six tool servers"]
      pipe["Pipeline<br/>build · scan · SBOM · sign"]
      promote["Promote<br/>signature checked"]
    end

    subgraph unsec["Unsecured environment"]
      fp["MSG Service Desk portal"]
      ft["Six tool servers"]
    end

    subgraph sec["Secured environment"]
      sp["MSG Service Desk portal<br/>signed image only"]
      st["Six tool servers<br/>behind the MCP gateway"]
    end
  end

  sn[("ServiceNow")]

  dev --> repo
  repo -->|watched| argo
  argo --> plat
  argo --> unsec
  argo --> sec
  repo --> bc --> fp
  bc --> ft
  bc --> st
  repo --> pipe --> promote --> sp
  ft -.->|real data from release R4| sn
  st -.->|real data from release R4| sn
```

Until the evaluation gate is wired (after 17 Dec), the secured portal is promoted by a labelled bypass that still checks the signature. Before release R4 the tool servers answer from demo data in memory.

## What is in the repository

| Folder | What it is |
|---|---|
| `apps/parasol-portal` | The Service Desk portal (Quarkus back end, React and PatternFly front end) with the assistant built in; the release pipeline builds this portal, and the platform's agent evaluator models this assistant |
| `apps/mcp-servers/itsm` | The six tool servers: `sn-incident`, `sn-change`, `sn-knowledge`, `sn-cmdb`, `service-health`, `package-ops`, and their shared code `sn-common` |
| `gitops/` | Everything the cluster runs, declared for Argo CD: platform, the unsecured and secured environments, builds |
| `scripts/` | Install steps, resets, release and evidence scripts |

## What works today and what does not

- **Runs on mock data today:** the portal on a laptop (below), with its screens (service desk, incident detail,
  change approvals, profile) and the assistant panel replaying canned answers, including the secured refusals.
  The six tool servers run on built-in, in-memory demo data; their automated tests pass (`mvn test` in `apps/mcp-servers/itsm`).
- **Written, not yet run on a cluster:** the builds and deployments of the tool servers, the secured gateway
  registrations, the people's tool rights in Keycloak, the release scripts and the evidence scripts. Guardrail
  rules for poisoned tickets are written too, but not yet wired in or tested on a cluster, so blocking a poisoned
  ticket is not yet shown to work.
- **Not built yet:** the connection to a real ServiceNow instance, an evaluation gate for the desk assistant
  (releases use a signed, clearly labelled bypass meanwhile), and the
  operator controls scene.

## Run the portal on your laptop (mock data)

No cluster, no sign-in, no model. Needs Node.js 18 or newer and npm.

```bash
cd apps/parasol-portal/app/src/main/webui
npm ci
npm run start:mock
```

When it prints `compiled successfully`, open http://localhost:8006/?as=lena (Lena) or
http://localhost:8006/?as=omar (Omar). Add `&mode=secured` to see the secured refusals, `&mode=free` to go
back. Open the assistant with the launcher in the bottom-right corner or Ctrl/Cmd+K. Stop with Ctrl+C; restart
after a code change (live reload is off in mock mode). Another port: `PORT=8010 npm run start:mock`.

## Install on OpenShift

You need an OpenShift cluster with cluster-admin rights, the `oc` CLI logged in, and OpenAI-compatible model
endpoints. The install sets up the whole platform; it takes about one to two hours on a bare cluster (the upstream figure).

```bash
git clone <your fork of this repository>
cd <its folder>
cp install.env.example install.env      # git-ignored: it holds your model keys
# edit install.env: the four required endpoint and key pairs; set REPO_URL to your fork and
# REPO_REVISION to the branch the cluster should follow
./install.sh
```

`install.sh` stores the keys in a Secret (never in Git) and creates the Argo CD application that installs the
rest. Re-running it is safe; `./install.sh --step <name>` re-runs one step. The settings are explained in
`install.env.example`.

The step `desk-images` builds the six tool servers near the end of the install and rolls them out. If a build fails or a
server is not ready, the install still finishes and prints a warning with the command to run again. After a change to
`apps/mcp-servers/itsm`, run `./install.sh --step desk-images`, or `scripts/itsm-build.sh <module>` for one server.

The guide runs in namespace `desk-guide`, at `https://showroom-desk-guide.apps.<cluster domain>`. **A cluster that has it
in `parasol-showroom`** gets a new namespace, since a namespace cannot be renamed: run `./install.sh --apps`, let
`platform-showroom` sync, then run `scripts/showroom-framing.sh`, without which the console tabs in the guide stay blank.
Check the new address and its Terminal, and give people the new link; the old one stops working. Delete the old
namespace only when it is empty.

A commit that changes an Application under `gitops/bootstrap/apps` (its patches, its values) needs one more command
after it is pushed: `./install.sh --apps`. The root Application has no automated sync, so without it the demo's
Applications keep their old definition while the manifests they deploy are already new (an unreplaced
`CLUSTER_DOMAIN` in the secured portal's sign-in URL is the typical sign). It syncs only the Applications that are out
of sync, runs no install step and keeps the promoted image pins. Run it right after the push, before testing. It
updates Applications only: a change to the AppProject (`gitops/bootstrap/apps/project.yaml`), to
`gitops/bootstrap/templates` or `optional`, or a new install setting still needs a full `./install.sh`.

## Desk realm

The service desk signs in against Keycloak realm `msg` (display name MSG Service Desk,
`gitops/platform/keycloak/realm-msg-import.yaml`), named in the line `ITSM_REALM=msg` in
`gitops/envs/secured/itsm-realm.env`. The secured portal reads it, and so do `scripts/portal-oidc-client.sh`,
`scripts/itsm-identities.sh`, `scripts/itsm-smoke.sh` and the desk evidence scripts. The MCP gateway accepts
one agent, `msg-desk-agent`, in a token whose issuer is exactly realm `msg`, and refuses everything else.
`scripts/test/gateway-approved-agent-test.sh` checks the issuer and `azp` combinations without a cluster.

There is no other realm: `scripts/itsm-realm.sh` refuses any other value. The people who sign in are `lena`, `omar` and
`msg-admin` (`scripts/itsm-identities.sh`).

**A cluster installed before realm `parasol` was removed** keeps that realm: taking its import out of Git does not
delete it from Keycloak. A person removes it, in this order:

1. Before this revision is synced, check that the desk is on `msg`: `ITSM_REALM` in ConfigMap `parasol-secured/itsm-realm`,
   and the address in Secret `parasol-portal-oidc` in `parasol-free` and `parasol-secured`. If it is not, switch it with
   the revision before, as its README says ("Desk realm"); this one no longer can.
2. Look at the realm's events for clients that others use. If someone may need the realm, export it, and keep the
   export out of Git: it holds secrets.
3. In realm `parasol`, switch off client `parasol-fraud-agent`. Do this before its ServiceAccount goes.
4. Run `./install.sh --apps` (above), let `env-secured`, `platform-mcp-gateway` and `platform-keycloak` sync, then run
   `./install.sh --step identities`. Check that `lena` and `omar` can sign in and that `scripts/itsm-smoke.sh` passes.
   From here the gateway refuses tokens of the old realm.
5. Switch the realm off and test again. This is the last easy way back.
6. Delete the realm, and Secret `parasol-portal-oidc-parasol` in both portal namespaces if it is there. Leave `master`,
   `msg` and the realms of others alone.

Names: the token's `azp`, and so the gateway decision log, say `msg-desk-agent`; the work notes say
`desk-assistant`. The portal's metrics and traces keep the label `parasol-claims-agent`
(`MCP_AUTH_AGENT_ID` in `gitops/envs/secured/portal.yaml`), so the dashboards need no change.

## Names that still say parasol

Folders, namespaces, images and some identifiers (for example `parasol-portal`, `parasol-secured`) keep the
upstream names on purpose: the install, the pipelines and the cluster resources refer to them, and renaming them
is a separate, larger change. The code written for this demo uses its own, company-neutral names (`desk.itsm`, `desk-itsm`, `desk-*`), so a new company name only changes display text.

## Credits and license

Built on the upstream project *AI Agents in Production: Taking control of your agents*
(https://github.com/serhat-dirik/parasol-agent-prod), whose platform (gateway, identity, guardrails, release
pipeline, observability) this demo reuses.

Apache License 2.0, see [LICENSE](LICENSE). The claim photos and the claim page layout of the upstream demo come
from the Red Hat *parasol-insurance* workshop application.
