#!/usr/bin/env bash
# feed 软件包源码与依赖修正。

remove_unwanted_packages() {
    # 移除由 custom_feed 接管、冲突或含递归 Kconfig 的未用上游包。
    local luci_packages=(
        "luci-app-passwall" "luci-app-ddns-go" "luci-app-rclone" "luci-app-ssr-plus"
        "luci-app-vssr" "luci-app-daed" "luci-app-dae" "luci-app-alist" "luci-app-homeproxy"
        "luci-app-haproxy-tcp" "luci-app-openclash" "luci-app-mihomo" "luci-app-appfilter"
        "luci-app-msd_lite" "luci-app-unblockneteasemusic" "luci-app-adguardhome"
        "luci-app-fwknopd" "luci-app-smartdns" "luci-app-vlmcsd"
    )
    local packages_net=(
        "haproxy" "xray-core" "xray-plugin" "dns2socks" "alist" "hysteria" "fwknop"
        "mosdns" "smartdns" "vlmcsd" "adguardhome" "ddns-go" "naiveproxy" "shadowsocks-rust"
        "sing-box" "v2ray-core" "v2ray-geodata" "v2ray-plugin" "tuic-client"
        "chinadns-ng" "ipt2socks" "tcping" "trojan-plus" "simple-obfs" "shadowsocksr-libev"
        "dae" "daed" "mihomo" "geoview" "open-app-filter" "msd_lite"
    )
    local packages_sound=("squeezelite")
    local packages_utils=(
        "cups"
    )
    for pkg in "${luci_packages[@]}"; do
        if [[ -d ./feeds/luci/applications/$pkg ]]; then
            \rm -rf ./feeds/luci/applications/$pkg
        fi
        if [[ -d ./feeds/luci/themes/$pkg ]]; then
            \rm -rf ./feeds/luci/themes/$pkg
        fi
    done

    for pkg in "${packages_net[@]}"; do
        if [[ -d ./feeds/packages/net/$pkg ]]; then
            \rm -rf ./feeds/packages/net/$pkg
        fi
    done

    for pkg in "${packages_sound[@]}"; do
        if [[ -d ./feeds/packages/sound/$pkg ]]; then
            \rm -rf ./feeds/packages/sound/$pkg
        fi
    done

    for pkg in "${packages_utils[@]}"; do
        if [[ -d ./feeds/packages/utils/$pkg ]]; then
            \rm -rf ./feeds/packages/utils/$pkg
        fi
    done

    if [[ -d ./package/istore ]]; then
        \rm -rf ./package/istore
    fi

    if [ -d "$BUILD_DIR/target/linux/qualcommax/base-files/etc/uci-defaults" ]; then
        find "$BUILD_DIR/target/linux/qualcommax/base-files/etc/uci-defaults/" -type f -name "99*.sh" -exec rm -f {} +
    fi
}


remove_attendedsysupgrade() {
    find "$BUILD_DIR/feeds/luci/collections" -name "Makefile" | while read -r makefile; do
        if grep -q "luci-app-attendedsysupgrade" "$makefile"; then
            sed -i "/luci-app-attendedsysupgrade/d" "$makefile"
            echo "Removed luci-app-attendedsysupgrade from $makefile"
        fi
    done
}


disable_netwiz_proxy_wakeup() {
    local package_dir="$(get_custom_feed_worktree_dir)/luci-app-netwiz"
    local patch_file="$BASE_PATH/patches/netwiz-no-proxy-wakeup.patch"
    local rpcd="$package_dir/root/usr/libexec/rpcd"
    local patch_args=(--fuzz=0 -l --no-backup-if-mismatch -d "$package_dir" -p1)

    if [[ ! -f "$rpcd/netwiz" || ! -f "$rpcd/netwiz_dev" || ! -s "$patch_file" ]]; then
        echo "错误：缺少 NetWiz RPC 脚本或代理唤醒补丁：$rpcd、$patch_file" >&2
        return 1
    fi

    # 两个入口必须一起匹配，避免上游漂移时只修改其中一个。
    if patch "${patch_args[@]}" --reverse --force --dry-run <"$patch_file" >/dev/null 2>&1; then
        return 0
    fi
    if ! patch "${patch_args[@]}" --forward --batch --dry-run <"$patch_file" ||
        ! patch "${patch_args[@]}" --forward --batch <"$patch_file"; then
        echo "错误：无法移除 NetWiz 代理自动唤醒，请检查上游 netwiz 和 netwiz_dev。" >&2
        return 1
    fi
}

