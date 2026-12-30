#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/mods" "$WORK/sys/ecm/ecm_db" "$WORK/proc/net" "$WORK/bin"
echo old >"$WORK/sys/ecm/ecm_db/defunct_all"
echo old >"$WORK/proc/net/nf_conntrack"

# 将脚本中的绝对路径重定向到隔离目录，行为保持逐字一致。
sed \
    -e "s|/sys/kernel/debug/ecm/ecm_db/defunct_all|$WORK/sys/ecm/ecm_db/defunct_all|g" \
    -e "s|/proc/net/nf_conntrack|$WORK/proc/net/nf_conntrack|g" \
    "$BASE_PATH/files/hotplug.d/iface/30-ecm-flush" >"$WORK/30-ecm-flush"
sh -n "$WORK/30-ecm-flush"

run_hook() {
    : >"$WORK/log"
    (
        action=$1
        iface=$2
        logger() { echo "$*" >>"$WORK/log"; }
        ACTION="$action" INTERFACE="$iface" . "$WORK/30-ecm-flush"
    )
}

reset_state() {
    echo old >"$WORK/sys/ecm/ecm_db/defunct_all"
    echo old >"$WORK/proc/net/nf_conntrack"
}

expect_untouched() {
    [[ $(cat "$WORK/sys/ecm/ecm_db/defunct_all") == old ]]
    [[ $(cat "$WORK/proc/net/nf_conntrack") == old ]]
    [[ ! -s "$WORK/log" ]]
}

reset_state
run_hook ifdown wan
expect_untouched
echo 'PASS: ifdown does not flush ECM/conntrack'

reset_state
run_hook ifup lan
expect_untouched
echo 'PASS: non-WAN ifup does not flush ECM/conntrack'

for iface in wan wan6 wan_pppoe pppoe-wan; do
    reset_state
    run_hook ifup "$iface"
    [[ $(cat "$WORK/sys/ecm/ecm_db/defunct_all") == 1 ]]
    [[ $(cat "$WORK/proc/net/nf_conntrack") == f ]]
    grep -q "ecm-flush WAN $iface ifup: flushed ECM/conntrack state" "$WORK/log"
done
echo 'PASS: WAN-family ifup flushes both ECM defunct table and conntrack'

# 缺少 debugfs/proc 接口时静默跳过且不报错。
rm -f "$WORK/sys/ecm/ecm_db/defunct_all" "$WORK/proc/net/nf_conntrack"
: >"$WORK/log"
(
    logger() { echo "$*" >>"$WORK/log"; }
    ACTION=ifup INTERFACE=wan . "$WORK/30-ecm-flush"
)
[[ ! -s "$WORK/log" ]]
echo 'PASS: missing ECM/conntrack interfaces are skipped safely'

# 校验安装函数写入 qualcommax 目标并保留 755 权限。
source "$BASE_PATH/modules/target_fixes.sh"
BUILD_DIR="$WORK/build"
mkdir -p "$BUILD_DIR/target/linux/qualcommax"
install_ecm_flush_hotplug
cmp "$BASE_PATH/files/hotplug.d/iface/30-ecm-flush" \
    "$BUILD_DIR/target/linux/qualcommax/base-files/etc/hotplug.d/iface/30-ecm-flush"
[[ $(stat -c %a "$BUILD_DIR/target/linux/qualcommax/base-files/etc/hotplug.d/iface/30-ecm-flush") == 755 ]]
echo 'PASS: install_ecm_flush_hotplug installs hook with 755 mode'
