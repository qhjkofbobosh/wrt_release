#!/usr/bin/env bash
# 主机构建容器的镜像准备与启动；与固件内 Docker 修正分离。

ensure_base_image() {
    local base_image=$1
    local mirror=${DOCKER_REGISTRY_MIRROR:-docker.1ms.run}
    local first_segment=${base_image%%/*}
    if docker image inspect "$base_image" >/dev/null 2>&1; then
        echo "Using cached local Docker image: $base_image"
        return 0
    fi
    if [[ -n $mirror && $first_segment != *.* && $first_segment != *:* && $first_segment != localhost ]]; then
        echo "Pulling $base_image via registry mirror $mirror"
        if docker pull "$mirror/$base_image"; then
            docker tag "$mirror/$base_image" "$base_image"
            return 0
        fi
    fi
    docker pull "$base_image"
}

prepare_container_image() {
    local base_image=$1
    local image_name=$2
    local container_tmp_Dockerfile
    local container_default_user
    container_tmp_Dockerfile=$(mktemp Dockerfile.XXXXXX)
    cleanup_container_dockerfile() {
        rm -f "$container_tmp_Dockerfile"
    }
    trap cleanup_container_dockerfile RETURN
    ensure_base_image "$base_image"
    container_default_user=$(docker run --rm "$base_image" whoami)
    cat >"$container_tmp_Dockerfile" <<EOF
FROM $base_image
USER root
RUN apt-get update && apt-get install -y sudo git jq build-essential cmake g++ clang bison flex libelf-dev libncurses5-dev python3-distutils zlib1g-dev python3 pkg-config libssl-dev
USER $container_default_user
RUN git config --global pull.rebase false
RUN git config --global advice.detachedHead false
CMD ["bash", "wrt_core/build_container.sh", "$image_name"]
EOF
    docker build -t "$image_name" -f "$container_tmp_Dockerfile" .
}

run_container_build() {
    local container_build_mod=$1
    local build_target_sdk
    local container_name
    build_target_sdk=$(read_ini_by_key "BUILD_TARGET_SDK")
    if [[ -z "$build_target_sdk" ]]; then
        echo "BUILD_TARGET_SDK not specified in $INI_FILE. Using default: openwrt-25.12"
        build_target_sdk="immortalwrt/sdk:openwrt-25.12"
    fi
    container_name="$(echo "$Dev" | tr '[:upper:]' '[:lower:]' | tr '/:' '-_')-build-container"
    local docker_env=(-e ADD_CONFIG_FRAGMENTS -e REMOVE_CONFIG_FRAGMENTS)
    local docker_mounts=(-v "$REPO_ROOT":/build)

    # 本地资源镜像：把所有 https://github.com/ 的克隆重定向到挂载的本地裸仓库。
    if [[ -n ${LOCAL_MIRROR_DIR:-} && -d ${LOCAL_MIRROR_DIR}/git ]]; then
        local mirror_root
        mirror_root=$(cd "$LOCAL_MIRROR_DIR" && pwd)
        docker_mounts+=(-v "$mirror_root:/build/.local_mirror:ro")
        docker_env+=(-e LOCAL_MIRROR_DIR=/build/.local_mirror)
        docker_env+=(-e GIT_CONFIG_COUNT=1)
        docker_env+=(-e "GIT_CONFIG_KEY_0=url.file:///build/.local_mirror/git/.insteadOf")
        docker_env+=(-e "GIT_CONFIG_VALUE_0=https://github.com/")
        docker_env+=(-e "PATH=/build/scripts/local_cache_bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin")
        echo "Using local resource mirror: $mirror_root"
    fi

    prepare_container_image "$build_target_sdk" "$container_name"
    docker run --rm -it \
        "${docker_mounts[@]}" \
        -w /build \
        "${docker_env[@]}" \
        --shm-size=8g \
        --ipc=shareable \
        --ulimit nofile=65535:65535 \
        "$container_name" \
        bash wrt_core/build_container.sh "$Dev" "$container_build_mod"
}
