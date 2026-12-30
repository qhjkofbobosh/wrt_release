# wrt_release 开发者与编译指南

面向后续修改、调试、编译与发布固件。阅读前建议先读 `PROJECT_ANALYSIS.md` 了解整体设计。本文所有路径均相对于仓库根目录。

---

## 1. 环境要求（重要）

| 项 | 要求 | 说明 |
|---|---|---|
| 操作系统 | **Ubuntu 24.04 LTS x86_64**（推荐，CI 唯一环境）或原生 Linux 发行版 | 必须用大小写敏感文件系统；不要在 macOS/Windows 共享目录或 FAT/exFAT/NTFS 上编译 |
| Shell | **GNU Bash ≥ 4.3** | 代码使用 `local -n`（nameref）；macOS 自带 bash 3.2 会报 `local: -n: invalid option`，**不能直接编译** |
| 工具链 | GNU `patch`、`sed`、`awk`、`stat`、`install`、`cp -a`、git、make、python3、ccache、gcc/g++/clang、go、node/yarn、rustup、upx、padjffs2、po2lmo | `wrt_core/ci/setup_ci_environment.sh` 包含完整检查清单 |
| 内存 / 磁盘 | ≥ 16 GB RAM、≥ 150 GB 可用磁盘 | `build_wrt.yml` 专门有 `Free Disk Space` 步骤 |
| 容器模式 | 额外需要可用的 Docker | 主机仍需能运行 `docker build`/`docker run` |

依赖安装（原生 Linux）：

```bash
sudo apt -y update && sudo apt -y full-upgrade
sudo apt install -y dos2unix libfuse-dev
sudo bash -c 'bash <(curl -sL https://build-scripts.immortalwrt.org/init_build_environment.sh)'
```

CI 环境初始化脚本 `wrt_core/ci/setup_ci_environment.sh` 会校验 Ubuntu 24.04 noble/amd64，跳过 `apt full-upgrade`，安装 `dos2unix libfuse-dev rustup`（失败仅告警），并逐一检查 `gcc g++ clang llvm-config llc llvm-strip go node yarn gh ccache upx padjffs2 po2lmo`。

---

## 2. Fork 与源码同步

当前工作区本地仓库：`/Users/thewire/CodeBuddy/wrt_release`。

- `origin`：`git@github.com:qhjkofbobosh/wrt_release.git`，已推送 `main`（当前为基于上游 `c9596d2` 的单一整理提交），Actions `Build WRT` 已验证可成功产出固件；GitHub 写入使用 SSH Authentication Key（非 GPG）。
- `upstream`：`https://github.com/ZqinKing/wrt_release.git`（上游基线提交 `c9596d2`）。

```bash
cd /Users/thewire/CodeBuddy/wrt_release
git fetch upstream && git merge upstream/main   # 同步上游
git push origin main                            # 推送 fork
```

若本机缺少 `known_hosts` 导致 SSH 交互挂起，可用：

```bash
GIT_SSH_COMMAND="ssh -o StrictHostKeyChecking=accept-new -o BatchMode=yes" git push origin main
```

**本地完整代码包状态**：仓库已转为自包含本地 Git 仓库（无 partial clone / sparse-checkout 依赖），并已裁剪为 Redmi AX6 双变体、仅保留 PassWall 及其代理依赖；OAF 与 vlmcsd 已移除，SmartDNS 已显式关闭。此前下载的 Lucky 离线归档已按要求删除；全量压缩归档 `wrt_release-local-package.tar.gz` 当前版本早于第二轮稳定性加固与 ECM include 修复，如需分发请重新生成。

---

## 2.5 OrbStack Docker + 本地资源缓存（macOS 推荐流程）

针对 OrbStack（Apple Silicon）做了三处本地化增强，避免编译阶段反复访问 GitHub / Docker Hub：

