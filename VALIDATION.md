# Validation status

Static checks performed for the Android 16/17 edition:

- Workflow YAML syntax checked with PyYAML.
- Every inline workflow shell block checked with `bash -n`.
- All standalone shell scripts checked with `bash -n`.
- Embedded cloud-init bootstrap extracted and checked with `bash -n`.
- ZIP archive integrity checked after packaging.
- Credential hygiene scan performed: no PEM/key/certificate files or embedded Azure client secrets, GitHub PATs, or private-key headers.
- Confirmed Android 16 QPR2 source branch `lineage-23.2`, WayDroid manifest branch `lineage-23.2`, manifest SDK 36, and ARM64 product definitions from upstream raw files.
- Confirmed Android 17 QPR0 source branch `lineage-24.0`, WayDroid manifest branch `lineage-24.0`, manifest SDK 37, and ARM64 product definitions from upstream raw files.
- Confirmed Android 16/17 manifests use `refs/heads/14-x86/ffmpeg-7.1` for `external/stagefright-plugins`; the obsolete Android 15 patch is removed.
- Confirmed the upstream Android 17 QPR0 release notice says ARM64 images are not available. Android 17 ARM64 is therefore marked experimental in the workflow and documentation.
- Confirmed the workflow remains manual-only and retains per-run cleanup, STOP, and stale-resource reaper jobs.

Not performed:

- No Azure resource deployment, GitHub App authentication, OIDC exchange, live GitHub Actions run, or Android compile was executed.
- No live capacity reservation was made in Azure.
- Android 17 image runtime compatibility was not tested on a Raspberry Pi 5; older WayDroid hosts have reported API 37 Binder/AIDL compatibility issues.
- `actionlint` and `shellcheck` were not available in the local validation environment.

## Constrained Azure student configuration

- Default VM: `Standard_E4as_v4` in `polandcentral`.
- Alternatives: `Standard_E4_v4`, `Standard_E4s_v3`.
- Build parallelism: 2 jobs.
- Swap: 32 GiB on the 512-GiB build data disk.
- Build-job timeout: 24 hours.
- Stale-resource reaper threshold: 30 hours.
- 32 GiB RAM is below the usual Android build recommendation; swap does not guarantee a successful build.


## Compressed swap update

- The VM already uses a 32-GiB swapfile on its attached Premium SSD data disk.
- Added zswap in front of that swapfile instead of creating a separate zram device.
- Configures a selectable lz4 (default) or zstd compressor, a 25% maximum zswap pool, shrinker where available, and swappiness 80.
- Bootstrap logs the active compressor, swap devices, and initial memory PSI.
- zswap is configured at provisioning time; no bootloader change or extra reboot is needed.
- Static shell/YAML checks are required after this update; no live Azure VM or Android build has been run as part of this package edit.


## Memory-pressure revision

- Workflow compile parallelism is selectable as 1 or 2 and defaults to 1; repository sync stays at 4 jobs.
- SSD-backed swapfile increased from 32 GiB to 48 GiB.
- zswap remains enabled where supported, with LZ4 as the default compressor, 25% pool cap and shrinker enabled.
- `vm.swappiness` is set to 100.
- Build script records periodic memory/PSI/swap/cgroup samples and final kernel OOM diagnostics in `memory-monitor.log` and `memory-diagnostics.log`.
- Static YAML and shell syntax checks must be rerun before use.
- No live Azure VM deployment or Android build has been executed as part of this package preparation.


## Follow-up dependency fix from run 52963773807

The uploaded build log showed the actual Ninja failure was `sbox_command.0.bash: line 1: unzip: command not found` (exit 127), not an OOM kill. The bootstrap now explicitly installs `unzip` despite using `--no-install-recommends`, verifies it is on PATH before invoking the build, and documents this dependency. The run's memory monitor separately showed sustained memory pressure (peak observed swap usage approximately 41 GiB; minimum MemAvailable approximately 1.04 GiB), but its final memory diagnostics showed no active OOM condition at exit.
