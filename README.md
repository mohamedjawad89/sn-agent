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
- **The portal does not check TLS certificates, on the unsecured and on the secured side.**
- **Do not connect a real ServiceNow yet.** The gateway's check of who may use which tool has one open test on a cluster.
- **Everyone who can open the guide shares its Terminal,** and with it the sign-in of the presenter. Run `oc logout` in the
  Terminal after each session.

## Install on OpenShift

You need an OpenShift cluster with cluster-admin rights, the `oc` CLI logged in, and OpenAI-compatible model
endpoints. The install sets up the whole platform; it takes about one to two hours on a bare cluster (the upstream figure).

```bash
git clone <your fork of this repository>
cd <its folder>
cp install.env.example install.env      # git-ignored: it holds your model keys
# edit install.env: the three required endpoint and key pairs; set REPO_URL to your fork and
# REPO_REVISION to the branch the cluster should follow
./install.sh
```

`install.sh` stores the keys in a Secret (never in Git) and creates the Argo CD application that installs the
rest. Re-running it is safe; `./install.sh --step <name>` re-runs one step. The settings are explained in
`install.env.example`.

### After the install

The installer's account keeps cluster-admin rights. When the install has finished, take them away:

```bash
oc delete clusterrolebinding parasol-installer
```

To re-run one step later (`./install.sh --step <name>`), give them back first, and delete them again afterwards:

```bash
oc create clusterrolebinding parasol-installer --clusterrole=cluster-admin --serviceaccount=parasol-install:installer
```

A full `./install.sh` puts them back by itself, so delete them again after it. Argo CD keeps its own cluster-admin rights.

The Argo CD project `parasol` accepts only the repository in `REPO_URL`. A cluster that is already installed gets this limit,
and a changed `REPO_URL`, only with a full `./install.sh`.

### Builds, access and later changes

The step `desk-images` builds the six tool servers near the end of the install and rolls them out. If a build fails or a
server is not ready, the install still finishes and prints a warning with the command to run again. After a change to
`apps/mcp-servers/itsm`, run `./install.sh --step desk-images`, or `scripts/itsm-build.sh <module>` for one server.

The OpenShift AI playground can use the demo's models only for people in the OpenShift group `parasol-playground-users`.
The install does not make this group, so at first nobody can. To add someone:

```bash
oc get group parasol-playground-users >/dev/null 2>&1 || oc adm groups new parasol-playground-users
oc adm groups add-users parasol-playground-users <user>
```