1. `wrt_core/modules/container_build.sh`：`ensure_base_image()` 先查本地已缓存镜像，缺失时通过 `DOCKER_REGISTRY_MIRROR`（默认 `docker.1ms.run`）拉取并打回原标签；存在 `LOCAL_MIRROR_DIR` 时将其挂载到 `/build/.local_mirror`，通过 `GIT_CONFIG_COUNT`/`insteadOf` 把 `https://github.com/` 重定向到本地裸仓库，并把 `scripts/local_cache_bin` 放进容器 `PATH`。
2. `scripts/fetch_local_cache.sh`：扫描实际参与构建的 `wrt_core/`、`.github/` 中引用的 26 个 GitHub 仓库，经 `gh-proxy.com`（可 `GIT_PROXY=` 覆盖）预下载为 `local_cache/git/<owner>/<repo>.git` 浅裸镜像（开启 `uploadpack.allowFilter` 以支持 `--filter=blob:none` 稀疏检出），并缓存 ath11k Makefile 与 geoip 校验和到 `local_cache/raw/` + `map.tsv`。
3. `scripts/local_cache_bin/{curl,wget}`：按 `map.tsv` 把已缓存 URL 直接重定向到本地文件，未命中则回退真实命令。

使用步骤：

```bash
cd /Users/thewire/CodeBuddy/wrt_release

# 1) 检查 OrbStack / Docker 与缓存状态
bash scripts/orbstack_build.sh --check

# 2) 预拉取全部 26 个上游与第三方仓库镜像到本地（可稍后网络空闲时执行）
bash scripts/orbstack_build.sh --fetch redmi_ax6_immwrt container

# 3) 修改代码后编译（自动使用 local_cache，无需联网拉源码）
bash scripts/orbstack_build.sh redmi_ax6_immwrt container
# 进入容器调试：
bash scripts/orbstack_build.sh redmi_ax6_immwrt container_debug
# 临时强制走网络：
bash scripts/orbstack_build.sh --no-cache redmi_ax6_immwrt container
```

注意：
- 镜像默认 `immortalwrt/sdk:openwrt-25.12` 是 **linux/amd64**，OrbStack 在 Apple Silicon 上通过模拟运行；`make download` 下载 OpenWrt 源码包仍会访问 `downloads.immortalwrt.org`（可通过 OpenWrt 的 `DL_DIR`/镜像配置进一步本地化）。
- 开启本地镜像后，若 `local_cache/git/` 缺少某个仓库，git 会直接失败而不会回退网络；先执行 `--fetch` 补齐即可。
- `DOCKER_REGISTRY_MIRROR=""` 可禁用镜像加速；`GIT_PROXY=""` 可直连 GitHub。

---

## 3. 编译入口与五种模式

唯一主入口 `build.sh`，所有路径以脚本所在目录为锚，不依赖调用时的工作目录（`build.sh:6`）。

```bash
# 交互式选择设备 + 模式（仅限 TTY）
./build.sh

# 模式 1：完整构建（默认）
./build.sh redmi_ax6_immwrt

# 模式 2：只到 make defconfig，检查配置是否合法（改配置后首选）
./build.sh redmi_ax6_immwrt debug

# 模式 3：容器完整构建
./build.sh redmi_ax6_libwrt container

# 模式 4：容器 debug，执行到 make defconfig 后进入交互 shell
./build.sh redmi_ax6_libwrt container_debug

# 模式 5：只预览最终片段与装配顺序，不拉源码、不写构建目录
./build.sh redmi_ax6_immwrt config_preview
```

临时调整片段（与 GitHub Actions 的 `add_fragments` / `remove_fragments` 输入同义）：

```bash
ADD_CONFIG_FRAGMENTS=nss ./build.sh redmi_ax6_immwrt config_preview
REMOVE_CONFIG_FRAGMENTS=proxy ./build.sh redmi_ax6_immwrt config_preview
```

`debug` / `config_preview` 是**修改配置与新增设备时最省时间的验证手段**，不要一上来跑全量编译。

