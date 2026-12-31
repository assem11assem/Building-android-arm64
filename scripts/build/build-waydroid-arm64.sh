#!/usr/bin/env bash
set -Eeuo pipefail

# CI has no interactive terminal; keep tput/envsetup output quiet.
export TERM="${TERM:-dumb}"

ANDROID_VERSION="${ANDROID_VERSION:-16}"
PRODUCT_VARIANT="${PRODUCT_VARIANT:-arm64}"
BUILD_JOBS="${BUILD_JOBS:-1}"
REPO_SYNC_JOBS="${REPO_SYNC_JOBS:-4}"
BUILD_ROOT="${BUILD_ROOT:-/mnt/build}"
SOURCE_DIR="$BUILD_ROOT/android"
CCACHE_DIR="$BUILD_ROOT/ccache"
ARTIFACT_DIR="$GITHUB_WORKSPACE/waydroid-artifacts"
LOG_DIR="$BUILD_ROOT/logs"
LOG_FILE="$LOG_DIR/build.log"
BUILD_START_UTC="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"

# WayDroid-ATV source/manifest branches and Android release IDs are pinned
# explicitly. Android 17 ARM64 is an experimental source build: the upstream
# 2026-10-17 Android 17 release did not publish ARM64 images.
case "$ANDROID_VERSION" in
  16)
    ANDROID_BRANCH="lineage-23.2"
    WAYDROID_BRANCH="lineage-23.2"
    WAYDROID_PATCH_SDK="36"
    RELEASE_ID="bp4a"       # Android 16 QPR2
    ANDROID_LABEL="Android 16 QPR2 / LineageOS 23.2"
    ;;
  17)
    ANDROID_BRANCH="lineage-24.0"
    WAYDROID_BRANCH="lineage-24.0"
    WAYDROID_PATCH_SDK="37"
    RELEASE_ID="cp2a"       # Android 17 QPR0
    ANDROID_LABEL="Android 17 QPR0 / LineageOS 24.0 (experimental ARM64)"
    ;;
  *)
    echo "Unsupported ANDROID_VERSION: $ANDROID_VERSION (choose 16 or 17)" >&2
    exit 2
    ;;
esac

case "$PRODUCT_VARIANT" in
  arm64|arm64_only) ;;
  *) echo "Unsupported PRODUCT_VARIANT: $PRODUCT_VARIANT (choose arm64 or arm64_only)" >&2; exit 2 ;;
esac

LUNCH_TARGET="${LUNCH_TARGET:-lineage_waydroid_${PRODUCT_VARIANT}-${RELEASE_ID}-userdebug}"
EXPECTED_LUNCH_PREFIX="lineage_waydroid_${PRODUCT_VARIANT}-${RELEASE_ID}-"
if [[ "$LUNCH_TARGET" != "$EXPECTED_LUNCH_PREFIX"* ]]; then
  echo "Lunch target '$LUNCH_TARGET' does not match Android $ANDROID_VERSION / $PRODUCT_VARIANT" >&2
  exit 2
fi

if [[ "$(uname -m)" != "x86_64" ]]; then
  echo "The Azure build host must be x86_64; got $(uname -m)" >&2
  exit 2
fi

if [[ ! -d "$BUILD_ROOT" || ! -w "$BUILD_ROOT" ]]; then
  echo "$BUILD_ROOT is not mounted/writable. Check the Azure data disk bootstrap." >&2
  exit 2
fi

mkdir -p "$LOG_DIR" "$CCACHE_DIR" "$ARTIFACT_DIR"
exec > >(tee -a "$LOG_FILE") 2>&1

MEMORY_MONITOR_PID=""

collect_memory_diagnostics() {
  {
    echo
    echo "========== FINAL MEMORY DIAGNOSTICS =========="
    date -u +'%Y-%m-%dT%H:%M:%SZ'
    echo "--- free -h ---"
    free -h || true
    echo "--- swapon --show ---"
    swapon --show || true
    echo "--- /proc/pressure/memory ---"
    cat /proc/pressure/memory 2>/dev/null || true
    echo "--- selected /proc/meminfo ---"
    grep -E '^(MemTotal|MemAvailable|SwapTotal|SwapFree|SwapCached|Zswap|Zswapped):' /proc/meminfo || true
    echo "--- zswap parameters ---"
    if [[ -d /sys/module/zswap/parameters ]]; then
      for f in enabled compressor max_pool_percent shrinker_enabled; do
        [[ -r "/sys/module/zswap/parameters/$f" ]] && printf '%s=' "$f" && cat "/sys/module/zswap/parameters/$f"
      done
    else
      echo "zswap sysfs parameters unavailable"
    fi
    echo "--- cgroup memory events ---"
    cat /sys/fs/cgroup/memory.events 2>/dev/null || true
    cat /sys/fs/cgroup/memory.current 2>/dev/null || true
    cat /sys/fs/cgroup/memory.max 2>/dev/null || true
    echo "--- kernel OOM / kill messages ---"
    sudo journalctl -k -b --no-pager -o short-iso 2>/dev/null | grep -Ei 'out of memory|oom-kill|oom_reaper|killed process|memory cgroup' | tail -n 200 || true
    sudo dmesg -T 2>/dev/null | grep -Ei 'out of memory|oom-kill|oom_reaper|killed process|memory cgroup' | tail -n 200 || true
    echo "========== END MEMORY DIAGNOSTICS =========="
  } >> "$ARTIFACT_DIR/memory-diagnostics.log" 2>&1 || true
}

