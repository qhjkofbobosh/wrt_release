#!/usr/bin/env bash
apply_passwall_rules_tweaks() {
    local chnlist_path="$(get_custom_feed_worktree_dir)/luci-app-passwall/root/usr/share/passwall/rules/chnlist"
    if [ -f "$chnlist_path" ]; then
        >"$chnlist_path"
    fi
}

apply_passwall_xray_tweaks() {
    local xray_util_path="$(get_custom_feed_worktree_dir)/luci-app-passwall/luasrc/passwall/util_xray.lua"
    if [ -f "$xray_util_path" ]; then
        sed -i 's/maxRTT = "1s"/maxRTT = "2s"/g' "$xray_util_path"
        sed -i 's/sampling = 3/sampling = 5/g' "$xray_util_path"
    fi
}

apply_passwall_include_guard() {
    local package_dir="$(get_custom_feed_worktree_dir)/luci-app-passwall"
    local nftables="$package_dir/root/usr/share/passwall/nftables.sh"
    local patch_file="$BASE_PATH/patches/passwall-include-guard.patch"
    local patch_args=(--fuzz=0 -l --no-backup-if-mismatch -d "$package_dir" -p1)

    if [[ ! -f "$nftables" || ! -s "$patch_file" ]]; then
        echo "错误：缺少 PassWall nftables.sh 或 include 保护补丁：$nftables、$patch_file" >&2
        return 1
    fi
    if patch "${patch_args[@]}" --reverse --force --dry-run <"$patch_file" >/dev/null 2>&1; then
        return 0
    fi
    if ! patch "${patch_args[@]}" --forward --batch --dry-run <"$patch_file" ||
        ! patch "${patch_args[@]}" --forward --batch <"$patch_file"; then
        echo "错误：无法为 PassWall 应用 include 保护补丁，请检查上游 nftables.sh。" >&2
        return 1
    fi
}

apply_passwall_fixes() {
    apply_passwall_rules_tweaks || return 1
    apply_passwall_xray_tweaks || return 1
    apply_passwall_include_guard || return 1
}