完整构建主流程（`build.sh:215-287`）：
1. 读 `.ini` → 解析片段 → `wrt_core/update.sh "$REPO_URL" "$REPO_BRANCH" "$BUILD_ROOT" "$COMMIT_HASH"`
2. `apply_config` 装配 `BUILD_ROOT/.config` → `remove_uhttpd_dependency`（启用 quickfile 时移除 luci-light/uhttpd）
3. `make defconfig` → `sync_x86_64_distfeeds`（x86_64 设备把默认 opkg 源架构改为 x86_64）
4. `debug` 到此退出；完整构建则可选 `ci/prepare_rust_host.sh prepare`，并注册 `EXIT` trap 做清理恢复
5. 清理 `bin/targets/` 下旧固件 → `make download -j(nproc*2)` → `make -j(nproc+1)`，失败自动降级 `make -j1 V=s`
6. 删除旧 `firmware/` 并重新收集 `*.bin / *.manifest / *efi.img.gz / *.itb / *.fip / *.ubi / *rootfs.tar.gz`，最后删除 `firmware/Packages.manifest`
7. 若存在 `action_build/`（CI），执行 `make clean`

容器模式由 `modules/container_build.sh` 实现：`BUILD_TARGET_SDK` 未设置时默认 `immortalwrt/sdk:openwrt-25.12`，基于该镜像追加 `sudo git jq build-essential cmake ...` 构建镜像，挂载仓库到 `/build`，传递 `ADD_CONFIG_FRAGMENTS`/`REMOVE_CONFIG_FRAGMENTS`，`--shm-size=8g --ipc=shareable --ulimit nofile=65535:65535`。

---

## 4. 配置系统详解

### 4.1 `.ini` 字段

```ini
REPO_URL=https://github.com/VIKINGYFY/immortalwrt.git
REPO_BRANCH=owrt
BUILD_DIR=imm-nss
CONFIG_FRAGMENTS=nssppe,proxy
# 可选：COMMIT_HASH=<sha>      锁定上游提交
# 可选：BUILD_TARGET_SDK=<镜像> 容器构建基础镜像
```

`BUILD_DIR` 决定本地源码目录；`action_build/` 存在时（CI）所有构建强制改用 `action_build`（`build.sh:229`、`modules/container_build.sh:43`）。`REPO_BRANCH` 缺省为 `main`，`COMMIT_HASH` 缺省为 `none`。

### 4.2 `.config` 装配优先级

```text
compile_base.config  →  <dev>.config  →  fragment1.config  →  fragment2.config ...
（始终生效）            （=n 可覆盖前者）   （按 EFFECTIVE_CONFIG_FRAGMENTS 顺序）
```

- 每个文件末尾必须**有换行符**，否则会产生 `CONFIG_xxx=y# ...` 拼接行（`tests/build_config.sh:45` 专门检测）。
- `compile_base` 是保留名，不能出现在 `ADD_CONFIG_FRAGMENTS`/`REMOVE_CONFIG_FRAGMENTS` 中；非法名字（含 `../`）会被正则拒绝。
- `REMOVE_CONFIG_FRAGMENTS` 只表示「不追加该片段」，**不会反向撤销**设备 `.config` 或 `compile_base.config` 里已写明的项。
- `make defconfig` 前后还有两个钩子（`wrt_core/modules/post_config_fixes.sh`）：`remove_uhttpd_dependency` 与 `sync_x86_64_distfeeds`。

### 4.3 片段对照

| 片段 | 内容 | 使用变体 |
|---|---|---|
| `proxy` | `luci-app-passwall`（裁剪未使用的代理内核） | `redmi_ax6_immwrt`、`redmi_ax6_libwrt` |
| `nss` | LiBwrt 高通 NSS 驱动、内存 profile、SQM/usteer-plus | `redmi_ax6_libwrt` |
| `nssppe` | VIKINGYFY 有线 PPE + 无线 NSS、qca-ppe-qos | `redmi_ax6_immwrt` |

> `usb.config`、`emmc.config`、`docker_deps.config` 已删除；两个 AX6 设备配置均显式禁用 USB 内核驱动。

---

## 5. `update.sh` 阶段顺序与模块索引

**阶段顺序不可调换**：`feeds install` 前只有 `feeds/*` 工作树，之后才生成 `package/feeds/*`。

