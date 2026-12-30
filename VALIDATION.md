# Validation status

Checks performed on this package before delivery:

- All three GitHub Actions workflow YAML files parsed successfully with PyYAML.
- Every inline `run:` shell block in the three workflows passed `bash -n`.
- All standalone shell scripts passed `bash -n`.
- The embedded cloud-init bootstrap script extracted from the build workflow passed `bash -n`.
- A credential hygiene scan found no PEM/key/certificate files or embedded Azure client secrets, GitHub PATs, or private-key headers.
- Workflow triggers, job dependencies, cleanup conditions, run-specific resource names, and region/VM-size allow-lists were inspected.
- Build, STOP, reaper, and cleanup workflows invoke shell scripts with `bash`, avoiding failures when the repository checkout has mode `100644` rather than executable mode `100755`.
- Added explicit GitHub App installation troubleshooting for repository-installation 404 errors and manual Azure VM deallocate/delete commands.

Not performed:

- No Azure resources were created and no GitHub App, GitHub Environment, or OIDC trust was configured. Those steps require the repository owner's Azure and GitHub accounts.
- No live GitHub Actions run or Android build was executed. Therefore this package is prepared and statically syntax-checked, but it is not represented as a proven successful build. Azure SKU quota/capacity and upstream build compatibility must be confirmed by the first run.
- `actionlint` and `shellcheck` were not available in the local validation environment.


## Student quota variant

- Default VM: `Standard_E4as_v4` in `polandcentral`
- Alternatives: `Standard_E4_v4`, `Standard_E4s_v3`
- Build parallelism: 2 jobs
- Swap: 32 GiB on the 512-GB build data disk
- Build job timeout: 24 hours
- Stale-resource reaper: 30 hours
- This is a best-effort constrained build configuration, not a guarantee of Android build success.
