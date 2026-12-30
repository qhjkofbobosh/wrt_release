#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
ETC="$WORK/etc"
mkdir -p "$ETC/modprobe.d" "$ETC/init.d"
printf '#!/bin/sh\nexit 0\n' >"$ETC/init.d/dropbear"
chmod +x "$ETC/init.d/dropbear"

sh -n "$BASE_PATH/files/uci-defaults/991_custom_settings"

# 将脚本中唯一的绝对路径前缀 /etc/ 重定向到隔离目录，逻辑保持逐字一致。
sed "s|/etc/|$ETC/|g" "$BASE_PATH/files/uci-defaults/991_custom_settings" >"$WORK/settings"

# 模拟首次开机：nf_conntrack 尚未加载，sysctl -n 读取失败。
sysctl() {
    echo "sysctl $*" >>"$WORK/sysctl.log"
    [[ $1 == -n ]] && return 1
    return 0
}
uci() {
    echo "uci $*" >>"$WORK/uci.log"
    [[ $1 == show && $2 == dropbear ]] && echo "dropbear.main.DirectInterface='eth0'"
    [[ $1 == -q && $2 == get && $3 == dropbear.main.DirectInterface ]] && return 1
    return 0
}

cat >"$ETC/sysctl.conf" <<'EOF'
net.netfilter.nf_conntrack_max = 16384
net.netfilter.nf_conntrack_tcp_timeout_established = 432000
kernel.panic = 3
EOF

source "$WORK/settings"
for key in \
    'net.netfilter.nf_conntrack_max = 65536' \
    'net.netfilter.nf_conntrack_tcp_timeout_established = 43200' \
    'net.netfilter.nf_conntrack_tcp_timeout_close_wait = 60' \
    'net.netfilter.nf_conntrack_tcp_timeout_fin_wait = 120' \
    'net.netfilter.nf_conntrack_tcp_timeout_time_wait = 120' \
    'net.netfilter.nf_conntrack_udp_timeout = 30' \
    'net.netfilter.nf_conntrack_udp_timeout_stream = 180' \
    'net.netfilter.nf_conntrack_icmp_timeout = 30' \
    'kernel.panic = 3'; do
    grep -qx "$key" "$ETC/sysctl.conf"
done
[[ $(grep -c '^net\.netfilter\.nf_conntrack_max' "$ETC/sysctl.conf") == 1 ]]
[[ ! -e "$WORK/sysctl.log" ]] || ! grep -q -- '-n net.netfilter.nf_conntrack_max' "$WORK/sysctl.log"
grep -qx 'options nf_conntrack hashsize=16384' "$ETC/modprobe.d/nf_conntrack.conf"
grep -q "uci -q set dropbear.main.DirectInterface=lan" "$WORK/uci.log"
grep -q 'uci -q commit dropbear' "$WORK/uci.log"
! grep -q 'uci delete' "$WORK/uci.log"
echo 'PASS: first-boot conntrack defaults are written without requiring sysctl -n'

cp "$ETC/sysctl.conf" "$WORK/once"
cp "$ETC/modprobe.d/nf_conntrack.conf" "$WORK/modprobe.once"
source "$WORK/settings"
cmp "$ETC/sysctl.conf" "$WORK/once"
cmp "$ETC/modprobe.d/nf_conntrack.conf" "$WORK/modprobe.once"
echo 'PASS: applying conntrack defaults twice leaves identical bytes'

# 校验 set_custom_task 不再注入 drop_caches、清理旧固件遗留项，且不再依赖 boot 阶段 wg show。
source "$BASE_PATH/modules/target_fixes.sh"
BUILD_DIR="$WORK/build"
mkdir -p "$BUILD_DIR/package/base-files/files/etc/init.d"
set_custom_task
init="$BUILD_DIR/package/base-files/files/etc/init.d/custom_task"
sh -n "$init"
! grep -q 'drop_caches' "$init"
! grep -q 'wg show' "$init"
grep -q "sed -i '/drop_caches/d' /etc/crontabs/root" "$init"
grep -q "sed -i '/wireguard_watchdog/d' /etc/crontabs/root" "$init"
! grep -q '/usr/bin/wireguard_watchdog' "$init"
grep -q '/etc/init.d/cron restart' "$init"
grep -q 'enforce_conntrack_settings || true' "$init"
grep -q 'modprobe nf_conntrack' "$init"
grep -q 'sysctl -w' "$init"
! grep -q 'sysctl -e' "$init"
echo 'PASS: custom_task cleans legacy drop_caches/wireguard_watchdog cron entries and does not reschedule them'

# 模拟 S99custom_task 在 nf_conntrack 加载后显式应用并校验参数。
mkdir -p "$WORK/proc" "$WORK/sys"
echo 16384 >"$WORK/proc/nf_conntrack_max"
echo 32768 >"$WORK/sys/hashsize"
sed -n '/^enforce_conntrack_settings() {/,/^}/p' "$init" >"$WORK/enforce.orig"
grep -q '^enforce_conntrack_settings() {' "$WORK/enforce.orig"
sed \
    -e "s|/proc/sys/net/netfilter/nf_conntrack_max|$WORK/proc/nf_conntrack_max|g" \
    -e "s|/sys/module/nf_conntrack/parameters/hashsize|$WORK/sys/hashsize|g" \
    -e "s|/etc/sysctl.conf|$ETC/sysctl.conf|g" \
    "$WORK/enforce.orig" >"$WORK/enforce"
sh -n "$WORK/enforce"

(
    modprobe() { :; }
    logger() { echo "$*" >>"$WORK/enforce.log"; }
    sysctl() {
        if [ "$1" = "-w" ]; then
            echo "$2" >>"$WORK/sysctl_applied.log"
            case "$2" in
                net.netfilter.nf_conntrack_max=*) echo "${2#*=}" >"$WORK/proc/nf_conntrack_max" ;;
            esac
            return 0
        fi
        return 1
    }
    # shellcheck disable=SC1090
    . "$WORK/enforce"
    enforce_conntrack_settings
)
[[ $(cat "$WORK/proc/nf_conntrack_max") == 65536 ]]
[[ $(cat "$WORK/sys/hashsize") == 16384 ]]
grep -qx 'net.netfilter.nf_conntrack_max=65536' "$WORK/sysctl_applied.log"
grep -qx 'net.netfilter.nf_conntrack_tcp_timeout_established=43200' "$WORK/sysctl_applied.log"
grep -q 'conntrack settings applied: nf_conntrack_max=65536' "$WORK/enforce.log"
echo 'PASS: S99custom_task explicitly applies and verifies conntrack sysctl after module load'

# 模块不可用时给出日志并返回非零，而不是静默忽略。
rm -f "$WORK/proc/nf_conntrack_max"
if (
    modprobe() { return 1; }
    logger() { echo "$*" >>"$WORK/enforce_fail.log"; }
    # shellcheck disable=SC1090
    . "$WORK/enforce"
    enforce_conntrack_settings
); then
    echo 'FAIL: missing nf_conntrack proc interface was accepted silently' >&2
    exit 1
fi
grep -q 'nf_conntrack unavailable' "$WORK/enforce_fail.log"
echo 'PASS: unavailable nf_conntrack logs a visible failure'
