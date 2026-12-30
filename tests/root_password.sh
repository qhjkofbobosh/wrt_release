#!/usr/bin/env bash
# root 首次启动要有默认口令，但绝不能覆盖用户后来自己设的口令。
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
BASE_PATH="$ROOT/wrt_core"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

SRC="$BASE_PATH/files/uci-defaults/990_root_password"
sh -n "$SRC"

EXPECTED='$6$aX6lib2K$cvi7QoBOTX94i4dRbapUfIj1WkHAeOFWROUwK3G0jLxjyrOx7Fs5N4uoYqV80.DyXRMiwzQTnUFiTX7RJ9TnI1'

# 镜像里的初始状态。
ETC="$WORK/etc"
mkdir -p "$ETC/bin"
printf '#!/bin/sh\nexit 0\n' >"$ETC/bin/logger"
chmod +x "$ETC/bin/logger"
cat >"$ETC/shadow" <<'EOF'
root:::0:99999:7:::
daemon:*:19640:0:99999:7:::
nobody:*:19640:0:99999:7:::
EOF
chmod 640 "$ETC/shadow"
sed "s|/etc/|$ETC/|g" "$SRC" >"$WORK/passwd.sh"

# 哈希必须真的是 "password"：用 openssl 反算一遍（容器里都有）。
if openssl passwd -6 -salt aX6lib2K password >/dev/null 2>&1; then
    [[ $(openssl passwd -6 -salt aX6lib2K password) == "$EXPECTED" ]]
    echo 'PASS: embedded hash is sha512crypt of "password"'
fi

PATH="$ETC/bin:$PATH" sh "$WORK/passwd.sh" >/dev/null

grep -qF "root:${EXPECTED}:" "$ETC/shadow"
grep -q '^daemon:\*:' "$ETC/shadow"
grep -q '^nobody:\*:' "$ETC/shadow"
echo 'PASS: first boot installs the default root password and leaves other accounts alone'

# 用户改过口令后（sysupgrade 保留 /etc/shadow）不能再被脚本改回去。
cp "$ETC/shadow" "$WORK/shadow.user"
python3 - "$ETC/shadow" <<'PYEOF'
import sys
path = sys.argv[1]
lines = []
for line in open(path, encoding="utf-8"):
    fields = line.rstrip("\n").split(":")
    if fields[0] == "root":
        fields[1] = "$6$usersalt$usersecret"
    lines.append(":".join(fields))
open(path, "w", encoding="utf-8").write("\n".join(lines) + "\n")
PYEOF
PATH="$ETC/bin:$PATH" sh "$WORK/passwd.sh" >/dev/null
grep -qF 'root:$6$usersalt$usersecret:' "$ETC/shadow"
echo 'PASS: an existing root password is never overwritten'

# 锁定账号（!/*）视为未设置：镜像里有时是 root:!:
printf 'root:!::0:99999:7:::\n' >"$ETC/shadow"
PATH="$ETC/bin:$PATH" sh "$WORK/passwd.sh" >/dev/null
grep -qF "root:${EXPECTED}:" "$ETC/shadow"
echo 'PASS: a locked root account gets the default password too'