| 阶段 | 关键函数 | 主要文件 |
|---|---|---|
| 1 `stage_repo_checkout` | `clone_repo`、`validate_build_repo`、`clean_up`、`reset_feeds_conf` | `modules/repo.sh` |
| 2 `stage_upstream_feeds_update` | `update_feeds` | `modules/feeds.sh` |
| 3 `stage_feed_source_cleanup` | `remove_unwanted_packages`、`remove_tweaked_packages` | `modules/feed_fixes.sh`、`modules/target_fixes.sh` |
| 4 `stage_custom_feed_prepare` | `install_custom_feed` | `modules/custom_feed.sh`、`modules/lib/feed_sync.sh`、`modules/verify.sh` |
| 5 `stage_pre_install_source_fixes` | 源码/feed 修改函数（含 `fix_qca_nss_ecm_fw4_include`、`quiet_nss_logging`） | `modules/{default_settings,source_sync,target_fixes,feed_fixes,passwall_fixes,luci_fixes,service_fixes,netfilter_fixes,docker}.sh` |
| 6 `stage_feeds_install` | `install_feeds` | `modules/feeds.sh` |
| 7 `stage_post_install_package_fixes` | `verify_custom_feed_installed_paths`、`docker_stack_sync_nftables_compat`、`update_script_priority`、`update_geoip`、`fix_openssl_ktls`、`fix_opkg_check`、`fix_netfilter_kmod_clash`、`fix_quectel_cm`、`install_pbr_cmcc` | `modules/{verify,docker,service_fixes,target_fixes,netfilter_fixes}.sh` |

模块速查：
- `modules/lib/common.sh`：`read_ini_by_key`、`get_repo_root`、`is_vikingyfy_owrt_build`、`is_zwrt_build`、`validate_runtime_files`
- `modules/lib/network.sh`：`network_retry`/`git_retry`/`curl_retry`/`wget_retry`（`NETWORK_RETRY_MAX`、`NETWORK_RETRY_DELAY`）
- `modules/lib/feed_sync.sh`：`sync_sparse_packages_to_feed_dir`（稀疏检出多包）、`sync_repo_root_package_to_feed_dir`（单包仓库，可 `keep_git=1` 保留 `.git`）
- `modules/feed_fixes.sh`：`remove_unwanted_packages`、`disable_netwiz_proxy_wakeup`、`install_netwiz_safety`、`fix_netwiz_permissions`、`fix_qca_nss_ecm_fw4_include`、`fix_rust_compile_error`
- `modules/target_fixes.sh`：`set_custom_task`（含 `enforce_conntrack_settings`）、`fix_set_irq_affinity`、`install_ecm_flush_hotplug`、`install_wifi_early_defaults`、`update_ath11k_fw`、`change_cpuusage`、`update_nss_diag`、`update_nss_pbuf_performance`
- `modules/config.sh` / `container_build.sh` / `post_config_fixes.sh`：只由 `build.sh` 加载，不由 `update.sh` 加载

---

## 6. 常见修改路径

### 6.1 新增设备
1. 在 `wrt_core/compilecfg/<dev>.ini` 写 `REPO_URL`、`REPO_BRANCH`、`BUILD_DIR`、`CONFIG_FRAGMENTS`；若上游不稳定可加 `COMMIT_HASH`。
2. 在 `wrt_core/deconfig/<dev>.config` 写 `CONFIG_TARGET_*`、`CONFIG_TARGET_DEVICE_*`、分区/包配置；注意与 `compile_base.config` 的去向与覆盖关系。
3. 当前 `992_set-wifi-uci.sh` 仅保留 `redmi,ax6 | redmi,ax6-stock` 分支；若扩展机型需在 `case "${board_name}"` 增加分支并实现 `<dev>_wifi_cfg()`；`VIKINGYFY owrt` 分支会自动通过补丁将脚本挂到 `mac80211.uc` hotplug，其余源（libwrt、imm-nss 等）由 `install_wifi_early_defaults` 安装的 `hotplug.d/ieee80211/20-wifi-defaults` 在 `10-wifi-detect` 之后兜底，新增机型时同样要保证模板默认 SSID 是 `LibWrt`（指纹判定依据）。
4. 把设备名加入 `.github/workflows/build_wrt.yml` 与 `release_wrt.yml` 的 `inputs.model.options`。
5. 验证：`./build.sh <dev> config_preview` → `./build.sh <dev> debug` → `bash tests/build_config.sh`（Linux 上）→ 完整构建或 CI。

