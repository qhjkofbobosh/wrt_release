#!/usr/bin/env bash
# quiet_nss_logging：把 qca-nss-drv 默认配置里的 enable_log 从 1 改成 0，
# 减少启动阶段刷到 syslog 的日志；不改其它项，重复执行结果稳定。
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

source "$BASE_PATH/modules/service_fixes.sh"

write_nss_config() {
    install -Dm644 /dev/null "$1"
    cat >"$1" <<'EOF'
config nss 'general'
	option enable_rps	'1'
	option enable_log	'1'
EOF
}

# 1) feeds 源树路径
BUILD_DIR="$WORK/build-feeds"
NSS="$BUILD_DIR/feeds/nss_packages/qca-nss-drv/files/etc/config/nss"
write_nss_config "$NSS"
quiet_nss_logging
quiet_nss_logging
grep -Eq "^[[:space:]]*option[[:space:]]*enable_log[[:space:]]+'0'" "$NSS"
grep -qx "	option enable_rps	'1'" "$NSS"
[[ $(grep -c 'enable_log' "$NSS") == 1 ]]
echo 'PASS: feeds source enable_log is turned off idempotently and other options survive'

# 2) package/feeds 安装后路径
BUILD_DIR="$WORK/build-package-feeds"
NSS="$BUILD_DIR/package/feeds/nss_packages/qca-nss-drv/files/etc/config/nss"
write_nss_config "$NSS"
quiet_nss_logging
grep -Eq "^[[:space:]]*option[[:space:]]*enable_log[[:space:]]+'0'" "$NSS"
echo 'PASS: installed package path is handled as well'

# 3) 未加引号的写法也要能改
BUILD_DIR="$WORK/build-unquoted"
NSS="$BUILD_DIR/feeds/nss_packages/qca-nss-drv/files/etc/config/nss"
install -Dm644 /dev/null "$NSS"
printf 'config nss %s\n\toption enable_log 1\n' "'general'" >"$NSS"
quiet_nss_logging
grep -Eq "^[[:space:]]*option[[:space:]]*enable_log[[:space:]]+'0'" "$NSS"
echo 'PASS: unquoted enable_log is normalised as well'

# 4) 上游把配置放成 files/nss.config 的布局也要覆盖
BUILD_DIR="$WORK/build-nss-config"
NSS="$BUILD_DIR/feeds/nss_packages/qca-nss-drv/files/nss.config"
install -Dm644 /dev/null "$NSS"
printf 'config nss %s\n\toption enable_log %s\n' "'general'" "'1'" >"$NSS"
quiet_nss_logging
grep -Eq "^[[:space:]]*option[[:space:]]*enable_log[[:space:]]+'0'" "$NSS"
echo 'PASS: files/nss.config layout is handled too'

# 5) 没有 qca-nss-drv（如 VIKINGYFY 源）时静默跳过
BUILD_DIR="$WORK/build-empty"
mkdir -p "$BUILD_DIR"
quiet_nss_logging
echo 'PASS: missing qca-nss-drv is skipped without error'