start_memory_monitor() {
  (
    while :; do
      {
        echo
        echo "========== MEMORY SAMPLE $(date -u +'%Y-%m-%dT%H:%M:%SZ') =========="
        free -h || true
        grep -E '^(MemAvailable|SwapTotal|SwapFree|SwapCached|Zswap|Zswapped):' /proc/meminfo || true
        cat /proc/pressure/memory 2>/dev/null || true
        swapon --show || true
        if [[ -r /sys/fs/cgroup/memory.events ]]; then cat /sys/fs/cgroup/memory.events; fi
      } 2>&1
      sleep 60
    done
  ) >> "$ARTIFACT_DIR/memory-monitor.log" 2>&1 &
  MEMORY_MONITOR_PID=$!
}

finish() {
  rc=$?
  if [[ -n "${MEMORY_MONITOR_PID:-}" ]]; then
    kill "$MEMORY_MONITOR_PID" 2>/dev/null || true
    wait "$MEMORY_MONITOR_PID" 2>/dev/null || true
  fi
  collect_memory_diagnostics
  {
    echo "exit_code=$rc"
    echo "finished_utc=$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
  } > "$ARTIFACT_DIR/build-status.txt" || true
  cp -f "$LOG_FILE" "$ARTIFACT_DIR/build.log" 2>/dev/null || true
  exit "$rc"
}
trap finish EXIT

export DEBIAN_FRONTEND=noninteractive
export TMPDIR="$BUILD_ROOT/tmp"
export CCACHE_DIR
export USE_CCACHE=1
export CCACHE_EXEC=/usr/bin/ccache
mkdir -p "$TMPDIR"

printf '\n=== WayDroid ARM64 Android build ===\n'
printf 'started_utc=%s\n' "$BUILD_START_UTC"
printf 'android_version=%s\nandroid_label=%s\nandroid_branch=%s\nwaydroid_branch=%s\nwaydroid_patch_sdk=%s\nproduct_variant=%s\nlunch_target=%s\nbuild_jobs=%s\nrepo_sync_jobs=%s\n' \
  "$ANDROID_VERSION" "$ANDROID_LABEL" "$ANDROID_BRANCH" "$WAYDROID_BRANCH" "$WAYDROID_PATCH_SDK" "$PRODUCT_VARIANT" "$LUNCH_TARGET" "$BUILD_JOBS" "$REPO_SYNC_JOBS"
printf 'host=%s\n' "$(uname -a)"
printf 'memory='; free -h
printf 'disk='; df -h "$BUILD_ROOT"

sudo apt-get update
sudo apt-get install -y --no-install-recommends \
  bc bison build-essential ccache curl flex g++-multilib gcc-multilib \
  git git-lfs gnupg gperf imagemagick kmod protobuf-compiler \
  python3-protobuf python3-setuptools python3-mako python3-yaml \
  lib32readline-dev lib32z1-dev lib32ncurses-dev libdw-dev libelf-dev libgnutls28-dev \
  liblz4-tool lz4 libssl-dev libxml2 libxml2-utils lzop pngcrush \
  rsync schedtool squashfs-tools unzip xsltproc xxd zip zlib1g-dev \
  erofs-utils libncurses-dev

# unzip is required by Android build rules running inside Soong sbox sandboxes.
# It must be explicitly installed because this bootstrap uses --no-install-recommends.
if ! command -v unzip >/dev/null 2>&1; then
  echo "ERROR: unzip is missing after dependency installation; refusing to start the Android build." >&2
  exit 1
fi
printf 'unzip=%s\n' "$(command -v unzip)"
unzip -v | head -n 1

# The old WayDroid instructions name libsdl1.2-dev; Ubuntu 24.04 may expose
# the compatibility package under a different name. Install the first one
# available, without making the whole build depend on this optional package.
SDL_PACKAGE=""
for candidate in libsdl1.2-dev libsdl1.2-compat-dev libsdl2-dev; do
  if apt-cache show "$candidate" >/dev/null 2>&1; then
    SDL_PACKAGE="$candidate"
    break
  fi