The guide runs in namespace `desk-guide`, at `https://showroom-desk-guide.apps.<cluster domain>`. A cluster that has it
in `parasol-showroom`, or that still has Keycloak realm `parasol`, needs the steps in
[Update a cluster installed before the removal](#update-a-cluster-installed-before-the-removal) **before** this revision is pushed.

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

A cluster installed before realm `parasol` was removed keeps that realm: taking its import out of Git does not delete it
from Keycloak. The steps are in the next section.

Names: the token's `azp`, and so the gateway decision log, say `msg-desk-agent`; the work notes say
`desk-assistant`. The portal's metrics and traces keep the label `parasol-claims-agent`
(`MCP_AUTH_AGENT_ID` in `gitops/envs/secured/portal.yaml`), so the dashboards need no change.

## Update a cluster installed before the removal

For a cluster that has the guide in `parasol-showroom` or realm `parasol` in Keycloak. A new install needs none of this.
**Not run on a cluster yet.** Follow the order: the Applications follow the branch and delete by themselves what is no
longer in Git, so a push without the hold of step 3 removes the old guide at once and can mix old settings with new manifests.
Do not run a full `./install.sh` before step 11: it runs every install step.

Paste this first, in the shell you use for all steps:

```bash
G=openshift-gitops
hold()    { oc patch appproject parasol -n $G --type merge -p '{"spec":{"syncWindows":[{"kind":"deny","schedule":"* * * * *","duration":"24h","applications":["*"],"manualSync":true}]}}'; }
release() { oc patch appproject parasol -n $G --type merge -p '{"spec":{"syncWindows":null}}'; }
# sync_app <application> <true|false>: sync it by hand; true also deletes what is no longer in Git
sync_app() { oc patch application "$1" -n $G --type merge -p '{"operation":{"initiatedBy":{"username":"update by hand"},"sync":{"prune":'"$2"',"syncOptions":["CreateNamespace=true","RespectIgnoreDifferences=true","ServerSideApply=true"]}}}'; }
# result <application>: wait for an empty first field, then "Succeeded" and the commit you pushed
result()  { oc get application "$1" -n $G -o jsonpath='[{.operation}] {.status.operationState.phase} {.status.operationState.syncResult.revision} {.status.operationState.message}{"\n"}'; }
```

**Before the push, with the old revision still in Git**

1. Keep a checkout of the old revision (called `../old` below). Check that the desk is on `msg`: `ITSM_REALM` in ConfigMap
   `parasol-secured/itsm-realm`, and the address in Secret `parasol-portal-oidc` in `parasol-free` and `parasol-secured`. If
   it is not, switch it with the old revision, as its README says ("Desk realm"); this one no longer can. Check that `lena`
   and `omar` can sign in on both portals.
2. Look at the events of realm `parasol` for clients that others use. If someone may need the realm, export it, and keep the
   export out of Git: it holds secrets. Then get the test token of the old realm that step 7 needs, and see that the gateway
   still accepts it (a list of tools, or no line at all, but not `REFUSED`):

   ```bash
   GW="https://mcp.apps.$(oc get dns cluster -o jsonpath='{.spec.baseDomain}')/mcp"
   old=$(../old/scripts/agent-token.sh rebecca) && scripts/evidence/mcp-list.sh "$GW" "$old" -
   ```

3. Hold the Applications: `oc get appproject parasol -n $G -o jsonpath='{.spec.syncWindows}'` must print nothing (if the
   project has sync windows of its own, stop: `hold` and `release` replace them). Run `hold`. From here Argo CD syncs an
   Application of this project only when you ask for it. The hold is on the project, so the update of the Applications in
   step 6 does not end it. Check that no sync is still running: `result` for `parasol`, `env-secured`, `platform-keycloak`,
   `platform-mcp-gateway` and `platform-showroom` prints `[]` first, and no phase `Running`.
4. Stop the old identity Jobs. They run the old scripts and would set up the old realm again:

   ```bash
   oc delete job install-identities install-identities-rerun -n parasol-install --ignore-not-found --wait
   oc get pods -n parasol-install -l parasol-install/step=identities      # must list nothing
   ```

5. In realm `parasol`, switch off client `parasol-fraud-agent`. Do this before its ServiceAccount goes, so that nobody can
   take over its name.

**Push this revision, then**

6. Update the definitions of the Applications first: `./install.sh --apps`. The hold stays: check that the sync windows are
   still there, and that the old guide still answers. An Application must have its new definition before its new manifests
   are synced, because the patches of the old one do not fit them.
7. Set up realm `msg`, also on a cluster that already used it: `./install.sh --step identities`. It sets the issuer that the
   desk agent signs in with; `--apps` runs no install step. Then `sync_app platform-mcp-gateway false` and
   `sync_app env-secured false`, each until `result` says `Succeeded` with the new commit. Check, in this order:
   - `lena` and `omar` can sign in, and `scripts/itsm-smoke.sh free` and `scripts/itsm-smoke.sh secured` show no `FAIL`
     (without `ITSM_SMOKE_WRITE=yes` the secured one ends with `SMOKE INCOMPLETE`: it skips the writing checks).
   - The gateway refuses the old realm. Get a new token, since the one of step 2 may have expired, which would be refused
     anyway: run the two lines of step 2 again. The first must still give a token, the second must now print `REFUSED 401`
     or `REFUSED 403`. Another code, or no token, proves nothing.
8. Remove the old import: `sync_app platform-keycloak true`, until `Succeeded`. Then check that nothing can bring the realm
   back. Neither command may list `parasol-realm`:

   ```bash
   oc get keycloakrealmimports.k8s.keycloak.org -n keycloak
   oc get jobs,pods -n keycloak
   ```

9. Switch realm `parasol` off in Keycloak and repeat the first check of step 7. This is the last easy way back. Then a person
   deletes the realm, and Secret `parasol-portal-oidc-parasol` in both portal namespaces if it is there. Leave `master`, `msg`
   and the realms of others alone. If step 8 still lists the import, do not delete the realm.
10. Set up the new guide beside the old one: `sync_app platform-showroom false`. A namespace cannot be renamed, so this makes
    `desk-guide` and deletes nothing. Open `https://showroom-desk-guide.apps.<cluster domain>`, sign in, and check that its
    Terminal opens and that `oc get pods -n parasol-secured` works there. The old guide stays reachable, with two limits:
    - One binding has the same name in both and moves to the new Terminal at once. The old Terminal can then no longer read
      the Argo CD Applications. The new Terminal can only read. The old one keeps its other rights until step 11: it can
      restart the rate limiter and get the desk agent's token.
    - The consoles allow one guide address, the old one. To show them inside the new guide, run
      `scripts/showroom-framing.sh` when the checks above pass (the console tabs of the old guide then go blank), check the
      console tabs of the new guide, and set `FRAME_CONSOLES=1` in `install.env`. To show them in neither, run
      `scripts/showroom-framing.sh --revert`: it removes all header actions of the default router.

    If a check fails, stop here: the old guide still works. Give people the new link only when all pass.
11. Remove what is left. `sync_app platform-showroom true` deletes the old guide, its roles and its bindings. Check that the
    new guide and its Terminal still work. For every other Application, look in Argo CD at what a sync would delete, then run
    `release`: from here they sync and delete by themselves again. Delete namespace `parasol-showroom` only when it is empty:

    ```bash
    oc api-resources --verbs=list --namespaced -o name | xargs -n1 oc get -n parasol-showroom --ignore-not-found -o name
    ```

    ConfigMaps `kube-root-ca.crt` and `openshift-service-ca.crt`, the ServiceAccounts, Secrets and role bindings that
    OpenShift makes in every namespace, and events do not count.

The model of the former personal assistant is no longer installed, but an installed cluster keeps it and a copy of its key.
First run a full `./install.sh` (if you follow the steps above: after step 11). It takes the model out of the access rule
and the key out of Secret `install-secrets`. Then delete the rest. `assistant-qwen38-27b` is `assistant-` and your former
`ASSISTANT_MODEL`:

```bash
oc delete maassubscription parasol-tier-assistant parasol-tier-assistant-free -n models-as-a-service --ignore-not-found
oc delete maasmodelref,externalmodel assistant-qwen38-27b -n models-as-a-service --ignore-not-found
oc delete secret maas-upstream-assistant -n models-as-a-service --ignore-not-found
```

Its entry in the model registry `parasol-model-registry` can be archived in the OpenShift AI dashboard.

Applications that are no longer in `gitops/bootstrap/apps` stay on the cluster with their objects. Remove those by hand, each
from a list of its objects that you have checked; some share a namespace with the portal.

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
