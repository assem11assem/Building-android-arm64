# WayDroid ARM64 Android 16/17 builder (Azure ephemeral GitHub Actions runner)

This repository builds WayDroid-ATV ARM64 `system.img` and `vendor.img` images on a disposable Azure x86-64 VM. The VM registers as a one-job GitHub Actions self-hosted runner, builds on a 512-GiB data disk, uploads artifacts, and is then deleted. Azure authentication uses GitHub OIDC; no Azure client secret or certificate is stored in this repository.

## Supported build choices

| Workflow choice | Android / LineageOS | Android source branch | WayDroid manifest branch | Manifest SDK | Lunch release ID | Status |
|---|---|---|---|---:|---|---|
| `16` (default) | Android 16 QPR2 / LineageOS 23.2 | `lineage-23.2` | `lineage-23.2` | 36 | `bp4a` | Recommended first build |
| `17` | Android 17 QPR0 / LineageOS 24.0 | `lineage-24.0` | `lineage-24.0` | 37 | `cp2a` | Experimental ARM64 source build |

The workflow also lets you choose `arm64` or `arm64_only`. The standard `arm64` product is the default. `arm64_only` omits 32-bit compatibility. Product definitions for ARM64 and ARM64-only are present in the corresponding WayDroid device-tree branches.

**Android 17 limitation:** the WayDroid-ATV `20261017` Android 17 QPR0 release explicitly says that ARM64 images are not available. The Android 17 manifest and device tree expose ARM64 source targets, so this workflow can attempt a source build, but the result is experimental and is not an upstream-published ARM64 image. Android 17/API 37 has also been reported to need newer WayDroid host Binder/AIDL support; a successfully built image may not start with an older WayDroid host package. Test Android 16 first.

The upstream `BUILDING.md` currently documents A14/A15 command examples; this package extends its documented process to the actual upstream Android 16/17 manifest generators and ARM64 product definitions. The pinned branches, manifest SDK and lunch release IDs are recorded in `build-info.txt` and `manifest.xml` for every successful build.

## What is and is not secret

