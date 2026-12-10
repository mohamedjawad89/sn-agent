# MSG Service Desk: an AI assistant, unsecured and secured

**MSG** is a fictional package carrier. Its IT service desk staff use a web portal with an AI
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

## What is in the repository

| Folder | What it is |
|---|---|
| `apps/parasol-portal` | The Service Desk portal (Quarkus back end, React and PatternFly front end) with the assistant built in; the release pipeline builds this portal, and the platform's agent evaluator models this assistant |
| `apps/parasol-agent` | A separate, headless agent service kept from the upstream demo and still deployed by the environments; the desk assistant runs inside the portal, not here |
| `apps/mcp-servers/itsm` | The five tool servers: `sn-incident`, `sn-change`, `sn-knowledge`, `sn-cmdb`, `service-health`, and their shared code `sn-common` |
| `apps/mcp-servers/*` (others) | Tool servers of the upstream insurance demo, still installed by the platform |
| `gitops/` | Everything the cluster runs, declared for Argo CD: platform, the unsecured and secured environments, builds |
| `scripts/` | Install steps, resets, release and evidence scripts |

## What works today and what does not

- **Runs on mock data today:** the portal on a laptop (below), with its screens (service desk, incident detail,
  change approvals, profile) and the assistant panel replaying canned answers, including the secured refusals.
  The five tool servers run on built-in, in-memory demo data; their 68 automated tests pass.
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
