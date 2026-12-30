# WayDroid ARM64 Azure/GitHub Actions builder

This package builds the WayDroid-ATV Android 15 / LineageOS 22.2 ARM64 `system.img` and `vendor.img` using a disposable Azure x86-64 VM. The VM registers as a **one-job ephemeral GitHub Actions runner**, builds on a 512-GiB data disk, uploads the build outputs to GitHub Actions, and is then deallocated and deleted.

The build follows the upstream [WayDroid-ATV BUILDING.md](https://github.com/WayDroid-ATV/waydroid-builds/blob/main/BUILDING.md), including the LineageOS 22.2 manifest, the WayDroid manifest generator, `apply-waydroid-patches`, and separate `systemimage` / `vendorimage` targets.

## What is and is not secret

- **Azure authentication uses GitHub OIDC.** There is no Azure client secret, certificate, or Azure private key in this repository or in the build VM. The Azure client ID, tenant ID, subscription ID, and resource-group name are identifiers/configuration values stored as GitHub Environment variables.
- A small GitHub App is used only to create temporary self-hosted-runner registration tokens and remove leftover runner registrations. Its PEM private key is stored as a **GitHub Environment secret**, never committed to the public repository. Only the trusted GitHub-hosted `provision`, `cleanup`, and `STOP` jobs receive it; the Android build job does not receive it or Azure credentials.
- The one-hour GitHub runner registration token is generated at runtime, masked in Actions logs, passed to Azure as cloud-init data, and used only to register the ephemeral runner. It is not a permanent Azure credential.
- The VM has no inbound network rule. It connects outbound to GitHub. The ephemeral runner is configured with `--no-default-labels` and only a unique per-run label, so ordinary jobs targeting `self-hosted`, `linux`, or `x64` cannot match it; the runner is removed with the VM after the build. The runner has build-time `sudo` privileges, so anyone who can modify the protected default branch or dispatch trusted workflows must be treated as a privileged repository maintainer.

Keep this repository's build workflow `workflow_dispatch`-only. Do not add `pull_request` or `pull_request_target` workflows that run on this self-hosted runner. GitHub warns that self-hosted runners in public repositories can be exposed to code from fork pull requests if those workflows are allowed to run on them.

## 1. Put these files in your repository

Copy the contents of this package into the root of your public GitHub repository, preserving the paths:

- `.github/workflows/waydroid-arm64-build.yml`
- `.github/workflows/waydroid-stop.yml`
- `.github/workflows/waydroid-reaper.yml`
- `scripts/azure/bootstrap-azure-oidc.sh`
- `scripts/azure/cleanup-run.sh`
- `scripts/build/build-waydroid-arm64.sh`

Commit them to the protected default branch (for example `main`). The build workflow is manual only; it does not run on pushes or pull requests.

## 2. Create the Azure OIDC identity (one time)

Open Azure Cloud Shell (Bash) or a trusted computer with Azure CLI and `jq` installed. Sign in to the Azure for Students subscription that contains the resource-group quota you intend to use:

```bash
az login
az account set --subscription '<YOUR-STUDENT-SUBSCRIPTION-ID>'
```

From the repository root, run:

```bash
chmod +x scripts/azure/bootstrap-azure-oidc.sh
./scripts/azure/bootstrap-azure-oidc.sh OWNER/REPOSITORY rg-waydroid-build spaincentral auto
```

The last argument is the OIDC subject style: `auto`, `legacy`, or `immutable`. `auto` detects GitHub's immutable format for repositories created on/after July 15, 2026. Use `immutable` for an older repository that was renamed/transferred after that date or explicitly opted in; use `legacy` for an older repository still using name-based subjects. The script prints the exact subject it registered.

Replace `OWNER/REPOSITORY` with the exact GitHub owner and repository. The script:

1. Creates the dedicated resource group `rg-waydroid-build`.
2. Creates a Microsoft Entra application and service principal.
3. Configures a federated credential for this repository's current GitHub OIDC subject (the script detects the legacy or immutable owner/repository-ID format) and audience `api://AzureADTokenExchange`.
4. Grants the identity `Contributor` only on the dedicated build resource group, not the whole subscription.

If your university tenant blocks application registration or role assignment, an Entra/Azure administrator must perform those steps. Do not work around a policy by placing an Owner credential in the public repository. GitHub changed the default OIDC subject for repositories created after July 15, 2026 to include immutable owner/repository IDs; the setup script handles that case. Custom OIDC subject templates need a matching federated subject instead.

The script prints four values. The Azure client ID, tenant ID and subscription ID are identifiers, not passwords or private keys; they do not authenticate on their own. The federated credential is what permits only the matching GitHub OIDC token to exchange for a short-lived Azure token. In GitHub, open **Settings -> Environments -> New environment** and create an environment named exactly:

`azure-build`

Add these four values under **Environment variables** (not repository files):

| Variable | Value |
|---|---|
| `AZURE_CLIENT_ID` | Client ID printed by the script |
| `AZURE_TENANT_ID` | Tenant ID printed by the script |
| `AZURE_SUBSCRIPTION_ID` | Subscription ID printed by the script |
| `AZURE_RESOURCE_GROUP` | `rg-waydroid-build` (or the name you supplied) |

**Required security setting:** in the `azure-build` environment, set deployment branches to **Protected branches only** (or explicitly allow only your protected default branch). Protect that branch against unreviewed changes. The Azure OIDC subject is tied to the environment name; the environment's branch rule is what prevents a different branch from using the same trust relationship. Do **not** add required reviewers unless you are comfortable approving provision, cleanup, STOP, and scheduled reaper jobs separately; required reviewers can block automatic cleanup.

## GitHub App installation troubleshooting (important)

Creating the GitHub App is not enough: you must also **install** it on the exact repository. The `create-github-app-token` action calls GitHub's repository-installation endpoint; a `404 Not Found` at `/repos/OWNER/REPO/installation` normally means the App is not installed on that repository, is installed under another owner, or the installation does not include that repository.

For this repository (`assem11assem/Building-android-arm64`):

1. Open GitHub **Settings -> Developer settings -> GitHub Apps**.
2. Open `waydroid-ephemeral-runner` (or the name you chose).
3. In the App's left sidebar, select **Install App**. This is different from authorizing the App.
4. Choose the personal account **assem11assem**.
5. Choose **Only select repositories** and select **Building-android-arm64**.
6. Click **Install**. If the App was already installed, open **Configure** and confirm `Building-android-arm64` is included.
7. In the App settings, confirm Repository permissions include **Administration: Read and write** and **Metadata: Read-only**. If permissions were changed after installation, approve/update the installation when GitHub prompts you.
8. Confirm `GH_RUNNER_APP_CLIENT_ID` is the App's **Client ID** (not the numeric App ID) and `GH_RUNNER_APP_PRIVATE_KEY` is the PEM private key generated by this same App.

GitHub distinguishes installing an App on an account/repository from authorizing it for a user account. The installation is required for this workflow. See [GitHub's installation documentation](https://docs.github.com/en/apps/using-github-apps/installing-a-github-app-from-a-third-party).

## 3. Create the GitHub App used for the temporary runner (one time)

This App is only for requesting runner registration tokens, listing runners, and removing a leftover **repository-level ephemeral self-hosted runner** registration during cleanup. It is not used to access source code or publish releases. Do not grant it `Contents: write`, secrets, or workflow permissions.

1. Open GitHub **Settings -> Developer settings -> GitHub Apps -> New GitHub App**.
2. Give it a name such as `waydroid-ephemeral-runner`.
3. Disable the webhook (the workflow does not need one).
4. Under **Repository permissions**, set:
   - `Administration`: **Read and write** (needed to request a runner registration token, list runners, and delete a leftover registration).
   - `Metadata`: Read-only (GitHub requires this).
5. Install the App on **only this repository**.
6. Generate a private key and download the PEM file. Treat it like a password.
7. In **Settings -> Environments -> azure-build**, add:
   - Environment variable `GH_RUNNER_APP_CLIENT_ID`: the App's **Client ID** from its settings page.
   - Environment secret `GH_RUNNER_APP_PRIVATE_KEY`: the entire PEM file, including the BEGIN/END lines.

The App's private key is stored in GitHub's encrypted Environment secret store, not in the public repository, workflow YAML, artifacts, or release assets. It is a **GitHub App key, not an Azure key**. The trusted GitHub-hosted `provision`, `cleanup`, and `STOP` jobs use it briefly to create short-lived installation tokens. The long Android build job does not receive this secret. The runner is configured as ephemeral and normally unregisters itself after its one job; cleanup also removes its registration if cancellation or provisioning leaves it behind. The runner-registration token expires after one hour. Treat Environment secrets as secrets, and never paste the PEM into a workflow file, issue, log, or build script.

If the repository belongs to an organization, you can optionally use GitHub App workload federation instead of storing the App PEM; that feature is currently documented as a public preview and requires an organization-owned private GitHub App. The Azure OIDC setup above is independent of that choice.

## 4. Check Azure VM size/quota before starting

The workflow offers these quota-compatible candidates:

| Size | vCPU | RAM | Use |
|---|---:|---:|---|
| `Standard_E4as_v4` | 4 | 32 GiB | Default; AMD EPYC, selected for the supplied Poland Central quota/SKU results |
| `Standard_E4_v4` | 4 | 32 GiB | Intel alternative; unrestricted in the supplied Poland Central and Spain Central SKU checks |
| `Standard_E4s_v3` | 4 | 32 GiB | Intel alternative; unrestricted in the supplied Poland Central SKU check |

The observed limits were six regional vCPUs and four vCPUs in the corresponding EASv4/Ev4/ESv3 families, so these 4-vCPU options fit the reported quotas. The workflow checks that the dedicated resource group exists. Azure may still reject VM creation if actual capacity is unavailable. A `Restrictions: []` result from `az vm list-skus` indicates no reported subscription restriction for that SKU/region; it is not a capacity reservation. Azure checks regional quota, VM-family quota, and capacity separately. See [Microsoft's vCPU quota documentation](https://learn.microsoft.com/azure/virtual-machines/quotas). Your allowed-region list is hard-coded into the workflow:

- `uaenorth`
- `polandcentral`
- `spaincentral`
- `francecentral`
- `germanywestcentral`

The build creates a 128-GiB OS disk and a 512-GiB Premium SSD data disk. The data disk is where the source tree, ccache, and build outputs live. The VM uses a Standard public IP for outbound internet, but its NSG is created with **no inbound rule** (`--nsg-rule NONE`).

## 5. Run the build

1. Open **Actions -> Build WayDroid ARM64 (Azure ephemeral runner)**.
2. Click **Run workflow**.
3. Select one of your five permitted regions.
4. Select `Standard_E4as_v4` in `polandcentral` for the quota values you supplied. The workflow also offers `Standard_E4_v4` and `Standard_E4s_v3` as alternatives. The workflow uses two build jobs and a 32-GiB swapfile because this 32-GiB VM is below the Android build documentation's recommended physical RAM. Swap can reduce out-of-memory failures but is much slower than RAM and does not guarantee the build will finish.
5. Use `lineage_waydroid_arm64-bp1a-userdebug` for the standard ARM64 product. `arm64_only` targets omit 32-bit compatibility.
6. Leave `Publish release` off for an Actions artifact, or turn it on to create a public GitHub prerelease after a successful build.

The build artifact contains `system.img`, `vendor.img`, `manifest.xml`, `build-info.txt`, `SHA256SUMS`, build status, and a build log. Actions artifacts are retained for 30 days. A public prerelease, when enabled, is permanent until you delete it. A cancelled or forcibly killed build may not upload partial images; the STOP workflow prioritizes terminating the VM and removing billable resources.

The source/build process may take many hours on this constrained 4-vCPU/32-GiB VM. The workflow pins compilation to two jobs, creates a 32-GiB swapfile on the 512-GiB build disk, and sets a 24-hour build-job timeout. Android's recommended physical memory is higher; swap is much slower than RAM and does not guarantee a successful build. An hourly reaper deletes tagged resources older than 30 hours, leaving a six-hour cleanup grace period after the build timeout. Azure compute and disk charges continue for the duration. Use the STOP workflow to terminate a build earlier.

### Manual emergency stop from Azure Cloud Shell

List only WayDroid VMs in the build resource group:

```bash
az vm list --resource-group rg-waydroid-build --show-details \
  --query "[?starts_with(name, 'wd-')].{Name:name,Power:powerState,Location:location}" -o table
```

To stop compute but keep the VM and disks so you can potentially restart it later:

```bash
az vm deallocate --resource-group rg-waydroid-build --name wd-RUN_ID-ATTEMPT
az vm get-instance-view --resource-group rg-waydroid-build --name wd-RUN_ID-ATTEMPT \
  --query "instanceView.statuses[?starts_with(code, 'PowerState/')].displayStatus" -o tsv
```

Replace `RUN_ID-ATTEMPT` with the numeric run ID and attempt from the Actions run (the name format is `wd-<run_id>-<run_attempt>`). Deallocation stops VM compute billing, but managed disks and some network resources can still incur charges. To delete the entire run and its run-specific disks/networking instead, from the repository root run:

```bash
bash scripts/azure/cleanup-run.sh rg-waydroid-build wd-RUN_ID-ATTEMPT
```

**Warning:** the cleanup script permanently deletes that run's VM, OS/data disks and network resources, including any partial build data. It preserves the shared resource group and the long-lived OIDC identity.

## 6. Stop the build at any time

There are two supported ways:

**Normal cancellation:** Open the running build under **Actions** and click **Cancel workflow**. The separate `cleanup` job uses `if: always()` on a GitHub-hosted runner, so cancellation/failure still invokes Azure cleanup. GitHub documents that jobs with `if: always()` continue through workflow cancellation. If the Azure VM creation request itself is still being processed when cancellation happens, a short race is possible; the STOP workflow retries cleanup and the hourly reaper is a final safety net.

**Explicit stop workflow:** Open **Actions -> STOP WayDroid Azure build -> Run workflow**. Enter only the numeric run ID shown in the build run URL. The workflow verifies that the run is this WayDroid build, determines the current rerun attempt automatically, cancels it, and retries VM/resource deletion.

Cleanup deliberately **deallocates and then deletes** the per-run VM, OS disk, data disk, NIC, public IP, NSG, and VNet. This is stronger than merely stopping the VM: managed disks and network resources can continue to incur charges when a VM is only deallocated. The shared resource group and identity are preserved.

An hourly reaper also deletes tagged per-run resources older than 30 hours (including a tagged data disk if VM provisioning never completed) in case a workflow or cleanup job is interrupted. The build job has a 24-hour timeout, leaving a six-hour cleanup grace period. This is a safety net, not a replacement for cancelling a build normally.

## 7. Important limits and troubleshooting

- The ARM64 target does **not** mean the builder itself should be ARM64. This workflow runs the build on an Azure x86-64 Ubuntu VM and compiles ARM64 Android images.
- The workflow follows the repository's `lineage-22.2` instructions. The ARM64 product is present in the upstream Android device tree; the guide's A15 lunch target is adapted from `x86_64` to `arm64`.
- If `lunch` reports that the `bp1a` product is unavailable, rerun with `lineage_waydroid_arm64-userdebug` (or the corresponding `arm64_only` choice). This keeps the target choice explicit rather than silently building a different product.
- If provisioning reports `OperationNotAllowed`, `QuotaExceeded`, or `SkuNotAvailable`, try another listed region/size or request the relevant vCPU quota in Azure. Region access alone does not guarantee quota or current capacity.
- If the build fails on a missing Ubuntu package, inspect `waydroid-artifacts/build.log` and add the dependency there; the WayDroid guide itself asks builders to resolve missing `apt` dependencies as needed.
- Workflow jobs invoke repository shell scripts through `bash`, so they do not depend on Git preserving executable file mode. The cleanup script is idempotent and never deletes the shared resource group. It reports a failure if matching resources remain, so run STOP again if required. The hourly reaper is enabled by GitHub Actions scheduled workflows; scheduled workflows can be delayed by GitHub load.
- Keep the environment variables and App PEM in GitHub Environment settings only. Never add them to `.yml`, `.sh`, issue comments, logs, or a GitHub Release.

## Reference documentation

- [WayDroid-ATV build instructions](https://github.com/WayDroid-ATV/waydroid-builds/blob/main/BUILDING.md)
- [WayDroid-ATV Android 15 ARM64 product list](https://github.com/WayDroid-ATV/android_device_waydroid_waydroid/blob/lineage-22.2/AndroidProducts.mk)
- [Azure login from GitHub Actions using OIDC](https://learn.microsoft.com/azure/developer/github/connect-from-azure-openid-connect)
- [GitHub immutable OIDC subject claims (including the July 15, 2026 change)](https://docs.github.com/en/actions/reference/security/oidc#immutable-subject-claims)
- [Azure CLI `az vm create` disk deletion and existing data-disk options](https://learn.microsoft.com/en-us/cli/azure/vm?view=azure-cli-latest)
- [GitHub App installation tokens](https://github.com/actions/create-github-app-token)
- [GitHub self-hosted runner security guidance](https://docs.github.com/en/actions/how-tos/manage-runners/self-hosted-runners/add-runners)
- [GitHub workflow cancellation behavior](https://docs.github.com/en/actions/reference/workflows-and-actions/workflow-cancellation)


## Student quota configuration

This revision defaults to `Standard_E4as_v4` in `polandcentral`, with alternatives `Standard_E4_v4` and `Standard_E4s_v3`. It pins compilation to two jobs and enables a 32-GiB swapfile on the attached build disk. This is a resource-constrained configuration: 32 GiB RAM is below Android's recommended physical memory and swap does not guarantee success. `Restrictions: []` from `az vm list-skus` is not a capacity guarantee; Azure checks quota and capacity separately.