### 6.2 增删预装软件包
- 通用包：`wrt_core/deconfig/common/compile_base.config`；设备专属：对应 `<dev>.config`；按能力组合：对应 `fragment.config`。
- 上游同名包冲突时，需在 `modules/feed_fixes.sh:remove_unwanted_packages` 中删除上游目录，并在 `modules/custom_feed.sh:install_custom_feed` 的 `custom_feed_sources` 或 `sync_repo_root_package_to_feed_dir` 增加来源。
- 若改动了 custom_feed 必选目录，同步更新 `required_feed_dirs`（`custom_feed.sh:92`）与 `verify_custom_feed_installed_paths`（`verify.sh:8`）。

### 6.3 修改/新增第三方补丁
- 将 `.patch` 放入 `wrt_core/patches/`，遵循 `--fuzz=0` 精确匹配（先 `--reverse --force --dry-run` 判已应用，再 `--forward --batch --dry-run` 预检，最后实际应用；可参考 `netwiz-no-proxy-wakeup.patch` 与 `tests/netwiz.sh`）。PassWall include 保护补丁 `passwall-include-guard.patch` 由 `passwall_fixes.sh:apply_passwall_include_guard` 应用，对应测试 `tests/passwall.sh`。
- `qca-nss-ecm` 的 fw4 include 修复不使用 `.patch`，而是由 `feed_fixes.sh:fix_qca_nss_ecm_fw4_include` 在 pre-install 阶段覆盖 `feeds/nss_packages/qca-nss-ecm` 的运行时文件并注入 Makefile 安装行，说明见 6.4 与 `tests/ecm_rate_limit.sh`。
- 在 `update.sh` 的合适阶段增加调用；**依赖 `package/feeds/*` 的补丁必须放在 `stage_post_install_package_fixes`**。
- 同步更新 `tests/fixtures/` 中的上游不可变快照并新增对应离线测试，避免上游升级后静默失效。

