#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
source "$BASE_PATH/modules/custom_feed.sh"
source "$BASE_PATH/modules/feed_fixes.sh"
BUILD_DIR=$(mktemp -d)
trap 'rm -rf "$BUILD_DIR"' EXIT
echo "NetWiz safety fixture: $BUILD_DIR"

pkg="$(get_custom_feed_worktree_dir)/luci-app-netwiz"
mkdir -p "$pkg/root/etc/init.d" "$pkg/root/usr/libexec/rpcd" \
    "$pkg/root/usr/libexec" "$pkg/root/etc/hotplug.d/dhcp"
printf 'old monitor\n' >"$pkg/root/usr/libexec/netwiz-monitor-loop.sh"
printf 'old recovery\n' >"$pkg/root/etc/init.d/netwiz-recovery"
printf '#!/bin/sh\n' >"$pkg/root/usr/libexec/netwiz-autodetect.sh"
touch "$pkg/root/usr/libexec/rpcd/netwiz" "$pkg/root/usr/libexec/rpcd/netwiz_dev" \
    "$pkg/root/etc/init.d/netwiz-monitor" "$pkg/root/etc/init.d/netwiz-watchdog" \
    "$pkg/root/etc/hotplug.d/dhcp/99-netwiz-guard"

install_netwiz_safety
monitor="$pkg/root/usr/libexec/netwiz-monitor-loop.sh"
recovery="$pkg/root/etc/init.d/netwiz-recovery"
guard="$pkg/root/etc/hotplug.d/dhcp/99-netwiz-guard"
[[ ! -e "$pkg/root/usr/libexec/netwiz-autodetect.sh" ]]
cmp "$BASE_PATH/files/netwiz/netwiz-monitor-loop.sh" "$monitor"
cmp "$BASE_PATH/files/netwiz/netwiz-recovery" "$recovery"
# 防伪装脚本必须被本仓库的版本覆盖：上游版本每次命中都 firewall reload。
cmp "$BASE_PATH/files/netwiz/99-netwiz-guard" "$guard"
! grep -q 'init.d/firewall reload' "$guard"
! grep -q 'iptables -I FORWARD' "$guard"
grep -q 'nft insert rule inet fw4 forward' "$guard"
sh -n "$monitor"
sh -n "$recovery"
! grep -q 'netwiz-autodetect' "$monitor"
! grep -q 'netwiz_autodetect.lock' "$monitor"
! grep -q 'ubus call' "$monitor"
! grep -q 'check_wan_link' "$monitor"
grep -q 'sleep 30' "$monitor"
grep -q 'netwiz_rollback_time' "$monitor"
! grep -q 'netwiz-autodetect' "$recovery"
! grep -q 'AUTODETECT_SCRIPT' "$recovery"
! grep -q 'cat /etc/config/network.netwiz_wan_bak' "$recovery"
grep -q 'rm -f /etc/config/network.netwiz_wan_bak' "$recovery"
! grep -q '> /etc/config/network' <<<"$(grep -n 'netwiz_wan_bak' "$recovery")"
echo 'PASS: NetWiz auto-detect removed, monitor sleeps when idle, stale WAN backup is deleted instead of restored'

# 幂等且修复权限时不再依赖已被删除的自动探测脚本。
install_netwiz_safety
cmp "$BASE_PATH/files/netwiz/netwiz-monitor-loop.sh" "$monitor"
cmp "$BASE_PATH/files/netwiz/netwiz-recovery" "$recovery"
cmp "$BASE_PATH/files/netwiz/99-netwiz-guard" "$guard"
fix_netwiz_permissions
for f in "$monitor" "$recovery" "$pkg/root/usr/libexec/rpcd/netwiz" \
    "$pkg/root/usr/libexec/rpcd/netwiz_dev" "$pkg/root/etc/init.d/netwiz-monitor" \
    "$pkg/root/etc/init.d/netwiz-watchdog" "$pkg/root/etc/hotplug.d/dhcp/99-netwiz-guard"; do
    [[ $(stat -c %a "$f") == 755 ]]
done
echo 'PASS: repeated application is idempotent and permissions no longer require netwiz-autodetect.sh'
