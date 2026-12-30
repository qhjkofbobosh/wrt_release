#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PROJECT="$WORK/project"
mkdir -p "$PROJECT/wrt_core" "$WORK/bin"
cp "$ROOT/build.sh" "$PROJECT/"
cp -a "$ROOT/wrt_core/compilecfg" "$ROOT/wrt_core/deconfig" "$ROOT/wrt_core/modules" "$PROJECT/wrt_core/"
export RECORD="$WORK/update-argument" MAKE_RECORD="$WORK/make-record"
export PATH="$WORK/bin:$PATH"

cat >"$PROJECT/wrt_core/update.sh" <<'EOF'
#!/usr/bin/env bash
set -e
printf '%s\n' "$3" >"$RECORD"
build_dir=$3
[[ $build_dir == /* ]] || build_dir="$PWD/$build_dir"
mkdir -p "$build_dir/feeds/luci/collections/luci"
mkdir -p "$build_dir/package/emortal/default-settings/files"
printf 'LUCI_DEPENDS:=+luci-light\n' >"$build_dir/feeds/luci/collections/luci/Makefile"
printf 'aarch64_cortex-a53\n' >"$build_dir/package/emortal/default-settings/files/99-distfeeds.conf"
EOF
chmod +x "$PROJECT/wrt_core/update.sh"
cat >"$WORK/bin/make" <<'EOF'
#!/usr/bin/env bash
set -e
[[ $1 == defconfig ]]
cp .config "$MAKE_RECORD.config"
cp feeds/luci/collections/luci/Makefile "$MAKE_RECORD.luci"
cp package/emortal/default-settings/files/99-distfeeds.conf "$MAKE_RECORD.distfeeds"
EOF
chmod +x "$WORK/bin/make"

run_debug() {
    (cd "$PROJECT" && bash ./build.sh "$1" debug) >"$WORK/build.log" 2>&1
}

count=0
for ini in "$PROJECT"/wrt_core/compilecfg/*.ini; do
    device=$(basename "$ini" .ini)
    [[ -f "$PROJECT/wrt_core/deconfig/$device.config" ]] || continue
    run_debug "$device"
    if grep -Eq '^CONFIG_[A-Za-z0-9_-]+=[ymn]#' "$MAKE_RECORD.config"; then
        echo "FAIL: $device contains concatenated configuration lines" >&2
        grep -nE '^CONFIG_[A-Za-z0-9_-]+=[ymn]#' "$MAKE_RECORD.config" >&2
        exit 1
    fi
    count=$((count + 1))
done
echo "PASS: $count device configurations have valid append boundaries"

# Redmi AX6 variants: USB drivers explicitly disabled, NSS/PPE + proxy fragments applied
for dev in redmi_ax6_immwrt redmi_ax6_libwrt; do
    run_debug "$dev"
    for pkg in kmod-usb-core kmod-usb-dwc3 kmod-usb-dwc3-qcom kmod-usb-xhci-hcd \
        kmod-usb2 kmod-usb3 kmod-usb-storage; do
        grep -qx "CONFIG_PACKAGE_${pkg}=n" "$MAKE_RECORD.config"
        ! grep -qx "CONFIG_PACKAGE_${pkg}=y" "$MAKE_RECORD.config"
    done
    ! grep -qx 'CONFIG_PACKAGE_kmod-usb-acm=y' "$MAKE_RECORD.config"
    ! grep -qx 'CONFIG_PACKAGE_usbmuxd=y' "$MAKE_RECORD.config"
    grep -qx 'CONFIG_PACKAGE_luci-app-passwall=y' "$MAKE_RECORD.config"
    for pkg in luci-app-oaf luci-app-vlmcsd smartdns; do
        grep -qx "CONFIG_PACKAGE_${pkg}=n" "$MAKE_RECORD.config"
        ! grep -qx "CONFIG_PACKAGE_${pkg}=y" "$MAKE_RECORD.config"
    done
    grep -qx 'CONFIG_PACKAGE_luci-app-passwall_INCLUDE_SmartDNS=n' "$MAKE_RECORD.config"
    grep -qx 'CONFIG_PACKAGE_zram-swap=y' "$MAKE_RECORD.config"
    grep -qx 'CONFIG_PACKAGE_kmod-zram=y' "$MAKE_RECORD.config"
    for symbol in MKSWAP SWAPON SWAPOFF FEATURE_SWAPON_DISCARD FEATURE_SWAPON_PRI; do
        grep -qx "CONFIG_BUSYBOX_CONFIG_${symbol}=y" "$MAKE_RECORD.config"
    done
done
echo "PASS: Redmi AX6 USB-disabled, removed apps disabled, zram swap enabled and proxy fragment assembly contracts"


cat >"$PROJECT/wrt_core/compilecfg/fixture.ini" <<'EOF'
REPO_URL=https://example.invalid/source.git
REPO_BRANCH=main
BUILD_DIR=fixture-build
CONFIG_FRAGMENTS=fixture
EOF
printf 'CONFIG_TARGET_x86_64=y\nCONFIG_PACKAGE_luci-app-quickfile=y\nCONFIG_FIXTURE_OVERRIDE=n' >"$PROJECT/wrt_core/deconfig/fixture.config"
BASE="$PROJECT/wrt_core/deconfig/common/compile_base.config"
printf 'CONFIG_FIXTURE_BASE=y\nCONFIG_FIXTURE_OVERRIDE=y' >"$BASE"
printf 'CONFIG_FIXTURE_FRAGMENT=y' >"$PROJECT/wrt_core/deconfig/common/fixture.config"
run_debug fixture
grep -qx 'CONFIG_FIXTURE_BASE=y' "$MAKE_RECORD.config"
grep -qx 'CONFIG_FIXTURE_FRAGMENT=y' "$MAKE_RECORD.config"
base_override_line=$(grep -nx 'CONFIG_FIXTURE_OVERRIDE=y' "$MAKE_RECORD.config" | cut -d: -f1)
dev_override_line=$(grep -nx 'CONFIG_FIXTURE_OVERRIDE=n' "$MAKE_RECORD.config" | cut -d: -f1)
[[ -n $base_override_line && -n $dev_override_line && $base_override_line -lt $dev_override_line ]]
[[ ! -s "$MAKE_RECORD.luci" ]]
grep -qx 'aarch64_cortex-a53' "$MAKE_RECORD.distfeeds"
grep -qx 'x86_64' "$PROJECT/fixture-build/package/emortal/default-settings/files/99-distfeeds.conf"
echo "PASS: base-before-device override order, fragments without trailing newlines, and both defconfig hooks"

mkdir "$PROJECT/action_build"
(cd "$PROJECT/wrt_core" && bash ../build.sh fixture debug) >"$WORK/nested.log" 2>&1
[[ $(<"$RECORD") == "$PROJECT/action_build" ]]
[[ -f "$PROJECT/action_build/.config" ]]
echo "PASS: nested invocation resolves the root action_build directory"

ADD_CONFIG_FRAGMENTS=proxy REMOVE_CONFIG_FRAGMENTS=fixture \
    bash "$PROJECT/build.sh" fixture config_preview >"$WORK/preview.log"
grep -q 'Effective fragments: proxy' "$WORK/preview.log"
if (cd "$PROJECT" && ADD_CONFIG_FRAGMENTS=../invalid bash ./build.sh fixture config_preview) >"$WORK/invalid.log" 2>&1; then
    echo "FAIL: invalid fragment name accepted" >&2
    exit 1
fi
grep -q 'invalid config fragment name' "$WORK/invalid.log"
for mode_env in "ADD_CONFIG_FRAGMENTS=compile_base" "REMOVE_CONFIG_FRAGMENTS=compile_base"; do
    if (cd "$PROJECT" && env "$mode_env" bash ./build.sh fixture config_preview) >"$WORK/reserved.log" 2>&1; then
        echo "FAIL: reserved fragment compile_base accepted via $mode_env" >&2
        exit 1
    fi
    grep -q "'compile_base' is always applied and cannot be used as a config fragment" "$WORK/reserved.log"
done
echo "PASS: fragment override, reserved-name, and invalid-name boundaries"

rm -f "$RECORD"
mv "$BASE" "$BASE.saved"
for mode in config_preview container; do
    if (cd "$PROJECT" && bash ./build.sh fixture "$mode") >"$WORK/missing-$mode.log" 2>&1; then
        echo "FAIL: missing base configuration accepted in $mode mode" >&2
        exit 1
    fi
    grep -q 'Base config not found:' "$WORK/missing-$mode.log"
    [[ ! -e "$RECORD" ]]
done
echo "PASS: missing base configuration fails before preview or container work"