### 6.4 修改系统默认文件或运行时脚本
`wrt_core/files/` 与 `validate_runtime_files`（`modules/lib/common.sh:21`）白名单一一对应，新增文件必须加入白名单：
- `uci-defaults/990_root_password`：首启在 root 仍是空口令/被锁定时写入默认口令 `password`（`$6$` 哈希，`chmod 600 /etc/shadow`），已设置过口令时不动，sysupgrade 保留 `/etc/shadow` 即不会覆盖
- `uci-defaults/991_custom_settings`：幂等写入 conntrack 上限 65536（512 MB 内存下的安全值）、ESTABLISHED 超时 43200、UDP/ICMP 超时与 `nf_conntrack hashsize=16384`、把 dropbear 的 `DirectInterface` 写回 `lan`；`set_custom_task` 只清理旧版 `drop_caches` 与 `wireguard_watchdog` 定时任务并保持 `cronloglevel='9'`（不再注册 watchdog），并在 `S99` 阶段由 `enforce_conntrack_settings` 显式加载模块、应用并校验 `nf_conntrack_max`
- `uci-defaults/994_branding`：按 key 改写 `/etc/os-release`、`/etc/device_info`、`/etc/openwrt_release` 的厂商/型号/修订与 HOME/BUG/SUPPORT/FIRMWARE 链接（改为 `Redmi` / `Redmi AX6` / `v1` / 本仓库），并把 banner 第一条分隔线后的信息行（上游会渲染出 `Dave's Guitar`）换成本仓库标识；键缺失则追加，banner 无分隔线结构时原样保留，可重复执行
- `uci-defaults/992_set-wifi-uci.sh`：按 board_name 设置 Wi-Fi；仅在用户未自定义 SSID/加密时生效，country 仅在未设置时写入默认 `US`
- `uci-defaults/993_disable_ttyd`：首启关闭 ttyd（上游默认空口令监听 `@lan:7681`），只写 `ttyd.@ttyd[0].enable=0`，其余 ttyd 参数不动
- `uci-defaults/99-default-settings-chinese`：替换 `default-settings-chn` 上游脚本，仅设置中文时区与 NTP，移除 opkg 模式下无效的 `apk_mirror` 与 `/etc/apk` 操作
- `init.d/set-irq-affinity`：覆盖上游同名脚本，写入 RPS/XPS 前检查队列文件存在，避免非多队列接口刷错误
- `hotplug.d/iface/30-ecm-flush`：`wan*` / `pppoe*` 接口 `ifup` 时总是写 `ecm_db/defunct_all` 失效加速缓存（不动 conntrack），仅当该接口 IPv4 地址变化时才清 `/proc/net/nf_conntrack`，地址记录在 `/var/run/ecm-flush/<iface>`；由 `install_ecm_flush_hotplug` 安装到 qualcommax base-files
- `hotplug.d/ieee80211/20-wifi-defaults`：编号排在 wifi-scripts 的 `10-wifi-detect` 之后，仅当 section 仍是模板指纹（`ssid=LibWrt` 且 `encryption` 为空/`none`）时调用 `/usr/libexec/992_set-wifi-uci.sh --hotplug` 套用默认值并 `wifi reload`，消除“首启开放热点、二次重启才加密”的竞态；由 `install_wifi_early_defaults` 安装到 qualcommax base-files，配套要求非 VIKINGYFY 分支把 `992` 同时装到 `/usr/libexec`（755）
- `ecm/99-qca-nss-ecm.nft`、`ecm/qca-nss-ecm.nft`、`ecm/qca-nss-ecm.defaults`：`fix_qca_nss_ecm_fw4_include` 在 `stage_pre_install_source_fixes` 中覆盖 `feeds/nss_packages/qca-nss-ecm/files/` 并注入 Makefile 安装行，使 ECM 限速改为 fw4 `nftables` include（链定义进 `/etc/nftables.d/99-qca-nss-ecm.nft`，`forward_wan` 通过 `chain-append` include `/etc/firewall.d/qca-nss-ecm.nft`），不再用 script include 改 live 表；源码不含 qca-nss-ecm（如 VIKINGYFY owrt）时静默跳过
- `netwiz/netwiz-monitor-loop.sh`、`netwiz/netwiz-recovery`、`netwiz/99-netwiz-guard`：安全版 NetWiz 监控、开机恢复与防伪装热插拔脚本，由 `install_netwiz_safety` 覆盖并要求删除 `netwiz-autodetect.sh`。`99-netwiz-guard` 必须被覆盖：上游版本每次判定伪装都会 `iptables -I FORWARD` + `/etc/init.d/firewall reload`，造成反复全量重载；本仓库版本只插一条 `nft insert rule inet fw4 forward ether saddr ... drop` 即时生效，uci 规则照常 commit，带 mkdir 锁与 64 条上限
- `sbin/cpuusage`、`sbin/hnatusage`、`sbin/nss_diag.sh`：状态页 CPU/PPE/NSS 显示与诊断
- `pbr/pbr.user.cmcc[6]`：中国移动 IPv4/IPv6 策略路由
- `misc/tempinfo`：CPU/Wi-Fi 温度显示

安装路径与权限由 `modules/default_settings.sh`、`target_fixes.sh`、`feed_fixes.sh`、`service_fixes.sh` 决定，修改后用 `bash tests/runtime_files.sh`、`bash tests/ecm_flush.sh`、`bash tests/ecm_rate_limit.sh`、`bash tests/netwiz_safety.sh`、`bash tests/wifi_defaults.sh`、`bash tests/wifi_early_defaults.sh`、`bash tests/ttyd_defaults.sh`、`bash tests/nss_logging.sh`、`bash tests/branding.sh`、`bash tests/root_password.sh` 和 `bash tests/wireguard_cron.sh` 验证。conntrack 参数本身由 `bash tests/conntrack_defaults.sh` 覆盖。

### 6.5 修改 Docker / nftables 兼容逻辑
入口是 `modules/docker.sh:docker_stack_sync_nftables_compat`（由 `update.sh:132` 在 feeds install 后调用）。支持：
```bash
DOCKER_STACK_DRY_RUN=1 docker_stack_sync_nftables_compat "$BUILD_DIR"
DOCKER_STACK_STORAGE_DRIVER=overlay2 docker_stack_sync_nftables_compat "$BUILD_DIR"
```
函数会自动在 `package/feeds/packages/dockerd` 与 `feeds/packages/utils/dockerd` 两种布局中解析文件；改动时注意保持幂等与 `dry_run` 分支一致。