done
if [[ -n "$SDL_PACKAGE" ]]; then
  sudo apt-get install -y --no-install-recommends "$SDL_PACKAGE"
else
  echo "No SDL development package found in this Ubuntu image; continuing."
fi

sudo git lfs install --system
if ! command -v repo >/dev/null 2>&1; then
  sudo curl -fsSL https://storage.googleapis.com/git-repo-downloads/repo -o /usr/local/bin/repo
  sudo chmod 0755 /usr/local/bin/repo
fi

ccache -M 20G

# Stream low-overhead memory samples to the Actions log artifact throughout
# the build. The EXIT handler also records kernel OOM messages if available.
start_memory_monitor

git config --global user.name "WayDroid Azure Builder"
git config --global user.email "waydroid-builder@users.noreply.github.com"

if [[ -e "$SOURCE_DIR/.repo" ]]; then
  echo "A source checkout already exists at $SOURCE_DIR; this workflow expects a fresh per-run data disk." >&2
  exit 2
fi
mkdir -p "$SOURCE_DIR"
cd "$SOURCE_DIR"

repo init -u https://github.com/LineageOS/android.git -b "$ANDROID_BRANCH" --git-lfs
repo sync build/make

export WAYDROID_PATCH_SDK
MANIFEST_SCRIPT="$BUILD_ROOT/generate-waydroid-manifest.sh"
curl -fsSL \
  "https://raw.githubusercontent.com/WayDroid-ATV/android_vendor_waydroid/${WAYDROID_BRANCH}/manifest_scripts/generate-manifest.sh" \
  -o "$MANIFEST_SCRIPT"
bash "$MANIFEST_SCRIPT"

# The Android 16/17 manifests already point external/stagefright-plugins at
# refs/heads/14-x86/ffmpeg-7.1. Check and log the resolved declaration instead
# of applying the old Android 15 one-off rewrite.
STAGEFRIGHT_MANIFEST="$SOURCE_DIR/.repo/local_manifests/02-waydroid.xml"
if [[ -f "$STAGEFRIGHT_MANIFEST" ]]; then
  grep 'path="external/stagefright-plugins"' "$STAGEFRIGHT_MANIFEST" || true
else
  echo "ERROR: WayDroid manifest not found at $STAGEFRIGHT_MANIFEST" >&2
  exit 1
fi

repo sync -j"$REPO_SYNC_JOBS"
source build/envsetup.sh
apply-waydroid-patches
lunch "$LUNCH_TARGET"

# The guide asks for systemimage and vendorimage as separate make targets.
make systemimage -j"$BUILD_JOBS"
make vendorimage -j"$BUILD_JOBS"

OUT_DIR="${ANDROID_PRODUCT_OUT:-}"
if [[ -z "$OUT_DIR" || ! -d "$OUT_DIR" ]]; then
  echo "ANDROID_PRODUCT_OUT is unset or missing after lunch: $OUT_DIR" >&2
  exit 1
fi
for image in system.img vendor.img; do
  if [[ ! -s "$OUT_DIR/$image" ]]; then
    echo "Expected image was not produced: $OUT_DIR/$image" >&2
    exit 1
  fi
  cp --reflink=auto "$OUT_DIR/$image" "$ARTIFACT_DIR/$image"
done

repo manifest -r > "$ARTIFACT_DIR/manifest.xml"
{
  echo "android_version=$ANDROID_VERSION"
  echo "android_label=$ANDROID_LABEL"
  echo "android_branch=$ANDROID_BRANCH"
  echo "waydroid_branch=$WAYDROID_BRANCH"
  echo "waydroid_patch_sdk=$WAYDROID_PATCH_SDK"
  echo "product_variant=$PRODUCT_VARIANT"
  echo "lunch_target=$LUNCH_TARGET"
  echo "build_jobs=$BUILD_JOBS"
  echo "build_host=$(uname -m)"
  echo "started_utc=$BUILD_START_UTC"
  echo "completed_utc=$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
  echo "android_product_out=$OUT_DIR"
  echo "system_image_bytes=$(stat -c '%s' "$ARTIFACT_DIR/system.img")"
  echo "vendor_image_bytes=$(stat -c '%s' "$ARTIFACT_DIR/vendor.img")"
} > "$ARTIFACT_DIR/build-info.txt"
(
  cd "$ARTIFACT_DIR"
  sha256sum system.img vendor.img manifest.xml build-info.txt > SHA256SUMS
)

echo "Build succeeded. Images and checksums are in $ARTIFACT_DIR"
