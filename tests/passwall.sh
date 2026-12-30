#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
source "$BASE_PATH/modules/custom_feed.sh"
source "$BASE_PATH/modules/passwall_fixes.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
BUILD_DIR="$WORK/build"
echo "PassWall fixture: $BUILD_DIR"

pkg="$(get_custom_feed_worktree_dir)/luci-app-passwall"
nftables="$pkg/root/usr/share/passwall/nftables.sh"
mkdir -p "$(dirname "$nftables")" "$pkg/root/usr/share/passwall/rules"
printf 'stale\n' >"$pkg/root/usr/share/passwall/rules/chnlist"
# 使用真实上游片段并按原始行号填充前导空行，确保零模糊补丁行号有效。
awk 'NR==1 { for (i=0; i<1760; i++) print "" } { print }' \
    "$ROOT/tests/fixtures/passwall-nftables-gen_include.sh" >"$nftables"
cp "$nftables" "$WORK/nftables.orig"

apply_passwall_fixes
[[ ! -s "$pkg/root/usr/share/passwall/rules/chnlist" ]]
sh -n "$nftables"
grep -Fq 'passwall_guard() {' "$nftables"
grep -Fq 'nft delete table inet passwall 2>/dev/null' "$nftables"
grep -Fq 'pid=$(sed -n '\''1p'\'' "$f" 2>/dev/null)' "$nftables"
grep -Fq "*'/bin/xray'*" "$nftables"
echo 'PASS: PassWall include guard patch applies with zero fuzz and edits nftables.sh cleanly'

cp "$nftables" "$WORK/nftables.once"
apply_passwall_fixes
cmp "$WORK/nftables.once" "$nftables"
echo 'PASS: repeated PassWall fixes leave nftables.sh unchanged'

# 使用补丁后的真实 gen_include() 生成 include 脚本并验证四种运行场景。
mkdir -p "$WORK/bin" "$WORK/pwstate" "$WORK/var/etc"
cat >"$WORK/bin/nft" <<'EOF'
#!/bin/sh
echo "$*" >>"$NFTLOG"
case "$*" in
    "list table inet passwall") echo "table inet passwall { }" ;;
    "list chain inet passwall mangle_prerouting")
        if [ "${NFT_HAS_CHAIN:-0}" = "1" ]; then
            echo "chain mangle_prerouting { jump PSW_DIVERT }"
        fi
        ;;
esac
exit 0
EOF
cat >"$WORK/bin/uci" <<'EOF'
#!/bin/sh
case "$*" in
    *"@global[0].enabled") echo "${UCI_ENABLED:-0}" ;;
    *"@global[0].acl_enable") echo "${UCI_ACL:-0}" ;;
esac
exit 0
EOF
cat >"$WORK/bin/update-sets" <<'EOF'
#!/bin/sh
echo "$1" >>"$UPDATELOG"
EOF
chmod +x "$WORK/bin/nft" "$WORK/bin/uci" "$WORK/bin/update-sets"

TMP_PATH="$WORK/pwstate"
FWI="$WORK/var/etc/passwall.include"
NFTABLE_NAME="inet passwall"
MY_PATH="$WORK/bin/update-sets"
flush_include() {
    echo '#!/bin/sh' >"$FWI"
}
# shellcheck disable=SC1090
source "$nftables"

run_gen_include() {
    PATH="$WORK/bin:$PATH" NFTLOG="$WORK/nft.log" UPDATELOG="$WORK/update.log" \
        NFT_HAS_CHAIN="${NFT_HAS_CHAIN:-0}" gen_include
    sh -n "$FWI"
    sed "s|/tmp/etc/passwall|$WORK/etc/passwall|g" "$FWI" >"$WORK/include.sh"
}

run_include() {
    env PATH="$WORK/bin:$PATH" NFTLOG="$WORK/nft.log" UPDATELOG="$WORK/update.log" \
        NFT_HAS_CHAIN="${NFT_HAS_CHAIN:-0}" UCI_ENABLED="${UCI_ENABLED:-0}" UCI_ACL="${UCI_ACL:-0}" \
        sh -c '. "$1"' sh "$WORK/include.sh"
}

run_gen_include
grep -Fq "nft -f \"$TMP_PATH/PSW_RULE.nft\" || return 1" "$WORK/include.sh"

# 1) 配置未启用：删除残留表，不恢复任何规则。
: >"$WORK/nft.log"
: >"$WORK/update.log"
UCI_ENABLED=0 UCI_ACL=0 NFT_HAS_CHAIN=0 run_include
grep -Fqx 'delete table inet passwall' "$WORK/nft.log"
! grep -q -- '-f ' "$WORK/nft.log"
[[ ! -s "$WORK/update.log" ]]
echo 'PASS: disabled PassWall include deletes stale table instead of restoring rules'

# 2) 配置启用但核心进程不存在（被 OOM 杀掉）：同样清理残留表。
mkdir -p "$WORK/etc/passwall/script_func"
printf '999999\n0\n\x27/tmp/etc/passwall/bin/xray\x27 -c x.json\n' \
    >"$WORK/etc/passwall/script_func/stale"
: >"$WORK/nft.log"
: >"$WORK/update.log"
UCI_ENABLED=1 UCI_ACL=0 NFT_HAS_CHAIN=0 run_include
grep -Fqx 'delete table inet passwall' "$WORK/nft.log"
! grep -q -- '-f ' "$WORK/nft.log"
[[ ! -s "$WORK/update.log" ]]
echo 'PASS: enabled PassWall with dead proxy core deletes stale table'

# 3) 配置启用且核心存活但表丢失：从快照恢复并更新集合。
sleep 30 &
live_pid=$!
disown "$live_pid" 2>/dev/null || true
cleanup_live() { kill "$live_pid" 2>/dev/null || true; }
trap 'cleanup_live; rm -rf "$WORK"' EXIT
rm -f "$WORK/etc/passwall/script_func"/*
{
    printf '%s\n' "$live_pid" 0
    printf '%s\n' "'/tmp/etc/passwall/bin/xray' -c x.json"
} >"$WORK/etc/passwall/script_func/live"
: >"$WORK/nft.log"
: >"$WORK/update.log"
UCI_ENABLED=1 UCI_ACL=0 NFT_HAS_CHAIN=0 run_include
grep -Fq -- "-f $TMP_PATH/PSW_RULE.nft" "$WORK/nft.log"
grep -Fqx 'update_lan_sets' "$WORK/update.log"
grep -Fqx 'update_wan_sets' "$WORK/update.log"
! grep -Fqx 'delete table inet passwall' "$WORK/nft.log"

# 4) 配置启用、核心存活、表也存在：只刷新集合，不重复导入快照。
: >"$WORK/nft.log"
: >"$WORK/update.log"
UCI_ENABLED=1 UCI_ACL=0 NFT_HAS_CHAIN=1 run_include
! grep -q -- '-f ' "$WORK/nft.log"
! grep -Fqx 'delete table inet passwall' "$WORK/nft.log"
grep -Fqx 'update_lan_sets' "$WORK/update.log"
grep -Fqx 'update_wan_sets' "$WORK/update.log"
echo 'PASS: healthy PassWall include restores missing table and refreshes sets without deleting'

# 5) ACL 模式（enabled=0, acl_enable=1）也视为启用。
: >"$WORK/nft.log"
: >"$WORK/update.log"
UCI_ENABLED=0 UCI_ACL=1 NFT_HAS_CHAIN=1 run_include
[[ -s "$WORK/update.log" ]]
! grep -Fqx 'delete table inet passwall' "$WORK/nft.log"
echo 'PASS: ACL-only PassWall configuration is treated as enabled'
