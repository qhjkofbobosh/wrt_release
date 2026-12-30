#!/usr/bin/env bash
# custom_task 只在 boot 时整理 crontab：必须清掉 wireguard_watchdog，不能再注册它。
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

BUILD_DIR="$WORK/build"
INIT_DIR="$BUILD_DIR/package/base-files/files/etc/init.d"
mkdir -p "$INIT_DIR"
export BUILD_DIR

source "$BASE_PATH/modules/target_fixes.sh"
set_custom_task
[[ -f "$INIT_DIR/custom_task" ]]
sh -n "$INIT_DIR/custom_task"

ETC="$WORK/etc"
mkdir -p "$ETC/crontabs" "$ETC/init.d"
printf '#!/bin/sh\nprintf "cron-restart\\n" >>"%s/actions.log"\n' "$WORK" >"$ETC/init.d/cron"
chmod +x "$ETC/init.d/cron"

# 老版本留下的 crontab：既有 wireguard_watchdog，也有 drop_caches 残渣。
cat >"$ETC/crontabs/root" <<'EOF'
*/15 * * * * /usr/bin/wireguard_watchdog
0 3 * * * sync; echo 3 > /proc/sys/vm/drop_caches
EOF

sed "s|/etc/|$ETC/|g" "$INIT_DIR/custom_task" >"$WORK/custom_task"
printf '#!/bin/sh\nexit 0\n' >"$WORK/enforce.sh"

uci() {
    printf 'uci %s\n' "$*" >>"$WORK/actions.log"
    return 0
}
# 生成脚本里会调用 enforce_conntrack_settings，这里换成空实现避免依赖 nf_conntrack。
sed -i 's@enforce_conntrack_settings || true@:@' "$WORK/custom_task"

crontab() {
    printf 'crontab %s\n' "$*" >>"$WORK/actions.log"
    return 0
}

. "$WORK/custom_task"
boot

if grep -q 'wireguard_watchdog' "$ETC/crontabs/root"; then
    echo 'FAIL: wireguard_watchdog is still registered in crontab' >&2
    exit 1
fi
if grep -q 'drop_caches' "$ETC/crontabs/root"; then
    echo 'FAIL: drop_caches cron entry survived' >&2
    exit 1
fi
echo 'PASS: wireguard_watchdog cron entry is neither added nor kept'

grep -qxF 'uci set system.@system[0].cronloglevel=9' "$WORK/actions.log"
grep -qxF 'uci commit system' "$WORK/actions.log"
grep -q '^crontab ' "$WORK/actions.log"
grep -qxF 'cron-restart' "$WORK/actions.log"
echo 'PASS: cronloglevel stays 9 and crontab is reloaded'

# 脚本里不得再出现注册语句，避免以后被“顺手加回来”。
! grep -q 'wireguard_watchdog" >>' "$INIT_DIR/custom_task"
! grep -q '/usr/bin/wireguard_watchdog' "$INIT_DIR/custom_task"
echo 'PASS: generated custom_task has no wireguard_watchdog registration'
