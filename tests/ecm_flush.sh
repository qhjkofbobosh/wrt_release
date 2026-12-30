#!/usr/bin/env bash
# 30-ecm-flush：WAN 重拨时只失效 ECM 加速表；仅当 WAN IPv4 地址真的变化时
# 才清 conntrack，避免同 IP 重拨把内网长连接/VPN/下载全部掐断。
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/mods" "$WORK/sys/ecm/ecm_db" "$WORK/proc/net" "$WORK/bin" "$WORK/run"
echo old >"$WORK/sys/ecm/ecm_db/defunct_all"
echo old >"$WORK/proc/net/nf_conntrack"

# 只模拟 `ip -4 addr show dev <iface>`：地址由 FAKE_IP_ADDR 提供。
cat >"$WORK/bin/ip" <<'EOF'
#!/usr/bin/env bash
[ -n "${FAKE_IP_ADDR:-}" ] || exit 0
printf '    inet %s/32 scope global %s\n' "$FAKE_IP_ADDR" "${FAKE_IP_DEV:-}"
EOF
chmod +x "$WORK/bin/ip"

# 将脚本中的绝对路径重定向到隔离目录，行为保持逐字一致。
sed \
    -e "s|/sys/kernel/debug/ecm/ecm_db/defunct_all|$WORK/sys/ecm/ecm_db/defunct_all|g" \
    -e "s|/proc/net/nf_conntrack|$WORK/proc/net/nf_conntrack|g" \
    -e "s|/var/run/ecm-flush|$WORK/run/ecm-flush|g" \
    "$BASE_PATH/files/hotplug.d/iface/30-ecm-flush" >"$WORK/30-ecm-flush"
sh -n "$WORK/30-ecm-flush"

run_hook() {
    : >"$WORK/log"
    (
        set +e
        logger() { echo "$*" >>"$WORK/log"; }
        ACTION="$1" INTERFACE="$2" FAKE_IP_ADDR="${3:-}" FAKE_IP_DEV="${2:-}" \
            PATH="$WORK/bin:$PATH" . "$WORK/30-ecm-flush"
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
run_hook ifdown wan 100.64.0.2
expect_untouched
echo 'PASS: ifdown does not touch ECM/conntrack'

reset_state
run_hook ifup lan 192.168.1.1
expect_untouched
echo 'PASS: non-WAN ifup does not touch ECM/conntrack'

# 首次上线（无历史记录）：只失效 ECM 加速表，不动 conntrack。
reset_state
rm -rf "$WORK/run/ecm-flush"
run_hook ifup pppoe-wan 100.64.0.2
[[ $(cat "$WORK/sys/ecm/ecm_db/defunct_all") == 1 ]]
[[ $(cat "$WORK/proc/net/nf_conntrack") == old ]]
[[ $(cat "$WORK/run/ecm-flush/pppoe-wan") == 100.64.0.2/32 ]]
[[ ! -s "$WORK/log" ]]
echo 'PASS: first WAN ifup only invalidates the ECM acceleration cache'

# 同 IP 重拨（BRAS 最常见情况）：ECM 失效，conntrack 保持不动。
reset_state
run_hook ifup pppoe-wan 100.64.0.2
[[ $(cat "$WORK/sys/ecm/ecm_db/defunct_all") == 1 ]]
[[ $(cat "$WORK/proc/net/nf_conntrack") == old ]]
[[ ! -s "$WORK/log" ]]
echo 'PASS: same-IP redial keeps every established conntrack entry'

# 地址真的变了：才清 conntrack，并写一条日志。
reset_state
run_hook ifup pppoe-wan 100.64.9.9
[[ $(cat "$WORK/sys/ecm/ecm_db/defunct_all") == 1 ]]
[[ $(cat "$WORK/proc/net/nf_conntrack") == f ]]
[[ $(cat "$WORK/run/ecm-flush/pppoe-wan") == 100.64.9.9/32 ]]
grep -q 'address changed 100.64.0.2/32 -> 100.64.9.9/32, conntrack flushed' "$WORK/log"
echo 'PASS: changed WAN address flushes conntrack exactly once'

# 逻辑接口名与 pppoe 实例名各自独立记录，互不干扰。
reset_state
run_hook ifup wan 100.64.1.1
[[ $(cat "$WORK/run/ecm-flush/wan") == 100.64.1.1/32 ]]
run_hook ifup pppoe-wan 100.64.9.9
[[ $(cat "$WORK/proc/net/nf_conntrack") == old ]]
echo 'PASS: per-interface address state is tracked independently'

# 没有 debugfs/proc 接口、或接口暂无 IPv4 时静默跳过且不报错。
reset_state
rm -f "$WORK/sys/ecm/ecm_db/defunct_all" "$WORK/proc/net/nf_conntrack"
run_hook ifup wan 100.64.0.2
[[ ! -s "$WORK/log" ]]
reset_state
run_hook ifup wan ""
[[ $(cat "$WORK/proc/net/nf_conntrack") == old ]]
[[ ! -s "$WORK/log" ]]
echo 'PASS: missing ECM/conntrack interfaces or IPv4 are skipped safely'

# 校验安装函数写入 qualcommax 目标并保留 755 权限。
source "$BASE_PATH/modules/target_fixes.sh"
BUILD_DIR="$WORK/build"
mkdir -p "$BUILD_DIR/target/linux/qualcommax"
install_ecm_flush_hotplug
cmp "$BASE_PATH/files/hotplug.d/iface/30-ecm-flush" \
    "$BUILD_DIR/target/linux/qualcommax/base-files/etc/hotplug.d/iface/30-ecm-flush"
[[ $(stat -c %a "$BUILD_DIR/target/linux/qualcommax/base-files/etc/hotplug.d/iface/30-ecm-flush") == 755 ]]
echo 'PASS: install_ecm_flush_hotplug installs hook with 755 mode'
