#!/usr/bin/env bash
# OrbStack Docker 构建入口：确保 Docker 可用、本地资源缓存就绪，然后调用 build.sh <dev> container。
set -euo pipefail

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
CACHE_DIR=${LOCAL_CACHE_DIR:-$REPO_ROOT/local_cache}

usage() {
    echo "Usage: $0 [--fetch|--no-cache] <device> [container|container_debug]"
    echo "  --fetch     先/重新执行 scripts/fetch_local_cache.sh 拉取本地资源镜像"
    echo "  --no-cache  不使用 local_cache，直接走网络构建"
    echo "  --check     仅检查 OrbStack 与本地缓存状态"
}

FETCH_CACHE=0
NO_CACHE=0
CHECK_ONLY=0
case "${1:-}" in
    --fetch) FETCH_CACHE=1; shift ;;
    --no-cache) NO_CACHE=1; shift ;;
    --check) CHECK_ONLY=1; shift ;;
    -h|--help) usage; exit 0 ;;
esac

if ! docker info >/dev/null 2>&1; then
    if command -v orb >/dev/null 2>&1; then
        echo "Starting OrbStack..."
        orb start
        for _ in $(seq 1 20); do
            docker info >/dev/null 2>&1 && break
            sleep 1
        done
    fi
fi
if ! docker info >/dev/null 2>&1; then
    echo "ERROR: Docker daemon is not available. Start OrbStack first (orb start)." >&2
    exit 1
fi
echo "Docker ready (context: $(docker context show 2>/dev/null || echo default))"

if ((CHECK_ONLY)); then
    bash "$REPO_ROOT/scripts/fetch_local_cache.sh" --check
    echo "SDK base image: $(docker image inspect immortalwrt/sdk:openwrt-25.12 --format '{{.Id}}' 2>/dev/null || echo 'not cached locally')"
    exit 0
fi

if [[ $# -lt 1 ]]; then
    usage >&2
    exit 1
fi

DEV=$1
MODE=${2:-container}
[[ $MODE == container || $MODE == container_debug ]] || {
    echo "ERROR: OrbStack mode must be container or container_debug (got: $MODE)" >&2
    exit 1
}

if (( ! NO_CACHE )); then
    if (( FETCH_CACHE )) || [[ ! -d "$CACHE_DIR/git" ]]; then
        echo "Fetching local resource cache into $CACHE_DIR ..."
        bash "$REPO_ROOT/scripts/fetch_local_cache.sh"
    fi
    if [[ -d "$CACHE_DIR/git" ]]; then
        export LOCAL_MIRROR_DIR="$CACHE_DIR"
        echo "Build will pull git/raw resources from local cache: $CACHE_DIR"
    fi
fi

cd "$REPO_ROOT"
exec ./build.sh "$DEV" "$MODE"