install_netwiz_safety() {
    local package_dir="$(get_custom_feed_worktree_dir)/luci-app-netwiz"
    local monitor_loop="$package_dir/root/usr/libexec/netwiz-monitor-loop.sh"
    local recovery="$package_dir/root/etc/init.d/netwiz-recovery"
    local guard="$package_dir/root/etc/hotplug.d/dhcp/99-netwiz-guard"
    local autodetect="$package_dir/root/usr/libexec/netwiz-autodetect.sh"

    if [ ! -d "$package_dir" ]; then
        echo "错误：缺少 luci-app-netwiz 源码目录：$package_dir" >&2
        return 1
    fi
    # 必须覆盖 99-netwiz-guard：上游版本每次发现伪装 MAC 都会
    # /etc/init.d/firewall reload（全量重载，局域网短时丢包），本仓库版本只插一条
    # nft 规则即时生效，不重载防火墙。此前只装监控与恢复两个文件，漏掉了这个脚本，
    # 镜像里跑的一直是上游的 reload 版本。
    if ! install -Dm755 "$BASE_PATH/files/netwiz/netwiz-monitor-loop.sh" "$monitor_loop" ||
        ! install -Dm755 "$BASE_PATH/files/netwiz/netwiz-recovery" "$recovery" ||
        ! install -Dm755 "$BASE_PATH/files/netwiz/99-netwiz-guard" "$guard"; then
        echo "错误：无法安装 NetWiz 安全版监控、恢复与防伪装脚本。" >&2
        return 1
    fi
    # 移除自动协议探测引擎，禁止再自动改写 WAN 配置。
    rm -f "$autodetect"
}

fix_netwiz_permissions() {
    local package_dir="$(get_custom_feed_worktree_dir)/luci-app-netwiz"
    local relative_path
    local executable_files=(
        root/usr/libexec/rpcd/netwiz root/usr/libexec/rpcd/netwiz_dev
        root/usr/libexec/netwiz-monitor-loop.sh
        root/etc/init.d/netwiz-monitor root/etc/init.d/netwiz-recovery
        root/etc/init.d/netwiz-watchdog root/etc/hotplug.d/dhcp/99-netwiz-guard
    )

    for relative_path in "${executable_files[@]}"; do
        if [ ! -f "$package_dir/$relative_path" ]; then
            echo "错误：luci-app-netwiz 执行文件不存在：$package_dir/$relative_path" >&2
            return 1
        fi
        if ! chmod 755 "$package_dir/$relative_path"; then
            echo "错误：无法设置 luci-app-netwiz 执行权限：$package_dir/$relative_path" >&2
            return 1
        fi
    done
}


fix_compile_coremark() {
    local file="$BUILD_DIR/feeds/packages/utils/coremark/Makefile"
    if [ -d "$(dirname "$file")" ] && [ -f "$file" ]; then
        sed -i 's/mkdir \$/mkdir -p \$/g' "$file"
    fi
}

