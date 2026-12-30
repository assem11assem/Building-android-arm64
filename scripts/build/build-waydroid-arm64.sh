#!/usr/bin/env bash
set -Eeuo pipefail

ANDROID_BRANCH="${ANDROID_BRANCH:-lineage-22.2}"
WAYDROID_BRANCH="${WAYDROID_BRANCH:-lineage-22.2}"
LUNCH_TARGET="${LUNCH_TARGET:-lineage_waydroid_arm64-bp1a-userdebug}"
BUILD_JOBS="${BUILD_JOBS:-$(nproc --all)}"
BUILD_ROOT="${BUILD_ROOT:-/mnt/build}"
SOURCE_DIR="$BUILD_ROOT/android"
CCACHE_DIR="$BUILD_ROOT/ccache"
ARTIFACT_DIR="$GITHUB_WORKSPACE/waydroid-artifacts"
LOG_DIR="$BUILD_ROOT/logs"
LOG_FILE="$LOG_DIR/build.log"
BUILD_START_UTC="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"

case "$LUNCH_TARGET" in
  lineage_waydroid_arm64-bp1a-userdebug|lineage_waydroid_arm64_only-bp1a-userdebug|lineage_waydroid_arm64-userdebug|lineage_waydroid_arm64_only-userdebug) ;;
  *) echo "Unsupported lunch target: $LUNCH_TARGET" >&2; exit 2 ;;
esac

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

finish() {
  rc=$?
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
printf 'android_branch=%s\nwaydroid_branch=%s\nlunch_target=%s\nbuild_jobs=%s\n' \
  "$ANDROID_BRANCH" "$WAYDROID_BRANCH" "$LUNCH_TARGET" "$BUILD_JOBS"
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
  rsync schedtool squashfs-tools xsltproc xxd zip zlib1g-dev \
  erofs-utils libncurses-dev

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

MANIFEST_SCRIPT="$BUILD_ROOT/generate-waydroid-manifest.sh"
curl -fsSL \
  "https://raw.githubusercontent.com/WayDroid-ATV/android_vendor_waydroid/${WAYDROID_BRANCH}/manifest_scripts/generate-manifest.sh" \
  -o "$MANIFEST_SCRIPT"
bash "$MANIFEST_SCRIPT"

repo sync -j"$BUILD_JOBS"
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
  echo "android_branch=$ANDROID_BRANCH"
  echo "waydroid_branch=$WAYDROID_BRANCH"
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
