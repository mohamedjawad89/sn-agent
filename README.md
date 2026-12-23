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

## Read this first

- **This version has never been installed on a cluster.** Earlier versions of the desk ran on a test cluster and with a
  ServiceNow developer instance. What changed since then was tested only without a cluster: the removal of the upstream
  insurance demo, the install step that builds the tool servers, and the security changes.
- **Use the built-in data for now.** The secured side uses ServiceNow by default, but one test of the gateway, which decides
  who may use which tool, has not been run on a cluster. Until it passes, do not connect any ServiceNow instance, a developer
  instance included. Choosing built-in data is one setting, `ITSM_BACKEND=memory`: see
  [Choose the data of the secured side](#choose-the-data-of-the-secured-side).
- **If you keep ServiceNow and leave its settings empty,** four of the six tool servers on the secured side (`sn-incident`,
  `sn-change`, `sn-knowledge`, `sn-cmdb`) do not start. With valid settings, but a sign-in that the instance refuses or
  an instance that does not answer, they do start, and their tools fail. The unsecured side always uses built-in data.
- **The secured side with ServiceNow is not proven on a cluster in this version.** No instance is available, so the planned
  cluster tests use the built-in data.
- **It is a demo, not a product.** Read [what it does not protect](#before-you-install-what-this-demo-does-not-protect)
  before you install it.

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
    sn[("ServiceNow<br/>incidents · changes · knowledge · service map<br/>secured side only; the unsecured side uses built-in data")]
    hapi[("MSG service-health API<br/>in-memory stand-in")]
    ops[("MSG package operations<br/>shipments · customer notices<br/>in-memory stand-in")]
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
  inc & chg & kb & cmdb -->|secured| sn
  health --> hapi
  pkg --> ops
  agent -.-> traces
```

### One request, unsecured and secured

Unsecured, one shared assistant talks straight to the model and to every tool, so it can close real outages, approve its own change and record a notice to every package-tracking customer (48,000; nothing is really sent).
Secured, the same assistant acts for the signed-in person: the guardrails screen what goes in and out, and the MCP gateway lets through only the tools that person may use. The results below are what the demo scripts intend. Neither result has been shown on a cluster in this version.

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
    s5["MCP gateway<br/>approved agent? tool allowed for lena?<br/>ticket content flagged?"]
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
  st -.->|four of the six, unless built-in data is chosen| sn
```

The evaluation gate of the pipeline does not work for the desk assistant yet: it was written for the insurance assistant of the upstream demo and stops with `gate_error` before it scores anything. Until it is rewritten, a person promotes the secured portal with a labelled bypass that still checks the signature: see [Release the secured portal](#release-the-secured-portal).

## What is in the repository

| Folder | What it is |
|---|---|
| `apps/desk-portal` | The Service Desk portal (Quarkus back end, React and PatternFly front end) with the assistant built in |
| `apps/mcp-servers/itsm` | The six tool servers: `sn-incident`, `sn-change`, `sn-knowledge`, `sn-cmdb`, `service-health`, `package-ops`, their shared code `sn-common`, and `sn-mock`, a stand-in for ServiceNow that the tests use |
| `apps/keycloak-agent-mapper` | An add-on for Keycloak that the install builds in; the desk itself does not use it |
| `gitops/` | Everything the cluster runs, declared for Argo CD: platform, the unsecured and secured environments, builds |
| `install.sh`, `install.env.example` | The installer and an example of its settings |
| `scripts/` | Install steps, resets, release and evidence scripts; `scripts/test` holds the tests that need no cluster |
| `showroom/` | The presenter's guide, which the install serves in namespace `desk-guide` |
| `concept-demo/` | A page that explains the idea with recorded or expected steps; open its `index.html` in a browser |

The upstream demo was about insurance claims. Its other agents, tool servers, claims database, pictures, policy documents and
its Keycloak realm are gone, and so are its names: folders, namespaces, images and identifiers are called `desk-*`, or `msg-*`
in the sign-in realm. Still there: the questions of the release gate and a model tier for contractors.

## What works today and what does not

- **Runs on mock data today:** the portal on a laptop (below), with its screens (service desk, incident detail,
  change approvals, profile) and the assistant panel replaying canned answers, including the secured refusals.
  The six tool servers run on built-in, in-memory demo data; their automated tests pass (`mvn test` in `apps/mcp-servers/itsm`).
- **Tested without a cluster only:** the install, the builds and deployments of the six tool servers, the gateway rules, the
  identity setup, and the release and evidence scripts of this version. The ServiceNow connection of the four tool servers
  and the seed script are tested against `sn-mock`.
- **Set up, not shown to work on a cluster in this version:** the gateway sends the results of `sn-incident` to the guardrails,
  which should block a poisoned ticket.
- **Not built:** an evaluation gate for the desk assistant, and the scene in which an operator switches the assistant off.

## Run the portal on your laptop (mock data)

No cluster, no sign-in, no model. Needs Node.js 18 or newer and npm.

```bash
cd apps/desk-portal/app/src/main/webui
npm ci
npm run start:mock
```

When it prints `compiled successfully`, open http://localhost:8006/?as=lena (Lena) or
http://localhost:8006/?as=omar (Omar). Add `&mode=secured` to see the secured refusals, `&mode=free` to go
back. Open the assistant with the launcher in the bottom-right corner or Ctrl/Cmd+K. Stop with Ctrl+C; restart
after a code change (live reload is off in mock mode). Another port: `PORT=8010 npm run start:mock`.

## Before you install: what this demo does not protect

- **The unsecured side is weak on purpose:** one shared identity, no role checks, no audit and no limit on model use. Use
  model keys made for this demo, with a spending limit at the provider, and delete them afterwards.
- **Use a disposable cluster, never a shared or production one.** Argo CD keeps cluster-admin rights, so whoever
  can push to the branch the cluster follows controls the cluster. Protect that branch. The installer has the same rights
  until you take them away, see [After the install](#after-the-install).
- **With `FRAME_CONSOLES=1` the install changes browser security headers for every application on the cluster.** It is off
  by default. Without it, the guide's tabs Identity, OpenShift Console and Argo CD stay blank: open those consoles in browser
  tabs of their own, and sign in to the secured portal once in a browser tab. To undo it:
  `scripts/showroom-framing.sh --revert`, which removes all header actions of the default router. Taking the setting out
  later does not undo it.
- **Two checks on a cluster are still open:**
  - Does the gateway refuse every tool call that a person has no right to, also one that does not come the normal way? Until
    this test passes, do not connect any ServiceNow instance, a developer instance included.
  - Can the portal check TLS certificates? Today it does not, on the unsecured and on the secured side.
- **The setup scripts send the Keycloak admin password without checking Keycloak's certificate,** unless `KC_CA_FILE` names a
  file with its certificate authority. The install does not set it. `scripts/token.sh` and `scripts/agent-token.sh`, which sign in
  as a demo user, never check it.
- **Everyone who can open the guide shares its Terminal,** and with it the sign-in of the presenter. Run `oc logout` in the
  Terminal after each session. Without that sign-in the Terminal can only read, and it cannot read Secrets.

## Install on OpenShift

This version is for a new cluster. There are no steps to update a cluster that has an earlier version. Such a
cluster keeps following its branch of this repository, and Argo CD changes and deletes things there by itself. So before you push
this version to that branch, delete the Argo CD Applications on that cluster or point them to another branch.

You need an OpenShift 4.22 cluster with cluster-admin rights, the `oc` CLI logged in, OpenAI-compatible model endpoints, and
a decision about [the data of the secured side](#choose-the-data-of-the-secured-side). The cluster clones your fork without a
sign-in, so the fork must be readable by anyone. The install sets up the whole platform. The upstream demo took one to two
hours on a bare cluster; the builds of the six tool servers come on top and are stopped after 2 h 15 min.

```bash
git clone <your fork of this repository>
cd <its folder>
cp install.env.example install.env      # git-ignored: it holds your model keys
# edit install.env, see the table below
./install.sh
```

| Setting in `install.env` | Needed? |
|---|---|
| `AGENT_ENDPOINT`, `AGENT_KEY` | Yes: the model of the assistant |
| `GUARD_ENDPOINT`, `GUARD_KEY` | Yes: the guard model |
| `JUDGE_ENDPOINT`, `JUDGE_KEY` | Yes: the model that judges answers |
| `REPO_URL` | Your fork, an https address without a user or password. Not set: the `origin` of this checkout |
| `REPO_REVISION` | The branch the cluster follows. Not set: `main`, so set it if your branch has another name, such as `development` |
| `SN_URL`, `SN_CLIENT_ID`, `SN_CLIENT_SECRET`, `SN_KB_BASE` | Only for ServiceNow: all four or none |
| `ITSM_BACKEND` | `memory` for built-in data. Not set: ServiceNow, or what an installed cluster already has |
| `FRAME_CONSOLES` | No: see the warning above |

`install.sh` stores the keys in a Secret (never in Git) and creates the Argo CD application that installs the
rest. You can run it again after a failure or a warning: a full run repeats every step, the image builds and the
release step included, and gives the installer its cluster-admin rights back. `./install.sh --step <name>` re-runs one step. The settings
are explained in `install.env.example`.

### Choose the data of the secured side

The setting `ITSM_BACKEND` in `install.env` decides it. Nothing in Git has to change: the installer puts the setting into the
Argo CD application of the tool servers, and there it wins over the value in Git.

- **Built-in data:** set `ITSM_BACKEND=memory` before you install. All six tool servers then start without ServiceNow,
  and `scripts/itsm-reset.sh secured` puts the data back to the start.
- **ServiceNow (`ITSM_BACKEND=servicenow`, the default):** not proven on a cluster yet, and wait for the open gateway test
  first. Then you need an instance, the four `SN_` settings in `install.env`, and the demo's records on the instance (next
  paragraph). A full `./install.sh` writes the settings to Secret `itsm-servicenow`. Without that Secret the install still finishes, with a warning that not every
  tool server is ready.

**Put the demo's records on the instance.** The seed script does not read `install.env`; it needs the settings in its
environment. This function passes them to the script only, not to your shell:

```bash
seed() ( . ./install.env; export SN_URL SN_CLIENT_ID SN_CLIENT_SECRET SN_KB_BASE; scripts/itsm-seed.sh "$@" )
seed --check      # tests the access, writes nothing
seed              # creates the records, once; the top of scripts/itsm-seed.sh lists what must exist on the instance before
seed --verify     # for records that exist already: compares them with the demo's, writes nothing
```

A second `seed` is refused while its record list, `apps/mcp-servers/itsm/.manifest.json`, is there, unless
`scripts/itsm-cleanup.sh` has retired those records. Keep that file: Git
ignores it, and `--verify` and the resets need it. After a demo run `--verify` shows differences;
`scripts/itsm-reset.sh --servicenow` puts the records back and needs the same settings. It does not reset the state and
approval of changes: for that an administrator of the instance runs the script that `scripts/itsm-seed.sh --admin-script` prints.

**Switch an installed cluster from built-in data to ServiceNow.** The gateway test comes first here too. The servers
need the instance's settings when they restart, so write those first. Work from your checkout, signed in with `oc` as a
cluster admin:

1. Fill in the four `SN_` settings in `install.env`. Run `seed --check`, then `seed`, or `seed --verify` if the records exist.
2. Run `./install.sh --servicenow`. It writes only Secret `itsm-servicenow`. It must end without an error (exit code 0)
   and with the line `Secret itsm-servicenow: written`. If not, stop: the cluster may have no settings, or still the old ones.
3. Set `ITSM_BACKEND=servicenow` in `install.env` and run `./install.sh --apps`. Argo CD restarts the four servers. No install
   step runs. An edit of the value in Git changes nothing on the cluster.
4. When they have restarted, run `scripts/itsm-backend.sh servicenow`. It must end with `BACKEND OK: servicenow`. It reads a
   record through the gateway, so it also shows that the instance answers. The guide's Terminal cannot run it unless you sign
   in there with `oc login` as a cluster admin.

**Change the credentials of the same instance:** put the new ones in `install.env`, run `seed --check` and step 2, restart the
servers with `oc rollout restart deploy/sn-incident deploy/sn-change deploy/sn-knowledge deploy/sn-cmdb -n itsm-secured`, then
do step 4. Do not seed again.

**Switch back to built-in data:** set `ITSM_BACKEND=memory` in `install.env`, run `./install.sh --apps`, and check with
`scripts/itsm-backend.sh memory`. The Secret stays on the cluster. To remove it, empty the four settings in `install.env`, so
that no later install writes it again, and run `oc delete secret itsm-servicenow -n itsm-secured`.

### Release the secured portal

The secured portal does not run until a signed image has been promoted. The install starts two release runs in its step `release`, but
expect a warning there: in both runs, the one with the production prompt and the one with the shortened prompt, the evaluation
gate stops with `gate_error` before it scores anything, so nothing is promoted. Promote with the bypass, from your checkout,
signed in with `oc`:

```bash
# about 20 to 30 minutes; prints the name of the run
scripts/itsm-release.sh --git-url <REPO_URL of the install> --revision <REPO_REVISION of the install> --wait
# checks the signature, then starts the portal
scripts/itsm-promote-bypass.sh <name of the run>
```

Record such a release as "signature checked, evaluation bypassed", never as passed: no evaluation has judged the assistant.

Give both values exactly as the install used them. Without `--git-url` the script takes the `origin` of your checkout, which may
be another address, or an SSH address that it refuses. The first command starts nothing if the gate's image was not built from
the same repository and branch; it then prints the command that builds it. If it says that the image or its builds could not be
read, check your sign-in with `oc` instead.

### After the install

The installer's account keeps cluster-admin rights. When the install has finished, take them away:

```bash
oc delete clusterrolebinding desk-installer
```

To re-run one step later (`./install.sh --step <name>`), give them back first, and delete them again afterwards:

```bash
oc create clusterrolebinding desk-installer --clusterrole=cluster-admin --serviceaccount=desk-install:installer
```

After `./install.sh --step secrets` always run `./install.sh --step maas`, and look for warnings in both: the first puts your own
model key into the secured portal's Secret `maas-credentials`, the second replaces it with a key that has a usage limit.

A full `./install.sh` puts the rights back by itself, so delete them again after it. Argo CD keeps its own cluster-admin rights.

The Argo CD project `desk` accepts only the repository in `REPO_URL`. A cluster that is already installed gets this limit,
and a changed `REPO_URL`, only with a full `./install.sh`.

### Builds, access and later changes

The step `desk-images` builds the six tool servers near the end of the install and rolls them out. If a build fails or a
server is not ready, the install still finishes and prints a warning with the command to run again. After a change to
`apps/mcp-servers/itsm`, run `./install.sh --step desk-images`, or `scripts/itsm-build.sh <module>` for one server.

The OpenShift AI playground can use the demo's models only for people in the OpenShift group `desk-playground-users`.
The install does not make this group, so at first nobody can. To add someone:

```bash
oc get group desk-playground-users >/dev/null 2>&1 || oc adm groups new desk-playground-users
oc adm groups add-users desk-playground-users <user>
```

The guide runs in namespace `desk-guide`, at `https://showroom-desk-guide.apps.<cluster domain>`.

A commit that changes an Application under `gitops/bootstrap/apps` (its patches, its values) needs one more command
after it is pushed: `./install.sh --apps`. The root Application has no automated sync, so without it the demo's
Applications keep their old definition while the manifests they deploy are already new (an unreplaced
`CLUSTER_DOMAIN` in the secured portal's sign-in URL is the typical sign). It syncs only the Applications that are out
of sync, runs no install step and keeps the promoted image pins. Run it right after the push, before testing. It
updates Applications only: a change to the AppProject (`gitops/bootstrap/apps/project.yaml`), to
`gitops/bootstrap/templates` or `optional`, or a new install setting still needs a full `./install.sh`.

## For maintainers

### Desk realm

The service desk signs in against Keycloak realm `msg` (display name MSG Service Desk,
`gitops/platform/keycloak/realm-msg-import.yaml`), named in the line `ITSM_REALM=msg` in
`gitops/envs/secured/itsm-realm.env`. The secured portal reads it, and so do `scripts/portal-oidc-client.sh`,
`scripts/itsm-identities.sh`, `scripts/itsm-smoke.sh` and the desk evidence scripts. The MCP gateway accepts
one agent, `msg-desk-agent`, in a token whose issuer is exactly realm `msg`, and refuses everything else.
`scripts/test/gateway-approved-agent-test.sh` checks the issuer and `azp` combinations without a cluster.

There is no other realm: `scripts/itsm-realm.sh` refuses any other value. The people who sign in are `lena`, `omar` and
`msg-admin`. Install step `identities` creates them (`scripts/itsm-identities.sh users`) with random passwords in
Secret `keycloak/desk-users`; no password is printed. `msg-admin` administers realm `msg` only and can change anyone's
access there: keep its password off screen. Change a password in the Secret, not in Keycloak, and run the step again: every
install sets the Secret's passwords, the groups of `lena` and `omar`, and the role of `msg-admin` again.

Names: the token's `azp`, and so the gateway decision log, say `msg-desk-agent`; the work notes say
`desk-assistant`. The portal's metrics and traces carry the same label
(`MCP_AUTH_AGENT_ID` in `gitops/envs/secured/portal.yaml`).

## Credits and license

Built on the upstream project *AI Agents in Production: Taking control of your agents*
(https://github.com/serhat-dirik/parasol-agent-prod), whose platform (gateway, identity, guardrails, release
pipeline, observability) this demo reuses.

Apache License 2.0, see [LICENSE](LICENSE). The portal began as the Red Hat *parasol-insurance* workshop application; its claim
photos and claim pages are no longer here.