- **Azure authentication uses GitHub OIDC.** No Azure client secret, certificate, or Azure private key is placed in this repository or passed to the Android build job.
- Store `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, and `AZURE_RESOURCE_GROUP` as GitHub Environment variables in `azure-build`. These are identifiers/configuration values, not passwords.
- A GitHub App is used to create short-lived runner registration tokens and remove leftover runner registrations. Store its PEM key only as the `GH_RUNNER_APP_PRIVATE_KEY` secret in the protected GitHub Environment. Store the corresponding App Client ID as `GH_RUNNER_APP_CLIENT_ID` variable. Install the App on this repository and grant Repository permissions: Administration **Read and write**, Metadata **Read-only**.
- The GitHub App must be installed on the account that owns this repository and specifically granted access to this repository. Creating the App alone is not sufficient; an uninstalled App causes `GET /repos/OWNER/REPO/installation` to return 404.
- The Android build job does not receive the GitHub App PEM key or Azure OIDC permission. The registration token is short-lived, masked in Actions logs, and used by the VM to register an ephemeral runner.
- The VM has no inbound NSG rule. It connects outbound to GitHub. The runner uses only a unique per-run label and `--no-default-labels`.

Keep the build workflow `workflow_dispatch`-only. Do not add pull-request workflows that execute untrusted code on this self-hosted runner. Anyone who can modify the protected default branch or dispatch trusted workflows must be treated as a privileged maintainer because the VM runner has build-time sudo access.

## Files

- `.github/workflows/waydroid-arm64-build.yml` — provisions the Azure VM, runs the build, uploads artifacts and performs cleanup.
- `.github/workflows/waydroid-stop.yml` — cancels a selected build and retries Azure cleanup.
- `.github/workflows/waydroid-reaper.yml` — hourly removal of abandoned per-run resources older than 30 hours.
- `scripts/azure/bootstrap-azure-oidc.sh` — one-time Entra/OIDC setup.
- `scripts/azure/cleanup-run.sh` — deletes one run's VM and dependent resources.
- `scripts/build/build-waydroid-arm64.sh` — Android 16/17 source sync and ARM64 compilation.

Copy the package contents into the root of your public GitHub repository and preserve the paths. Commit them to the protected default branch.

## 1. Azure OIDC setup (one time)

Open Azure Cloud Shell (Bash), sign in, and select the Azure for Students subscription:

```bash
az login
az account set --subscription '<YOUR-STUDENT-SUBSCRIPTION-ID>'
```

From a trusted checkout of the repository, run:

```bash
bash scripts/azure/bootstrap-azure-oidc.sh OWNER/REPOSITORY rg-waydroid-build polandcentral auto
```

Replace `OWNER/REPOSITORY` with the exact repository name. The script creates a dedicated resource group, Entra application/service principal, GitHub federated credential, and grants Contributor only on that resource group. It prints four values for the GitHub Environment variables:

- `AZURE_CLIENT_ID`
- `AZURE_TENANT_ID`
- `AZURE_SUBSCRIPTION_ID`
- `AZURE_RESOURCE_GROUP`

If the resource group and Entra identity already exist, the setup script is intended to reuse them. It does not store an Azure client secret.

Resource providers must be registered once by an authorized subscription user. In Cloud Shell:

```bash
az provider register --namespace Microsoft.Compute --wait
az provider register --namespace Microsoft.Network --wait
```

Verify:

```bash
az provider show --namespace Microsoft.Compute --query registrationState -o tsv
az provider show --namespace Microsoft.Network --query registrationState -o tsv
```

Both should report `Registered`.

## 2. GitHub App and Environment

Create a GitHub App under the owner account. The Homepage URL can be the repository URL; no website or callback server is required. Disable the webhook. Install the App on `OWNER/REPOSITORY` using **Only select repositories**.

App permissions:

| Repository permission | Access |
|---|---|
| Administration | Read and write |
| Metadata | Read-only |

Create the GitHub Environment `azure-build`. Add the four Azure values above as **variables**, then add:

- Variable: `GH_RUNNER_APP_CLIENT_ID`
- Secret: `GH_RUNNER_APP_PRIVATE_KEY` (the complete PEM contents for the same installed App)

Do not commit the PEM key, Azure credential files, or tokens.

## 3. Azure Student VM quota configuration

The supplied quota results showed a total regional vCPU limit of 6 and a four-vCPU quota for these older VM families. Exact SKU availability was checked using `az vm list-skus`:

| Region | VM size | vCPUs | RAM | Reported SKU restriction |
|---|---|---:|---:|---|
| Poland Central | `Standard_E4as_v4` | 4 | 32 GiB | None (`Restrictions: []`) |
| Poland Central | `Standard_E4_v4` | 4 | 32 GiB | None (`Restrictions: []`) |
| Poland Central | `Standard_E4s_v3` | 4 | 32 GiB | None (`Restrictions: []`) |
| Spain Central | `Standard_E4_v4` | 4 | 32 GiB | None (`Restrictions: []`) |

The workflow defaults to `Standard_E4as_v4` in `polandcentral`; the other two Poland candidates are offered as alternatives. `Restrictions: []` is not a capacity reservation: Azure can still reject deployment for quota or regional capacity. The workflow does not request or raise quota.

The VM uses Ubuntu 24.04, a 128-GiB OS disk and a 512-GiB Premium SSD data disk. The data disk holds the checkout, ccache, a 48-GiB SSD-backed swapfile and outputs. The host is x86-64; the resulting Android images are ARM64.

### Memory pressure and compressed swap

The bootstrap configures **zswap** in front of the SSD-backed swapfile; it does not create a separate zram swap device. zswap is demand-driven: pages are compressed when the kernel swaps them out, not continuously recompressed in the background. The default settings in this workflow are:

- Compressor: selectable at dispatch; `lz4` is the default for lower CPU overhead, while `zstd` is available for a higher compression ratio at a higher CPU cost.
- Maximum compressed-pool size: 25% of physical RAM (about 8 GiB on this VM); this is a cap, not a reservation.
- zswap shrinker: enabled when the kernel exposes the setting.
- `vm.swappiness=100` to make swap reclaim more willing under sustained pressure.

On this four-vCPU VM, `lz4` is the recommended starting point because it spends fewer CPU cycles compressing pages. Try `zstd` only if the memory-pressure reduction outweighs its extra CPU cost. Compare the Siso `memory stall` rate and build throughput. The build log's `memory stall N ms/s` comes from Chromium Siso sampling Linux PSI memory `some` once per second. For example, 800 ms/s means at least one task was stalled on memory for about 80% of that sample second; it is not by itself a fatal error and does not mean every task was stalled. Check `/proc/pressure/memory`, `/proc/meminfo`, `swapon --show`, and `/sys/module/zswap/parameters/` when diagnosing pressure.

## 4. Run a build

Open **Actions -> Build WayDroid ARM64 (Azure ephemeral runner) -> Run workflow**.

Recommended first run:

- Region: `polandcentral`
- VM size: `Standard_E4as_v4`
- Android version: `16` (Android 16 QPR2 / LineageOS 23.2)
- Product variant: `arm64`
- Swap compressor: `lz4` (try `zstd` only when testing higher compression)
- Publish release: `false`

Android 17 selects LineageOS 24.0 and QPR0 `cp2a`; treat that run as experimental. Do not select Android 17 expecting an upstream-published ARM64 image—the workflow compiles one from the ARM64 source product if the source build succeeds.

The build defaults to one compilation job (selectable as 1 or 2 in workflow inputs), uses four parallel `repo sync` jobs, and has a 48-GiB swapfile on the data disk. 32 GiB physical RAM is below Google's AOSP build recommendation of 64 GiB; swap is much slower than RAM and does not guarantee success. The build job has a 24-hour timeout. A cold source sync plus compile may exceed that limit on a four-vCPU VM.

### Diagnosing exit 137 / OOM kills

Exit code 137 means the process received SIGKILL; during a memory-bound Soong bootstrap with high Linux PSI memory stalls, the kernel OOM killer or a cgroup memory limit is the leading suspect. It is not proven until kernel/cgroup evidence is collected. This workflow records periodic `memory-monitor.log` samples and a final `memory-diagnostics.log` with swap status, zswap parameters, PSI, cgroup `memory.events`, and kernel OOM messages. These files are uploaded with the build artifact when the Actions job remains alive long enough to upload.

The `298/298` count in the Soong output is the bootstrap Ninja graph/tool generation phase, not completion of the full Android image build. If `soong_build` is killed while analyzing `Android.bp`, the `systemimage`/`vendorimage` targets have not yet begun.

Try one build with `build_jobs=1` and the default `lz4` zswap compressor. Repository synchronization remains at four jobs so the slower single-job setting only affects compilation. A 48-GiB SSD swapfile is a safety net, not equivalent to 48 GiB of RAM; if sustained swapping continues, the build may become extremely slow. Google's AOSP host guidance specifies at least 64 GiB RAM. For reliable full builds, use a host with 64 GiB or more physical RAM.

A successful Actions artifact includes `system.img`, `vendor.img`, the pinned `manifest.xml`, `build-info.txt`, `SHA256SUMS`, build status and build log. Artifacts are retained for 30 days. Publishing is optional; if enabled, the images are uploaded to a public GitHub prerelease.

## 5. Live logs

Open the running workflow under **Actions**, select the job **Sync and compile Android 16/17 ARM64 images**, and expand its steps. Source synchronization and the actual `make systemimage` / `make vendorimage` output stream into the step log. The VM also writes a full log under `/mnt/build/logs/build.log`; it is copied into the artifact directory when the build script exits normally.

## 6. Stop or delete a build at any time

**Preferred:** Actions -> **STOP WayDroid Azure build** -> Run workflow, and enter the numeric build run ID. The STOP workflow validates that run belongs to this build, cancels it, and retries deletion of that run's resources.

You can also press **Cancel workflow** on the original run. The `cleanup` job uses `always()` on a GitHub-hosted runner. If cancellation races with an in-flight Azure deployment, run STOP again; the hourly reaper is an additional safety net.

From Azure Cloud Shell, list active VMs:

```bash
az vm list --resource-group rg-waydroid-build --show-details \
  --query "[?starts_with(name, 'wd-')].{Name:name,Power:powerState,Location:location}" -o table
