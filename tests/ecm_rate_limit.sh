#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
source "$BASE_PATH/modules/feed_fixes.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

ECM_DIR="$WORK/build/feeds/nss_packages/qca-nss-ecm"
mkdir -p "$ECM_DIR/files"
cp "$ROOT/tests/fixtures/qca-nss-ecm.Makefile" "$ECM_DIR/Makefile"
cp "$ROOT/tests/fixtures/qca-nss-ecm.defaults" "$ECM_DIR/files/qca-nss-ecm.defaults"
printf '#!/bin/sh\n' >"$ECM_DIR/files/qca-nss-ecm.firewall"

BUILD_DIR="$WORK/build"
fix_qca_nss_ecm_fw4_include
fix_qca_nss_ecm_fw4_include

cmp "$BASE_PATH/files/ecm/qca-nss-ecm.nft" "$ECM_DIR/files/qca-nss-ecm.nft"
cmp "$BASE_PATH/files/ecm/99-qca-nss-ecm.nft" "$ECM_DIR/files/99-qca-nss-ecm.nft"
cmp "$BASE_PATH/files/ecm/qca-nss-ecm.defaults" "$ECM_DIR/files/qca-nss-ecm.defaults"
[[ $(grep -Fc 'qca-nss-ecm.nft $(1)/etc/firewall.d/qca-nss-ecm.nft' "$ECM_DIR/Makefile") == 1 ]]
[[ $(grep -Fc '99-qca-nss-ecm.nft $(1)/etc/nftables.d/99-qca-nss-ecm.nft' "$ECM_DIR/Makefile") == 1 ]]
[[ $(grep -Fc '$(INSTALL_DIR) $(1)/etc/nftables.d' "$ECM_DIR/Makefile") == 1 ]]
grep -Fq 'qca-nss-ecm.firewall $(1)/etc/firewall.d/qca-nss-ecm' "$ECM_DIR/Makefile"
echo 'PASS: fix_qca_nss_ecm_fw4_include installs nftables includes and is idempotent'

# 不包含 qca-nss-ecm 的源码（如 VIKINGYFY owrt）静默跳过。
BUILD_DIR="$WORK/owrt"
mkdir -p "$BUILD_DIR"
fix_qca_nss_ecm_fw4_include
[[ -z $(find "$BUILD_DIR" -mindepth 1 -print -quit) ]]
echo 'PASS: missing qca-nss-ecm package is skipped'

# Makefile 安装锚点漂移时快速失败。
DRIFT_DIR="$WORK/drift/feeds/nss_packages/qca-nss-ecm"
mkdir -p "$DRIFT_DIR/files"
grep -v 'qca-nss-ecm.firewall' "$ROOT/tests/fixtures/qca-nss-ecm.Makefile" >"$DRIFT_DIR/Makefile"
cp "$ROOT/tests/fixtures/qca-nss-ecm.defaults" "$DRIFT_DIR/files/qca-nss-ecm.defaults"
if (BUILD_DIR="$WORK/drift" fix_qca_nss_ecm_fw4_include) >"$WORK/drift.log" 2>&1; then
    echo 'FAIL: drifted qca-nss-ecm Makefile was accepted' >&2
    exit 1
fi
grep -q '缺少预期的安装锚点' "$WORK/drift.log"
echo 'PASS: missing qca-nss-ecm Makefile install anchor fails fast'

# 校验 nftables 片段：链定义与 forward_wan 跳转各司其职，不直接改 live 表。
CHAIN_NFT="$BASE_PATH/files/ecm/99-qca-nss-ecm.nft"
JUMP_NFT="$BASE_PATH/files/ecm/qca-nss-ecm.nft"
grep -Fxq 'chain ecm_rate_limit {' "$CHAIN_NFT"
grep -Fq 'limit rate 1000/second burst 1000 packets counter return' "$CHAIN_NFT"
grep -Fxq '	counter drop' "$CHAIN_NFT"
! grep -qE '^[[:space:]]*(table|chain|nft add)' "$JUMP_NFT"
grep -Fxq 'ct state new counter jump ecm_rate_limit comment "!fw4: ECM Rate Limit 1000/pps"' "$JUMP_NFT"
! grep -q 'nft add' "$BASE_PATH/files/ecm/qca-nss-ecm.defaults"
echo 'PASS: nftables include files split chain definition and forward_wan jump cleanly'

# 使用 stub uci 验证 99-qca-nss-ecm 在 fw4/fw3 下生成的 include 配置。
mkdir -p "$WORK/bin"
cat >"$WORK/bin/uci" <<'EOF'
#!/bin/sh
case "$*" in
    "-q show ecm.general")
        exit 0
        ;;
    "-q batch")
        cat >>"$UCILOG"
        exit 0
        ;;
esac
echo "$*" >>"$UCILOG"
EOF
chmod +x "$WORK/bin/uci"
sed "s|/etc/init.d/firewall|$WORK/firewall.init|g" \
    "$BASE_PATH/files/ecm/qca-nss-ecm.defaults" >"$WORK/99-qca-nss-ecm"
sh -n "$WORK/99-qca-nss-ecm"

printf '#!/bin/sh /etc/rc.common\nstart_service() { fw4 start; }\n' >"$WORK/firewall.init"
: >"$WORK/uci.log"
PATH="$WORK/bin:$PATH" UCILOG="$WORK/uci.log" sh "$WORK/99-qca-nss-ecm"
grep -Fq 'set firewall.qcanssecm.type=nftables' "$WORK/uci.log"
grep -Fq 'set firewall.qcanssecm.path=/etc/firewall.d/qca-nss-ecm.nft' "$WORK/uci.log"
grep -Fq 'set firewall.qcanssecm.position=chain-append' "$WORK/uci.log"
grep -Fq 'set firewall.qcanssecm.chain=forward_wan' "$WORK/uci.log"
! grep -Fq 'type=script' "$WORK/uci.log"
! grep -Fq 'family=any' "$WORK/uci.log"
! grep -Fq 'reload=1' "$WORK/uci.log"
echo 'PASS: fw4 defaults configure an nftables chain-append include for forward_wan'

printf '#!/bin/sh /etc/rc.common\nstart_service() { fw3 start; }\n' >"$WORK/firewall.init"
: >"$WORK/uci.log"
PATH="$WORK/bin:$PATH" UCILOG="$WORK/uci.log" sh "$WORK/99-qca-nss-ecm"
grep -Fq 'set firewall.qcanssecm.type=script' "$WORK/uci.log"
grep -Fq 'set firewall.qcanssecm.path=/etc/firewall.d/qca-nss-ecm' "$WORK/uci.log"
grep -Fq 'set firewall.qcanssecm.family=any' "$WORK/uci.log"
grep -Fq 'set firewall.qcanssecm.reload=1' "$WORK/uci.log"
! grep -Fq 'type=nftables' "$WORK/uci.log"
echo 'PASS: fw3 defaults keep the legacy iptables script include'