### 6.6 修改 CI
- 设备列表、片段输入、缓存 key（`openwrt-build-v1-<os>-<hashFiles('repo_flag')>-<run_id>-<attempt>`）：`.github/workflows/build_wrt.yml`、`release_wrt.yml`
- 缓存清理正则与删除安全校验：`.github/workflows/cleanup_cache.yml`（修改 `CACHE_FAMILY`/`CACHE_KEY_PATTERN` 前确认不会误删）
- 预克隆与国内镜像过滤：`wrt_core/ci/pre_clone_action.sh`
- Rust host 预编译：`wrt_core/ci/{prepare_rust_host,rust_host_cache}.sh`、`rust_prebuilt.mk`

---

## 7. 离线测试与验证

所有脚本位于 `tests/`，均使用临时目录与 stub，不烧录、不编译完整固件：

```bash
cd /Users/thewire/CodeBuddy/wrt_release
bash tests/build_config.sh        # 2 个 Redmi AX6 变体的 .config 边界、USB 禁用与片段装配、defconfig 钩子
bash tests/ci_preclone.sh         # repo_flag 与国内镜像过滤、执行权限校验
bash tests/conntrack_defaults.sh  # conntrack 默认值、S99 显式应用校验与可见失败
bash tests/branding.sh            # os-release/device_info/banner 品牌字段改写与幂等
bash tests/ecm_flush.sh           # WAN ifup 时失效 NSS ECM，仅地址变化时清 conntrack
bash tests/ecm_rate_limit.sh      # qca-nss-ecm fw4 nftables include 与 99-qca-nss-ecm UCI 配置
bash tests/feed_sync.sh           # 稀疏/单包同步与 Git 元数据保留策略
bash tests/feed_index.sh <sparse-immortalwrt-tree>   # 需一份上游源码树，验证真实 feeds 索引
bash tests/netwiz.sh              # 代理自动唤醒移除的幂等与部分写入拒绝
bash tests/netwiz_safety.sh       # 删除自动探测、空闲休眠、遗留 WAN 备份清理与防伪装脚本覆盖
bash tests/netwiz_guard.sh        # 防伪装只做 nft 增量插入（无 firewall reload）、上限与锁合批
bash tests/nss_logging.sh         # qca-nss-drv enable_log 关闭（两种上游布局、幂等、缺包跳过）
bash tests/passwall.sh            # PassWall include 保护补丁与四种运行场景
bash tests/root_password.sh       # root 默认口令首启写入、已设口令不被覆盖
bash tests/pbr_sync.sh            # PBR 1.2.4 上游快照成对同步
bash tests/repo_safety.sh         # 构建目录独立性与 origin 校验
bash tests/runtime_files.sh       # files/ 安装路径与权限
bash tests/rust_host_prebuilt.sh  # Rust host 预编译/缓存恢复
bash tests/tempinfo.sh            # 温度脚本输出
bash tests/ttyd_defaults.sh       # ttyd 首启默认关闭的幂等与参数保留
bash tests/wifi_defaults.sh       # Wi-Fi 默认值 hotplug/uci-defaults 行为
bash tests/wifi_early_defaults.sh # 首启 Wi-Fi 竞态兜底：模板指纹判定、幂等、安装路径与权限
bash tests/wireguard_cron.sh      # custom_task 不再注册 wireguard_watchdog，只清理历史残留
```

**平台注意**：测试套件面向 Linux/GNU 工具链设计。在 macOS（bash 3.2、BSD patch、BSD stat）上实测 `ci_preclone.sh`、`conntrack_defaults.sh`、`ecm_rate_limit.sh`、`feed_sync.sh`、`netwiz.sh`、`passwall.sh`、`pbr_sync.sh`、`repo_safety.sh`、`ttyd_defaults.sh`、`wifi_defaults.sh` 通过；`ecm_flush.sh`/`netwiz_safety.sh`/`wifi_early_defaults.sh` 的权限断言使用 `stat -c`，在 macOS 上仅 `stat` 步骤失败；`build_config.sh` 因 bash 3.2 不支持 `local -n` 失败，`runtime_files.sh`/`rust_host_prebuilt.sh` 因 `stat -c`/`chmod --reference` 为 GNU 语法失败，`tempinfo.sh` 受 BSD `echo -n` 行为差异影响。本轮新增的 `branding.sh`、`root_password.sh`、`wireguard_cron.sh`、`netwiz_guard.sh` 依赖 GNU `sed -i`，macOS 上会直接报错，同样请在容器内执行。**正式验证请在 Ubuntu 24.04 或容器内执行**。

