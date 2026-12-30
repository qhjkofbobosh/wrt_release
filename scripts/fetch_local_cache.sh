#!/usr/bin/env bash
# 预下载构建所需的全部 Git 仓库镜像与小体积 raw 资源到 local_cache/，
# 使 OrbStack 容器内编译可完全从本地拉取资源（git insteadOf + curl/wget shim）。
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CACHE_DIR=${LOCAL_CACHE_DIR:-$REPO_ROOT/local_cache}
GIT_CACHE="$CACHE_DIR/git"
RAW_CACHE="$CACHE_DIR/raw"
GIT_PROXY=${GIT_PROXY:-https://gh-proxy.com/https://github.com/}
GIT_DIRECT=${GIT_DIRECT:-https://github.com/}
RETRY_MAX=${NETWORK_RETRY_MAX:-3}
CHECK_ONLY=0
[[ ${1:-} == --check ]] && CHECK_ONLY=1

BRANCHES=(main master owrt openwrt-25.12 25.12-nss openwrt-24.10-6.6 v5)

collect_repos() {
    # 只扫描实际参与构建的源码与脚本，避免文档中的历史链接进入镜像清单。
    grep -rhoE 'https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+' \
        "$REPO_ROOT/wrt_core" "$REPO_ROOT/.github" \
        "$REPO_ROOT/scripts/fetch_local_cache.sh" 2>/dev/null \
        | sed -E 's/\.git$//; s|https://github.com/||' \
        | grep -vE '^(ZqinKing/wrt_release|v2fly/geoip)$' \
        | sort -u
}

git_with_retry() {
    local attempt=1
    while true; do
        if git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60 "$@"; then
            return 0
        fi
        if ((attempt >= RETRY_MAX)); then return 1; fi
        echo "  retry $attempt/$RETRY_MAX: git $*" >&2
        sleep 2
        attempt=$((attempt + 1))
    done
}

clone_mirror() {
    local slug=$1 dest=$2 url=""
    local candidate
    for candidate in "${GIT_PROXY}${slug}.git" "${GIT_DIRECT}${slug}.git"; do
        [[ -n $candidate ]] || continue
        echo "  cloning $slug <- $candidate"
        if git_with_retry clone --bare --depth 1 "$candidate" "$dest"; then
            git -C "$dest" config uploadpack.allowFilter true
            git -C "$dest" config uploadpack.allowAnySHA1InWant true
            return 0
        fi
        rm -rf "$dest"
    done
    echo "FAILED: $slug" >&2
    return 1
}

fetch_extra_branches() {
    local slug=$1 dest=$2 branch url refs=""
    for url in "${GIT_PROXY}${slug}.git" "${GIT_DIRECT}${slug}.git"; do
        refs=$(git -c http.lowSpeedLimit=1000 -c http.lowSpeedTime=60 \
            ls-remote --heads "$url" 2>/dev/null | awk '{print $2}') || true
        [[ -n $refs ]] && break
    done
    [[ -n $refs ]] || return 0
    for branch in "${BRANCHES[@]}"; do
        if git -C "$dest" show-ref --verify --quiet "refs/heads/$branch"; then continue; fi
        if grep -qx "refs/heads/$branch" <<<"$refs"; then
            echo "  fetching branch $branch for $slug"
            git_with_retry -C "$dest" fetch --depth 1 "$url" "+refs/heads/$branch:refs/heads/$branch" || true
        fi
    done
}

mkdir -p "$GIT_CACHE" "$RAW_CACHE"
: >"$RAW_CACHE/map.tsv.new"

fetch_raw() {
    local url=$1 rel=$2 candidates=() candidate
    local dest="$RAW_CACHE/$rel"
    mkdir -p "$(dirname "$dest")"
    if [[ -s $dest ]]; then
        printf '%s\t%s\n' "$url" "$rel" >>"$RAW_CACHE/map.tsv.new"
        return 0
    fi
    candidates=(
        "$(printf '%s' "$url" | sed 's|^https://raw.githubusercontent.com/|https://gh-proxy.com/https://raw.githubusercontent.com/|')"
        "$url"
    )
    for candidate in "${candidates[@]}"; do
        if curl -sfL --max-time 60 -o "$dest" "$candidate"; then
            printf '%s\t%s\n' "$url" "$rel" >>"$RAW_CACHE/map.tsv.new"
            echo "  raw cached: $rel"
            return 0
        fi
    done
    rm -f "$dest"
    echo "WARN: raw fetch failed: $url" >&2
    return 0
}

if ((CHECK_ONLY)); then
    total=0 ready=0
    while IFS= read -r slug; do
        total=$((total + 1))
        [[ -d "$GIT_CACHE/$slug.git" ]] && ready=$((ready + 1))
    done < <(collect_repos)
    echo "Local cache: $ready/$total git mirrors in $GIT_CACHE"
    exit 0
fi

repos=()
while IFS= read -r slug; do repos+=("$slug"); done < <(collect_repos)
echo "Preparing ${#repos[@]} git mirrors in $GIT_CACHE"

ok=0
for slug in "${repos[@]}"; do
    dest="$GIT_CACHE/$slug.git"
    if [[ -d $dest ]] && git -C "$dest" rev-parse --verify HEAD >/dev/null 2>&1; then
        echo "[cached] $slug"
        ((ok += 1))
    elif clone_mirror "$slug" "$dest"; then
        ((ok += 1))
    fi
    [[ -d $dest ]] && fetch_extra_branches "$slug" "$dest"
done

# 小体积 raw 资源（curl/wget shim 通过 map.tsv 命中本地文件）
fetch_raw "https://raw.githubusercontent.com/VIKINGYFY/immortalwrt/refs/heads/owrt/package/firmware/ath11k-firmware/Makefile" \
    "VIKINGYFY-owrt-ath11k-firmware-Makefile"

geodata_mk="$GIT_CACHE/kenzok8/small-package.git"
if [[ -d $geodata_mk ]]; then
    geo_ver=$(git -C "$geodata_mk" show HEAD:v2ray-geodata/Makefile 2>/dev/null \
        | awk -F'=' '/^GEOIP_VER:=/ {print $NF; exit}' | grep -oE '[0-9]+' || true)
    if [[ -n $geo_ver ]]; then
        base="https://github.com/v2fly/geoip/releases/download/$geo_ver"
        fetch_raw "$base/geoip.dat.sha256sum" "geoip-${geo_ver}-geoip.dat.sha256sum"
        fetch_raw "$base/geoip-only-cn-private.dat.sha256sum" "geoip-${geo_ver}-geoip-only-cn-private.dat.sha256sum"
    fi
fi

mv -f "$RAW_CACHE/map.tsv.new" "$RAW_CACHE/map.tsv"
echo "Local cache ready: $ok/${#repos[@]} git mirrors, raw map: $RAW_CACHE/map.tsv"