```

To stop compute but retain disks for possible restart:

```bash
az vm deallocate --resource-group rg-waydroid-build --name wd-RUN_ID-ATTEMPT
```

Deallocation stops VM compute billing, but disks and some networking resources may continue to incur charges. To delete the entire run, from the repository checkout:

```bash
bash scripts/azure/cleanup-run.sh rg-waydroid-build wd-RUN_ID-ATTEMPT
```

**Deletion permanently removes that run's VM, OS disk, data disk and networking resources, including the source tree, ccache and partial outputs.** It does not delete the shared resource group or OIDC identity.

The hourly reaper removes tagged resources older than 30 hours. It is a backstop, not a replacement for pressing STOP. Scheduled GitHub workflows can be delayed by GitHub load.

## 7. Important runtime caveat for Android 17

A successful build only proves that the images compiled. It does not prove that the installed WayDroid host package supports Android API 37's Binder/AIDL interfaces. Community reports have identified AIDL6/interface compatibility issues with older WayDroid host versions. Before attempting Android 17 on the Raspberry Pi, check/update the host WayDroid package and keep a known-good Android 16 image available.

## References

- [WayDroid-ATV build guide](https://github.com/WayDroid-ATV/waydroid-builds/blob/main/BUILDING.md)
- [WayDroid-ATV Android 16 manifest generator](https://github.com/WayDroid-ATV/android_vendor_waydroid/blob/lineage-23.2/manifest_scripts/generate-manifest.sh)
- [WayDroid-ATV Android 17 manifest generator](https://github.com/WayDroid-ATV/android_vendor_waydroid/blob/lineage-24.0/manifest_scripts/generate-manifest.sh)
- [Android 16 ARM64 product definitions](https://github.com/WayDroid-ATV/android_device_waydroid_waydroid/blob/lineage-23.2/AndroidProducts.mk)
- [Android 17 ARM64 product definitions](https://github.com/WayDroid-ATV/android_device_waydroid_waydroid/blob/lineage-24.0/AndroidProducts.mk)
- [Android 17 QPR0 upstream release notes](https://github.com/WayDroid-ATV/waydroid-builds/releases/tag/20261017)
- [Azure OIDC for GitHub Actions](https://learn.microsoft.com/azure/developer/github/connect-from-azure-openid-connect)
- [GitHub App token action](https://github.com/actions/create-github-app-token)

### Build failure: `unzip: command not found`

The build bootstrap explicitly installs the Ubuntu `unzip` package. This is required by Soong sandboxed resource-generation rules. The VM setup uses `apt-get --no-install-recommends`, so `unzip` must remain in the explicit package list; it is not enough for it to appear as an Ubuntu recommended package. The script verifies `command -v unzip` before starting the build.