---

## 8. 产物、日志与排错

| 位置 | 内容 |
|---|---|
| `firmware/` | 最终固件与 `.manifest`，每次完整构建前清空重建；`Packages.manifest` 被删除 |
| `<BUILD_DIR>/bin/targets/` | OpenWrt 原始产物全集（含 ipk/apk/kmod 包） |
| `build-<dev>-<时间>.log` | 容器模式自动 tee 的日志（`build_container.sh:65`） |
| `<BUILD_DIR>/logs/` | OpenWrt 包编译日志；`clean_up` 会在下次构建时清空 |
| CI Artifact / Release | `firmware/*.*` + `kmods_<model>_<kernel>_<date>.tar.gz`；Release 正文含源码、内核版本、Wi-Fi 密码、LAN 地址、插件清单 |

常见故障定位：

| 现象 | 原因与处理 |
|---|---|
| `local: -n: invalid option` | bash < 4.3（macOS 常见），换 Linux 或安装 bash 5 |
| `错误：构建目录不是独立的源码仓库` | `BUILD_DIR` 指向本编排仓库内部或 origin 与 `.ini` 不符；删除旧目录重新构建 |
| `错误：Passwall patch 无法应用` | 上游源码漂移，检查对应 `wrt_core/patches/*.patch` 与 `tests/fixtures/` 快照 |
| `错误：无法为 PassWall 应用 include 保护补丁` / `错误：无法移除 NetWiz 代理自动唤醒` | 上游 `nftables.sh` 或 `netwiz`/`netwiz_dev` 结构漂移；对照 `tests/passwall.sh`、`tests/netwiz.sh` 更新补丁与 fixtures |
| `错误：qca-nss-ecm Makefile 缺少预期的安装锚点` | 上游 `feeds/nss_packages` 的 `qca-nss-ecm` 安装行变化；更新 `feed_fixes.sh:fix_qca_nss_ecm_fw4_include` 的 `anchor` 与 `tests/fixtures/qca-nss-ecm.Makefile` |
| `错误：<repo> 仓库缺少以下必要目录` | 第三方源上游改了目录名或分支，更新 `modules/custom_feed.sh` 的 `custom_feed_sources`/`required_feed_dirs` |
| `fatal: could not fetch ... from promisor remote` | 本地使用了部分克隆，需联网补齐 blob；或改用完整 `git clone` |
| 开启本地镜像后 git 拉取失败 | 执行 `bash scripts/orbstack_build.sh --fetch <dev> container` 补齐 `local_cache/git/`，或用 `--no-cache` 临时走网络 |
| `make -j1 V=s` 被触发 | 并行编译失败，查看终端最后的单线程详细日志定位具体包 |
| 网络超时 / 504 | 调整 `NETWORK_RETRY_MAX`、`NETWORK_RETRY_DELAY`；CI 已移除 `projectsmirrors.json` 中的国内源 |

---

## 9. 维护建议

1. **每次改动先 `config_preview` 再 `debug`**，最后才全量编译，避免在 100GB 源码树上反复试错。
2. **修改上游锚点时同步更新 fixtures 与离线测试**，保证 `tests/` 能在 CI 之外快速发现上游漂移。
3. **保持补丁幂等**：优先使用 `--reverse --dry-run` 判断 + `--fuzz=0` 应用，避免重复执行破坏源码树。
4. **尊重阶段边界**：`feeds install` 前只改 `feeds/*` 与源码树，之后才改 `package/feeds/*`。
5. **新增 CI 缓存/清理逻辑时保留严格 key 校验**，避免误删其他构建缓存。
6. **发布固件注意 GPL-3.0 与第三方包许可证义务**，并在 Release 正文中保留源码、内核与默认凭据说明。
