#!/usr/bin/env bash
# 品牌字段：os-release / device_info / openwrt_release / banner 都不能再留
# Generic、v0、Dave's Guitar 或 immortalwrt 的链接。
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

SRC="$BASE_PATH/files/uci-defaults/994_branding"
sh -n "$SRC"

ETC="$WORK/etc"
mkdir -p "$ETC"
cat >"$ETC/os-release" <<'EOF'
NAME="LibWrt"
VERSION="25.12-SNAPSHOT"
ID="libwrt"
ID_LIKE="lede openwrt"
PRETTY_NAME="LibWrt 25.12-SNAPSHOT"
VERSION_ID="25.12-snapshot"
HOME_URL="https://immortalwrt.org/"
BUG_URL="https://github.com/immortalwrt/immortalwrt/issues"
SUPPORT_URL="https://github.com/immortalwrt/immortalwrt/discussions"
FIRMWARE_URL="https://downloads.immortalwrt.org/"
BUILD_ID="r0-f82a549"
OPENWRT_DEVICE_MANUFACTURER="LibWrt"
OPENWRT_DEVICE_MANUFACTURER_URL="https://immortalwrt.org/"
OPENWRT_DEVICE_PRODUCT="Generic"
OPENWRT_DEVICE_REVISION="v0"
EOF
cat >"$ETC/device_info" <<'EOF'
DEVICE_MANUFACTURER='LibWrt'
DEVICE_MANUFACTURER_URL='https://immortalwrt.org/'
DEVICE_PRODUCT='Generic'
DEVICE_REVISION='v0'
EOF
cat >"$ETC/openwrt_release" <<'EOF'
DISTRIB_ID='LibWrt'
DISTRIB_RELEASE='25.12-SNAPSHOT'
DISTRIB_REVISION='r0-f82a549'
DISTRIB_TARGET='qualcommax/ipq807x'
DISTRIB_ARCH='aarch64_cortex-a53'
DISTRIB_DESCRIPTION='LibWrt 25.12-SNAPSHOT r0-f82a549'
EOF
cat >"$ETC/banner" <<'EOF'
 __           ____    Commercial         __      
/\ \       __/\  _`\       Prohibition  /\ \__   
\ \ \     /\_\ \ \L\ \  __  __  __  _ __\ \ ,_\  
 ------------------------------------------------------
 LibWrt 25.12-SNAPSHOT, r0-f82a549 Dave's Guitar
 ------------------------------------------------------
EOF
cat >"$ETC/banner.failsafe" <<'EOF'
================= FAILSAFE MODE active ================
* firstboot	     reset settings to factory defaults
EOF
cp "$ETC/banner.failsafe" "$WORK/banner.failsafe.orig"

sed "s|/etc/|$ETC/|g" "$SRC" >"$WORK/branding"

run_once() {
    PATH="$WORK/bin:$PATH" sh "$WORK/branding"
}

mkdir -p "$WORK/bin"

run_once

grep -q '^HOME_URL="https://github.com/qhjkofbobosh/wrt_release"$' "$ETC/os-release"
grep -q '^BUG_URL="https://github.com/qhjkofbobosh/wrt_release/issues"$' "$ETC/os-release"
grep -q '^SUPPORT_URL="https://github.com/qhjkofbobosh/wrt_release/discussions"$' "$ETC/os-release"
grep -q '^FIRMWARE_URL="https://github.com/qhjkofbobosh/wrt_release/releases"$' "$ETC/os-release"
grep -q '^OPENWRT_DEVICE_MANUFACTURER="Redmi"$' "$ETC/os-release"
grep -q '^OPENWRT_DEVICE_PRODUCT="Redmi AX6"$' "$ETC/os-release"
grep -q '^OPENWRT_DEVICE_REVISION="v1"$' "$ETC/os-release"
! grep -qi 'immortalwrt' "$ETC/os-release"
echo 'PASS: os-release no longer advertises immortalwrt/Generic/v0'

grep -q "^DEVICE_MANUFACTURER='Redmi'$" "$ETC/device_info"
grep -q "^DEVICE_PRODUCT='Redmi AX6'$" "$ETC/device_info"
grep -q "^DEVICE_REVISION='v1'$" "$ETC/device_info"
! grep -qi 'immortalwrt' "$ETC/device_info"
echo 'PASS: device_info matches the real hardware'

grep -q "DISTRIB_DESCRIPTION='LibWrt 25.12-SNAPSHOT (Redmi AX6 self-built)'" "$ETC/openwrt_release"
grep -q "^DISTRIB_ID='LibWrt'$" "$ETC/openwrt_release"
echo 'PASS: openwrt_release description carries the device name'

grep -q 'LibWrt 25.12-SNAPSHOT  |  Redmi AX6  |  self-built' "$ETC/banner"
! grep -q "Dave's Guitar" "$ETC/banner"
# banner 的 ASCII 图形与分隔线保持原样（行数不变，只有信息行被替换）。
[[ $(wc -l <"$ETC/banner") == 6 ]]
cmp "$ETC/banner.failsafe" "$WORK/banner.failsafe.orig"
echo 'PASS: login banner drops the upstream kernel codename and keeps the art'

cp "$ETC/os-release" "$WORK/os-release.once"
cp "$ETC/banner" "$WORK/banner.once"
run_once
cmp "$ETC/os-release" "$WORK/os-release.once"
cmp "$ETC/banner" "$WORK/banner.once"
echo 'PASS: branding rewrite is idempotent'

# 没有分隔线结构的 banner 原样保留，脚本不报错。
printf 'weird banner without separators\n' >"$ETC/banner"
run_once
grep -qx 'weird banner without separators' "$ETC/banner"
echo 'PASS: unexpected banner layout is left untouched'
