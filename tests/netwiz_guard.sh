#!/usr/bin/env bash
# 99-netwiz-guard 的行为断言：判定到伪装后只用 nft 增量插入，绝不重载防火墙。
set -euo pipefail

ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

SRC="$BASE_PATH/files/netwiz/99-netwiz-guard"
sh -n "$SRC"
# 静态断言：只在非注释行里检查，注释里提到"不再调用 firewall reload"是预期的。
body() { grep -v '^[[:space:]]*#' "$SRC"; }
! body | grep -q '/etc/init.d/firewall'
! body | grep -q 'iptables -I'
body | grep -q 'nft insert rule inet fw4 forward ether saddr "\$MACADDR" drop'

BIN="$WORK/bin"
mkdir -p "$BIN" "$WORK/run"
# 把脚本里两个绝对路径重定向到隔离目录。
sed -e "s|/tmp/dhcp.leases|$WORK/leases|" -e "s|/var/run/netwiz-guard.lock|$WORK/run/guard.lock|" \
    "$SRC" >"$WORK/guard"
sh -n "$WORK/guard"

# uci 桩：show firewall 输出 $FW_STATE，add/set/commit 记到 UCI_LOG。
cat >"$BIN/uci" <<'EOF'
#!/bin/sh
echo "uci $*" >>"$UCI_LOG"
case "$*" in
    "-q show firewall") cat "$FW_STATE" ;;
    "-q add firewall rule") : ;;
esac
exit 0
EOF
# nft 桩：记录调用；list chain 成功。
cat >"$BIN/nft" <<'EOF'
#!/bin/sh
echo "nft $*" >>"$NFT_LOG"
exit 0
EOF
cat >"$BIN/logger" <<'EOF'
#!/bin/sh
echo "logger $*" >>"$LOG_LOG"
exit 0
EOF
chmod +x "$BIN"/*
export UCI_LOG="$WORK/uci.log" NFT_LOG="$WORK/nft.log" LOG_LOG="$WORK/logger.log"
export FW_STATE="$WORK/firewall"

cat >"$WORK/leases" <<'EOF'
1798633000 aa:bb:cc:00:00:01 192.168.1.20 phone 01:aa:bb:cc:00:00:01
1798633000 11:22:33:44:55:66 192.168.1.30 phone 01:11:22:33:44:55:66
EOF

run_guard() {
    PATH="$BIN:$PATH" \
        ACTION="${1-add}" MACADDR="${2-aa:bb:cc:00:00:08}" HOSTNAME="${3-phone}" \
        sh "$WORK/guard" || return $?
}

# 只关心写操作：授命查询 uci -q show firewall 也会进 log。
no_writes() {
    ! grep -qE 'uci -q add firewall rule|uci -q set firewall|uci commit firewall' "$UCI_LOG"
}

reset_logs() {
    : >"$UCI_LOG"
    : >"$NFT_LOG"
    : >"$LOG_LOG"
}

# 场景 1：同一主机名换新 MAC，旧 MAC 已在黑名单 → 立刻 nft 插入，且不重载防火墙。
uci_show_state() {
    echo 'firewall.@rule[0]=rule'
    echo "firewall.@rule[0].name='nw_blk_AABBCC000001'"
}
uci_show_state >"$FW_STATE"
rm -rf "$WORK/run/guard.lock"
reset_logs
run_guard add aa:bb:cc:00:00:08 phone
grep -qxF 'uci -q add firewall rule' "$UCI_LOG"
grep -qF 'uci -q set firewall.@rule[-1].name=nw_blk_AABBCC000008' "$UCI_LOG"
grep -qxF 'uci commit firewall' "$UCI_LOG"
grep -qxF 'nft list chain inet fw4 forward' "$NFT_LOG"
grep -qxF 'nft insert rule inet fw4 forward ether saddr aa:bb:cc:00:00:08 drop' "$NFT_LOG"
# 整个执行过程不允许出现任何 firewall reload/restart。
! grep -qE 'firewall( |$).*(reload|restart)' "$UCI_LOG" "$NFT_LOG" "$LOG_LOG"
! grep -q 'iptables' "$NFT_LOG"
grep -q 'Anti-Spoofing' "$LOG_LOG"
echo 'PASS: spoofed MAC is blocked with one live nft rule and no firewall reload'

# 场景 2：新 MAC 已经在黑名单里 → 什么都不做。
{
    echo 'firewall.@rule[0]=rule'
    echo "firewall.@rule[0].name='nw_blk_AABBCC000001'"
    echo 'firewall.@rule[1]=rule'
    echo "firewall.@rule[1].name='nw_blk_AABBCC000008'"
} >"$FW_STATE"
rm -rf "$WORK/run/guard.lock"
reset_logs
run_guard add aa:bb:cc:00:00:08 phone
[[ ! -s "$NFT_LOG" ]]
no_writes
echo 'PASS: already-blocked MAC is a no-op'

# 场景 3：黑名单达到 64 条上限 → 不再新增，写一条日志。
{
    echo 'firewall.@rule[0]=rule'
    echo "firewall.@rule[0].name='nw_blk_AABBCC000001'"
    i=0
    while [ "$i" -lt 64 ]; do
        printf "firewall.@rule[%d].name='nw_blk_DEADBEEF%04d'\n" "$((i + 1))" "$i"
        i=$((i + 1))
    done
} >"$FW_STATE"
rm -rf "$WORK/run/guard.lock"
reset_logs
run_guard add aa:bb:cc:00:00:08 phone
[[ ! -s "$NFT_LOG" ]]
no_writes
grep -q 'block rules reached 64' "$LOG_LOG"
echo 'PASS: block-rule cap stops runaway MAC flapping'

# 场景 4：并发时锁已被占用 → 直接退出，不排队重试。
uci_show_state >"$FW_STATE"
mkdir -p "$WORK/run/guard.lock"
reset_logs
run_guard add aa:bb:cc:00:00:08 phone
[[ ! -s "$NFT_LOG" ]]
no_writes
echo 'PASS: concurrent lease events are merged by the lock'

# 场景 5：非 add/update、缺 MACADDR、HOSTNAME=* 都不动作。
uci_show_state >"$FW_STATE"
rm -rf "$WORK/run/guard.lock"
reset_logs
run_guard del aa:bb:cc:00:00:08 phone
run_guard add "" phone
run_guard add aa:bb:cc:00:00:08 '*'
[[ ! -s "$NFT_LOG" ]]
no_writes
echo 'PASS: non-matching hotplug events exit immediately'
