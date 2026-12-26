# Re8ch delivery and production verification

Use a clean, verified main checkout and a private installation file containing
host (SSH alias) and kubeconfig (remote path). Install the reviewed
[production operator](../live/README.md) separately. GitHub supplies scoped
Kubernetes execution through the existing bounded SSA workflows. The operator
never uploads source from the working tree for privileged execution.

```sh
python3 formal/assurance/check.py
python3 operations/assurance/deliver.py identity hot --base "$BASE" --installation "$CONFIG"
```

Select identity, billing or bifurcate independently. BASE is the prior
reviewed revision for the service. Use reconcile for an unchanged accepted
artifact and publish for a changed reviewed bundle. Both require a successful
runtime observation followed by the production check. Hot forces new evidence.
Compare the installed binary and profiles to the pinned build when upgrading.
PostgreSQL is the private evidence authority. A failed live check cannot
advance acceptance. Release rollback and accounting compensation have
different scopes, documented in the operator instructions.
