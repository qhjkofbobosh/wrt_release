#!/usr/bin/env bash
# ttyd 默认空口令监听 lan:7681，首启脚本必须把它关掉，且不碰其他 ttyd 参数。
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

STUB_BIN="$WORK/stub-bin"
mkdir -p "$STUB_BIN"
bash "$ROOT/tests/fixtures/uci_stub.sh" "$STUB_BIN/uci"

cat >"$STUB_BIN/logger" <<'EOF'
#!/usr/bin/env bash
printf 'logger:%s\n' "$*" >>"$FAKE_UCI_LOG"
EOF
chmod +x "$STUB_BIN/logger"

HOOK="$BASE_PATH/files/uci-defaults/993_disable_ttyd"
sh -n "$HOOK"

export FAKE_UCI_STATE="$WORK/uci-state.json"
export FAKE_UCI_LOG="$WORK/uci-events.log"

seed_state() {
    python3 - "$FAKE_UCI_STATE" "$1" <<'PYEOF'
import json, sys
enable = sys.argv[2]
committed = {
    "ttyd.@ttyd[0].interface": "@lan",
    "ttyd.@ttyd[0].port": "7681",
    "ttyd.@ttyd[0].command": "/bin/login",
}
if enable != "absent":
    committed["ttyd.@ttyd[0].enable"] = enable
with open(sys.argv[1], "w", encoding="utf-8") as fh:
    json.dump({"committed": committed, "staged": {}}, fh)
PYEOF
    : >"$FAKE_UCI_LOG"
}

run_hook() {
    PATH="$STUB_BIN:$PATH" sh "$HOOK"
}

read_enable() {
    python3 - "$FAKE_UCI_STATE" <<'PYEOF'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    c = json.load(fh)["committed"]
print(c.get("ttyd.@ttyd[0].enable", ""))
PYEOF
}

# 1) 默认 enable=1：必须关闭并提交，其他参数原样保留。
seed_state 1
run_hook
[[ $(read_enable) == 0 ]]
grep -q 'commit:ttyd' "$FAKE_UCI_LOG"
grep -q 'logger:-t ttyd-hardening' "$FAKE_UCI_LOG"
python3 - "$FAKE_UCI_STATE" <<'PYEOF'
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as fh:
    c = json.load(fh)["committed"]
assert c["ttyd.@ttyd[0].interface"] == "@lan", c
assert c["ttyd.@ttyd[0].port"] == "7681", c
assert c["ttyd.@ttyd[0].command"] == "/bin/login", c
PYEOF
echo 'PASS: ttyd is disabled on first boot and other options keep their values'

# 2) 已经是 0：幂等，不再提交。
: >"$FAKE_UCI_LOG"
run_hook
[[ ! -s "$FAKE_UCI_LOG" ]]
echo 'PASS: already-disabled ttyd is a no-op'

# 3) 用户已明确打开（非首启场景下重复执行）：只在 enable 仍为 1 时关闭；
#    这里验证的是脚本不会因为缺配置而报错或乱写。
seed_state absent
run_hook
[[ ! -s "$FAKE_UCI_LOG" ]]
[[ $(read_enable) == "" ]]
echo 'PASS: missing ttyd config is left alone without error'
