# Update a cluster installed before the removal

The service desk demo was built on an insurance demo named Parasol, which has been removed. These steps are for a cluster
that has the guide in `parasol-showroom` or realm `parasol` in Keycloak. A new install needs none of this.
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

## The model of the former personal assistant

This model is no longer installed, but an installed cluster keeps it and a copy of its key.
First run a full `./install.sh` (if you follow the steps above: after step 11). It takes the model out of the access rule
and the key out of Secret `install-secrets`. Then delete the rest. `assistant-qwen38-27b` is `assistant-` and your former
`ASSISTANT_MODEL`:

```bash
oc delete maassubscription parasol-tier-assistant parasol-tier-assistant-free -n models-as-a-service --ignore-not-found
oc delete maasmodelref,externalmodel assistant-qwen38-27b -n models-as-a-service --ignore-not-found
oc delete secret maas-upstream-assistant -n models-as-a-service --ignore-not-found
```

Its entry in the model registry `parasol-model-registry` can be archived in the OpenShift AI dashboard.

## Applications that are left over

Applications that are no longer in `gitops/bootstrap/apps` stay on the cluster with their objects. Remove those by hand, each
from a list of its objects that you have checked; some share a namespace with the portal.
