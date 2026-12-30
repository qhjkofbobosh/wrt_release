#!/usr/bin/env bash
# 首启无线竞态兜底：10-wifi-detect 先生成 LibWrt/none 的模板 section，
# 20-wifi-defaults 必须当场把它换成加密配置，且不得覆盖用户自定义配置。
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

STUB_BIN="$WORK/stub-bin"
mkdir -p "$STUB_BIN" "$WORK/bin"
bash "$ROOT/tests/fixtures/uci_stub.sh" "$STUB_BIN/uci"

cat >"$STUB_BIN/logger" <<'EOF'
#!/usr/bin/env bash
printf 'logger:%s\n' "$*" >>"$FAKE_UCI_LOG"
EOF
chmod +x "$STUB_BIN/logger"

for cmd in wifi; do
    cat >"$WORK/bin/$cmd" <<EOF
#!/usr/bin/env bash
printf '$cmd:%s\n' "\$*" >>"\$FAKE_UCI_LOG"
EOF
    chmod +x "$WORK/bin/$cmd"
done

HELPER="$WORK/helper.sh"
cp "$BASE_PATH/files/uci-defaults/992_set-wifi-uci.sh" "$HELPER"
chmod 755 "$HELPER"
BOARD_FILE="$WORK/board_name"
BOARD_JSON="$WORK/board.json"
printf 'redmi,ax6\n' >"$BOARD_FILE"
printf '{"model":{"id":"redmi,ax6"}}\n' >"$BOARD_JSON"

# 把脚本里的绝对路径重定向到隔离目录，逻辑保持逐字一致。
HOOK="$WORK/20-wifi-defaults"
sed \
    -e "s|/etc/board.json|$BOARD_JSON|g" \
    -e "s|/usr/libexec/992_set-wifi-uci.sh|$HELPER|g" \
    -e "s|/sbin/wifi|$WORK/bin/wifi|g" \
    "$BASE_PATH/files/hotplug.d/ieee80211/20-wifi-defaults" >"$HOOK"
sh -n "$HOOK"

export FAKE_UCI_STATE="$WORK/uci-state.json"
export FAKE_UCI_LOG="$WORK/uci-events.log"

seed_state() {
    python3 - "$FAKE_UCI_STATE" <<'PYEOF'
import json, sys
state = {
    "committed": {
        "wireless.radio0.type": "mac80211",
        "wireless.radio0.channel": "auto",
        "wireless.radio0.htmode": "HE80",
        "wireless.default_radio0.device": "radio0",
        "wireless.default_radio0.ssid": "LibWrt",
        "wireless.default_radio0.encryption": "none",
        "wireless.radio1.type": "mac80211",
        "wireless.radio1.channel": "auto",
        "wireless.default_radio1.device": "radio1",
        "wireless.default_radio1.ssid": "LibWrt",
        "wireless.default_radio1.encryption": "none",
    },
    "staged": {},
}
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    json.dump(state, fh)
PYEOF
    : >"$FAKE_UCI_LOG"
}

run_hook() {
    ACTION=${1:-add} PATH="$STUB_BIN:$WORK/bin:$PATH" BOARD_NAME_FILE="$BOARD_FILE" \
        BOARD_JSON_FILE="$BOARD_JSON" sh "$HOOK"
}

wait_for_reload() {
    local i
    for i in 1 2 3 4 5 6 7 8 9 10; do
        grep -q 'wifi:reload' "$FAKE_UCI_LOG" 2>/dev/null && return 0
        sleep 0.5
    done
    return 1
}

# 1) 模板值 + add 事件：两个 radio 都必须被换成加密配置并重载 wifi。
seed_state
run_hook add
python3 - "$FAKE_UCI_STATE" <<'PYEOF'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    c = json.load(fh)["committed"]
assert c["wireless.default_radio0.ssid"] == "Redmi_AX6_5G", c
assert c["wireless.default_radio0.encryption"] == "psk2+ccmp", c
assert c["wireless.default_radio0.key"] == "12345678", c
assert c["wireless.default_radio1.ssid"] == "Redmi_AX6", c
assert c["wireless.default_radio1.encryption"] == "psk2+ccmp", c
assert c["wireless.default_radio1.key"] == "12345678", c
PYEOF
grep -q 'commit:wireless' "$FAKE_UCI_LOG"
wait_for_reload
grep -q 'logger:-t wifi-defaults first boot' "$FAKE_UCI_LOG"
echo 'PASS: template LibWrt/none sections are hardened and wifi reloaded'

# 2) 已经是加密配置：再跑一次必须完全无动作（幂等，不影响后续开机）。
: >"$FAKE_UCI_LOG"
run_hook add
[[ ! -s "$FAKE_UCI_LOG" ]]
echo 'PASS: already-encrypted config is left untouched'

# 3) 用户自定义明文 SSID：不得被覆盖。
seed_state
python3 - "$FAKE_UCI_STATE" <<'PYEOF'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    state = json.load(fh)
state["committed"]["wireless.default_radio1.ssid"] = "MyOpenNet"
state["committed"]["wireless.default_radio1.encryption"] = "none"
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    json.dump(state, fh)
PYEOF
: >"$FAKE_UCI_LOG"
run_hook add
python3 - "$FAKE_UCI_STATE" <<'PYEOF'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    c = json.load(fh)["committed"]
assert c["wireless.default_radio0.ssid"] == "Redmi_AX6_5G", c
assert c["wireless.default_radio1.ssid"] == "MyOpenNet", c
assert c["wireless.default_radio1.encryption"] == "none", c
PYEOF
wait_for_reload || true
echo 'PASS: user-defined SSID/encryption is preserved'

# 4) 非 add 事件（remove/ifup 等）：不读取也不写入。
seed_state
run_hook remove
[[ ! -s "$FAKE_UCI_LOG" ]]
echo 'PASS: non-add hotplug events are ignored'

# 5) 无 board.json 或 helper 缺失：安全退出。
seed_state
rm -f "$BOARD_JSON"
run_hook add
[[ ! -s "$FAKE_UCI_LOG" ]]
printf '{"model":{"id":"redmi,ax6"}}\n' >"$BOARD_JSON"
seed_state
chmod 644 "$HELPER"
run_hook add
[[ ! -s "$FAKE_UCI_LOG" ]]
chmod 755 "$HELPER"
echo 'PASS: missing board.json or helper exits safely'

# 6) 安装函数写入 qualcommax 目标并保留 755 权限。
source "$BASE_PATH/modules/target_fixes.sh"
BUILD_DIR="$WORK/build"
mkdir -p "$BUILD_DIR/target/linux/qualcommax"
install_wifi_early_defaults
install_wifi_early_defaults
TARGET="$BUILD_DIR/target/linux/qualcommax/base-files/etc/hotplug.d/ieee80211/20-wifi-defaults"
cmp "$BASE_PATH/files/hotplug.d/ieee80211/20-wifi-defaults" "$TARGET"
[[ $(stat -c %a "$TARGET") == 755 ]]
echo 'PASS: install_wifi_early_defaults installs hook with 755 mode'