fix_rust_compile_error() {
    local rust_makefile="$BUILD_DIR/feeds/packages/lang/rust/Makefile"
    [ -f "$rust_makefile" ] || return 0

    sed -i 's/download-ci-llvm=true/download-ci-llvm=false/g' "$rust_makefile"

    if [[ "$REPO_URL" == "https://github.com/padavanonly/immortalwrt-mt798x-6.6.git" &&
          "$REPO_BRANCH" == "openwrt-24.10-6.6" ]]; then
        local rust_min_version="1.94.1"
        local rust_package_version
        local lowest_version
        rust_package_version=$(sed -n 's/^PKG_VERSION:=//p' "$rust_makefile")

        if [[ "$rust_package_version" == "1.94.0" ]]; then
            sed -i \
                -e 's/^PKG_VERSION:=1\.94\.0$/PKG_VERSION:=1.94.1/' \
                -e 's/^PKG_HASH:=.*/PKG_HASH:=174fce10ce012317ca995810296d8af199318838180b03d68a853e0f02d4b571/' \
                "$rust_makefile"
            rust_package_version=$(sed -n 's/^PKG_VERSION:=//p' "$rust_makefile")
        fi

        lowest_version=$(printf '%s\n' "$rust_min_version" "$rust_package_version" | sort -V | head -n 1)
        if [[ "$lowest_version" != "$rust_min_version" ]]; then
            echo "错误：padavanonly 源码需要 Rust $rust_min_version 或更新版本，当前 Rust 包版本为 $rust_package_version" >&2
            return 1
        fi
    fi
}

fix_qca_nss_ecm_fw4_include() {
    local pkg_dir="$BUILD_DIR/feeds/nss_packages/qca-nss-ecm"
    local makefile files_dir anchor tmp

    if [ ! -d "$pkg_dir" ]; then
        pkg_dir="$BUILD_DIR/package/feeds/nss_packages/qca-nss-ecm"
    fi
    if [ ! -d "$pkg_dir" ]; then
        # VIKINGYFY owrt（PPE）不包含 qca-nss-ecm，无需修正。
        return 0
    fi

    makefile="$pkg_dir/Makefile"
    files_dir="$pkg_dir/files"
    anchor='$(INSTALL_DATA) ./files/qca-nss-ecm.firewall $(1)/etc/firewall.d/qca-nss-ecm'

    if [ ! -f "$makefile" ] || [ ! -f "$files_dir/qca-nss-ecm.defaults" ]; then
        echo "错误：qca-nss-ecm 包结构不符合预期：$pkg_dir" >&2
        return 1
    fi

    if ! install -Dm644 "$BASE_PATH/files/ecm/qca-nss-ecm.nft" "$files_dir/qca-nss-ecm.nft" ||
        ! install -Dm644 "$BASE_PATH/files/ecm/99-qca-nss-ecm.nft" "$files_dir/99-qca-nss-ecm.nft" ||
        ! install -Dm644 "$BASE_PATH/files/ecm/qca-nss-ecm.defaults" "$files_dir/qca-nss-ecm.defaults"; then
        echo "错误：无法安装 qca-nss-ecm fw4 nftables include 文件。" >&2
        return 1
    fi

    if ! grep -Fq "qca-nss-ecm.nft" "$makefile"; then
        tmp="$(mktemp)" || return 1
        if ! awk -v anchor="$anchor" '
            { print }
            !done && index($0, anchor) {
                print "\t$(INSTALL_DIR) $(1)/etc/nftables.d"
                print "\t$(INSTALL_DATA) ./files/qca-nss-ecm.nft $(1)/etc/firewall.d/qca-nss-ecm.nft"
                print "\t$(INSTALL_DATA) ./files/99-qca-nss-ecm.nft $(1)/etc/nftables.d/99-qca-nss-ecm.nft"
                done = 1
            }
        ' "$makefile" >"$tmp"; then
            \rm -f "$tmp"
            return 1
        fi
        if ! grep -Fq "99-qca-nss-ecm.nft" "$tmp"; then
            \rm -f "$tmp"
            echo "错误：qca-nss-ecm Makefile 缺少预期的安装锚点：$anchor" >&2
            return 1
        fi
        mv -f "$tmp" "$makefile" || {
            \rm -f "$tmp"
            return 1
        }
    fi

    echo "已修正 qca-nss-ecm fw4 include：限速链与 forward_wan 跳转交由 fw4 ruleset 渲染。"
}

