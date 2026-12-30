# wrt_release 项目深度解读

> 分析对象：`https://github.com/ZqinKing/wrt_release`，上游基线提交 `c9596d2`（`fix(netwiz): skip DHCP-triggered DNS restarts`，2026-12-26）。
> 本地 Fork：`/Users/thewire/CodeBuddy/wrt_release`；远程 `origin` = `git@github.com:qhjkofbobosh/wrt_release.git`（`upstream` 为原仓库），当前 `main` 为基于上游 `c9596d2` 的单一整理提交，GitHub Actions 云编译已启用并成功产出过固件。
> 裁剪范围：Redmi AX6 双变体、仅保留 PassWall 及其代理依赖、NSS/ECM 加速，OAF 与 vlmcsd 已移除。
> 许可：GPL-3.0；语言：Shell（Bash 为主）；社区规模：约 736 star / 598 fork（2026-12-27 查询 GitHub API）。

---

## 1. 项目概述与定位

`wrt_release` **不是 OpenWrt 的源码仓库，也不是单个厂商的固件包**，而是一个面向多品牌软路由/路由器/迷你主机的「固件构建编排与发行工程」（firmware build orchestration & release factory）。

原上游解决的核心问题是：不同硬件厂商（高通 IPQ、联发科 Filogic、Airoha、x86、PON、ZX/中兴等）需要不同上游 OpenWrt 分支、不同内核驱动（NSS/PPE/HNAT）、不同分区与 Wi-Fi 校准数据，同时希望输出**统一的功能集、统一的 UI 主题（Vantage）、统一的默认体验，并能一键云编译发布**。本本地副本已收敛为「同一款设备（Redmi AX6）的两套上游分支」的精简构建工程。

一句话定位：**用「设备元数据 + 分层 Kconfig 片段 + 静态阶段式源码改写脚本 + GitHub Actions」把 2 套异构 OpenWrt 上游源码收敛成 Redmi AX6 双变体的标准化可刷写固件产品线。**

项目边界清晰：
- 自己维护的是「配方、补丁、运行时默认文件、编排脚本、CI 与测试」；
- 内核、基础系统、绝大多数应用来自上游源码与第三方 feed，构建时动态拉取；
- 产出为 `firmware/` 下的 `.bin / .ubi / .itb / .fip / *efi.img.gz / *rootfs.tar.gz` 以及 `.manifest`，并在 CI 中打包 kmod 归档与 GitHub Release。

---

## 2. 核心功能模块

### 2.1 设备矩阵与元数据（2 个设备配置）

每个设备由一对同名文件定义，且只有成对存在才会出现在交互列表（`build.sh:15`）：

| 文件 | 职责 |
|---|---|
| `wrt_core/compilecfg/<dev>.ini` | `REPO_URL`、`REPO_BRANCH`、`BUILD_DIR`、可选 `COMMIT_HASH`（锁定具体上游提交）、`CONFIG_FRAGMENTS`、`BUILD_TARGET_SDK`（容器镜像） |
| `wrt_core/deconfig/<dev>.config` | `CONFIG_TARGET_*`、多机型 profile 与每机型包列表（`CONFIG_TARGET_DEVICE_PACKAGES_*`）、镜像大小、设备专用包开关 |

覆盖 2 套上游源码：`VIKINGYFY/immortalwrt`（`owrt`，PPE+NSS，对应 `redmi_ax6_immwrt`）与 `LiBwrt/openwrt-6.x`（`25.12-nss`，纯 NSS，对应 `redmi_ax6_libwrt`）。

设备配置：`redmi_ax6_immwrt`（`CONFIG_FRAGMENTS=nssppe,proxy`）与 `redmi_ax6_libwrt`（`CONFIG_FRAGMENTS=nss,proxy`），均构建 `qualcommax/ipq807x` 的 `redmi_ax6` 与 `redmi_ax6-stock` 双 profile，并显式关闭全部 USB 驱动（`kmod-usb-core/dwc3/dwc3-qcom/xhci-hcd/usb2/usb3/usb-storage`）。

### 2.2 分层配置装配与片段系统

`wrt_core/modules/config.sh` 实现了可组合、可预览的 Kconfig 装配，顺序固定且**后写覆盖先写**：

1. `wrt_core/deconfig/common/compile_base.config`（始终生效，禁止作为 fragment 名传入或移除）
2. `wrt_core/deconfig/<dev>.config`（可用 `=n` 覆盖基础配置里的单项）
3. `EFFECTIVE_CONFIG_FRAGMENTS` 逐个追加（由 `.ini` 的 `CONFIG_FRAGMENTS` + `ADD_CONFIG_FRAGMENTS` − `REMOVE_CONFIG_FRAGMENTS` 得出）

3 个共享片段（USB / eMMC / docker_deps 已删除）：`proxy`（PassWall）、`nss`（LiBwrt 高通 NSS 驱动与内存 profile）、`nssppe`（VIKINGYFY 有线 PPE + 无线 NSS）。

`./build.sh <dev> config_preview` 只打印片段组合与装配顺序，不拉源码、不写构建目录；片段名经正则 `^[a-z0-9][a-z0-9_-]*$` 校验，移除 `nss` 会给出高风险告警（`config.sh:83`）。

### 2.3 源码拉取、feeds 治理与第三方插件同步

`wrt_core/update.sh` 用显式 8 阶段编排，顺序不可调换（`update.sh:52`）：

1. `stage_repo_checkout`：`clone_repo` + `validate_build_repo` + `clean_up` + `reset_feeds_conf`（`git reset --hard origin/<branch>`、可选 `COMMIT_HASH` checkout）
2. `stage_upstream_feeds_update`：`update_feeds`，裁剪上游 feeds.conf 并加入 bandix 等 feed，执行 `./scripts/feeds update -a`
3. `stage_feed_source_cleanup`：`remove_unwanted_packages` / `remove_tweaked_packages`，清理会与自定义包冲突的上游目录及 `DEFAULT_PACKAGES.tweak`
4. `stage_custom_feed_prepare`：`install_custom_feed`，用 `git clone --depth 1 --filter=blob:none --sparse` 从 5 个外部仓库**稀疏同步** PassWall 及其代理依赖与基础应用到 `BUILD_DIR/custom_feed`，以 `src-link` 注册为本地 feed，并校验必需目录全部存在
5. `stage_pre_install_source_fixes`：静态修改函数（见 2.4 / 2.5 / 2.6），已移除 MosDNS / SmartDNS / Lucky / EasyTier / AdGuardHome / OAF / vlmcsd 的同步与默认启用逻辑
6. `stage_feeds_install`：`./scripts/feeds install -a -f` + 强制安装 Vantage 主题与 dashboard
7. `stage_post_install_package_fixes`：依赖 `package/feeds/*` 的修正（脚本启动优先级、geoip 精简、OpenSSL kTLS、opkg patch、netfilter kmod 冲突、quectel-cm、PBR CMCC）
8. `verify_custom_feed_installed_paths` 做安装后一致性断言

自定义 feed 来源（裁剪后）：
- `kenzok8/small-package`：仅同步 PassWall 调用的代理/分流依赖（`xray-core`、`xray-plugin`、`dns2tcp`、`dns2socks`、`haproxy`、`hysteria`、`naiveproxy`、`shadowsocks-rust`、`sing-box`、`v2ray-core`、`v2ray-geodata`、`geoview`、`v2ray-plugin`、`tuic-client`、`chinadns-ng`、`ipt2socks`、`trojan-plus`、`simple-obfs`、`shadowsocksr-libev`、`v2dat`）
- `Openwrt-Passwall/openwrt-passwall-packages`（`tcping`）与 `Openwrt-Passwall/openwrt-passwall`（`luci-app-passwall`）
- `huchd0/luci-app-netwiz`（`luci-app-netwiz`）、`ZqinKing/luci-app-usteer-plus`（单包）

已删除 AdGuardHome LuCI、MosDNS / geo2txt、SmartDNS（含 `100-smartdns-optimize.patch` 与 4 个 PassWall 联动补丁）、EasyTier、Lucky（含两个离线归档）、vlmcsd / luci-app-vlmcsd、OpenAppFilter（`destan19/OpenAppFilter`）、eMMC-Health、airoha-npu 的同步与修正逻辑。

所有网络操作走 `modules/lib/network.sh` 的指数退避重试（`NETWORK_RETRY_MAX` 默认 5 次，5s→10s→20s…），git 额外设置 `http.lowSpeedLimit=1000`。

### 2.4 平台、内核与性能适配

- **高通 NSS / PPE**：`nss.config` / `nssppe.config` 选择内存 profile、驱动模块与 SQM/usteer-plus；`remove_something_nss_kmod` 剔除冲突 kmod，`update_nss_pbuf_performance` 关闭 pbuf 自动扩缩，`update_nss_diag` 替换诊断脚本，`update_script_priority` 固定 NSS 驱动 START=88、pbuf START=89；`fix_qca_nss_ecm_fw4_include` 将 `qca-nss-ecm` 的限速 include 从 fw4 script 改为 `type=nftables`（`/etc/nftables.d/99-qca-nss-ecm.nft` 定义 `ecm_rate_limit` 链，`/etc/firewall.d/qca-nss-ecm.nft` 以 `chain-append` 注入 `forward_wan`，进入 zone verdict 之前），使 1000pps 限速随 fw4 重载真正生效；`VIKINGYFY` 分支使用 `/sbin/cpuusage --ppe-nss` 显示 PPE/NSS 活跃流数，联发科分支用 `hnatusage` 显示 HNAT/PPE 表项。新增 `30-ecm-flush` hotplug：WAN `ifup` 时总是写 `ecm_db/defunct_all` 失效 ECM 加速缓存（不动 conntrack），仅当该接口 IPv4 地址变化时才清空 conntrack，消除 BRAS 强制重拨后的旧会话加速流残留，同时不打断内网长连接/VPN/下载。
- **首次开机默认值**：`990_root_password` 在 root 仍为空口令/被锁定时写入默认口令 `password`（`$6$` 哈希，已设口令不覆盖）；`994_branding` 改写 `os-release` / `device_info` / `openwrt_release` 的厂商（`Redmi`）、型号（`Redmi AX6`）、修订（`v1`）与链接（指向本仓库），并替换 banner 信息行里上游的 `Dave's Guitar` 代号；`993_disable_ttyd` 关闭空口令 ttyd。
- **内存与 conntrack 稳定性**：`991_custom_settings` 写入 `nf_conntrack_max=65536`（512 MB 内存收敛值）、`tcp_timeout_established=43200`、`hashsize=16384`，`S99custom_task:enforce_conntrack_settings` 在模块加载后显式 `sysctl -w` 并校验最终值、失败写日志；`compile_base.config` 启用 `zram-swap` + `kmod-zram`（LZO）及 BusyBox swap 工具，为 512 MB 内存设备提供压缩交换，降低 xray-core OOM 概率。
- **Wi-Fi 固件与首次配置**：`update_ath11k_fw` 同步 `VIKINGYFY/owrt` 的 ath11k-firmware Makefile 并切换为 `-ddwrt` 包名；`fix_default_set` 注入 Vantage 默认主题与 `991_custom_settings` / `992_set-wifi-uci.sh`（裁剪后仅匹配 `redmi,ax6` 与 `redmi,ax6-stock`，写入信道 149/1、HE80/HE20、发射功率 22/21、SSID `Redmi_AX6_5G` / `Redmi_AX6`、密码 `12345678` 与 802.11k/v/WNM 参数，且仅在用户未自定义 SSID 时生效）；针对 VIKINGYFY `owrt` 使用零模糊补丁将 Wi-Fi 默认配置提前到 `mac80211.uc` hotplug 流程；libwrt / imm-nss 等未打该补丁的源由 `install_wifi_early_defaults` 安装 `hotplug.d/ieee80211/20-wifi-defaults`（编号紧跟 `10-wifi-detect`）兜底：仅当 section 仍是 `LibWrt`/`encryption=none` 模板指纹时调用 `/usr/libexec/992_set-wifi-uci.sh --hotplug` 并 `wifi reload`，避免首启开放热点；`993_disable_ttyd` 首启关闭空口令监听的 ttyd。
- **Netfilter 与内核版本兼容**：`netfilter_fixes.sh` 处理 Linux 6.12/6.18 的 `CONFIG_IP_NF_IPTABLES_LEGACY` 映射和 `kmod-iptables` 依赖冲突，并移除重复的 `nf_conntrack_bridge` 映射。
- **构建工具链**：`fix_rust_compile_error` 关闭 `download-ci-llvm` 并在 padavanonly 源码上强制 Rust ≥ 1.94.1；CI 中 `ci/prepare_rust_host.sh` 检测到启用 `rust/host` 时复用 runner 预装 rustup 工具链并生成 `ci-prebuilt.mk`，避免每次源码编译 Rust host，退出时用 `trap` 恢复缓存文件。
- **其他系统微调**：默认 LAN `192.168.1.1`、`dnsmasq-full`、openssl 替代 mbedtls、WINS/WoL/UPnP/自动重启、nginx 默认 443 自签 + `/mnt/tmp` 临时文件、uWSGI `limit-as=8192`、`default-settings-chn`（替换掉 opkg 模式下无效的 apk 镜像脚本）、opkg distfeeds `24.10-SNAPSHOT`、时区/备份列表（`/etc/config/passwall`）；`set_custom_task` 不再依赖 boot 阶段的 `wg show`，`set-irq-affinity` 已补充队列路径存在性检查。

### 2.5 Docker + nftables 栈统一（最大单项模块）

`wrt_core/modules/docker.sh`（935 行）将 dockerd / Dockerman 从 iptables 迁移到 nftables 默认后端：改写 `dockerd` Makefile 的 `DEPENDS`、放宽 vendored 版本检查、为缺少 nftables 逻辑的 `dockerd.init` 做原位补丁（nft prereq、process_config、错误处理、iptables 分发、nft 规则 helper）、强制 `firewall_backend=nftables`、设置 IPv4/IPv6 forwarding sysctl，并同步 Dockerman 后端兼容。`docker_stack_sync_nftables_compat` 支持 `dry_run` 与可选 `storage_driver`；裁剪后 `docker_deps.config` 已删除，该模块仅保留共享兼容逻辑。

### 2.6 PassWall / NetWiz 等应用定制

- `passwall_fixes.sh` 保留 PassWall 规则微调、Xray 调优与 include 保护补丁；清空 `chnlist`、调整 Xray `maxRTT`/`sampling`。`passwall-include-guard.patch` 让生成的 `/var/etc/passwall.include` 在恢复 nft 表前检查 PassWall 启用状态与代理核心进程存活，异常时删除 `inet passwall` 表，避免 LAN DNS/80/443 被劫持到失效端口。SmartDNS 联动补丁（4 个 `passwall-smartdns-*.patch`）已随 SmartDNS 一并删除，并显式关闭 PassWall 的 `INCLUDE_SmartDNS` 与 `smartdns` 包，避免 aarch64 默认选中 SmartDNS。
- **OpenAppFilter 已移除**：OAF 官方要求关闭软硬件加速（高通 AX 系列还需延迟/禁用 ECM）且与 PassWall 等插件冲突，本固件默认启用 NSS/ECM，因此不再同步 OAF 源、不再启用 `luci-app-oaf`，并保留 feed 侧 `luci-app-appfilter` / `open-app-filter` 清理以避免官方源带入。
- `netwiz-no-proxy-wakeup.patch` 移除 NetWiz 的代理自动唤醒，`fix_netwiz_permissions` 固定 7 个执行文件权限为 755；`install_netwiz_safety` 删除 `netwiz-autodetect.sh`，用空闲 30 秒休眠的安全版 `netwiz-monitor-loop.sh`、只清理遗留 WAN 备份的 `netwiz-recovery` 覆盖上游脚本，并覆盖 `99-netwiz-guard`（上游每次判定伪装都 `iptables -I FORWARD` + `firewall reload`，本仓库改为单条 `nft insert rule inet fw4 forward ether saddr ... drop` 即时生效、不重载整份 ruleset，带 mkdir 锁与 64 条上限；此前该脚本未被覆盖安装，镜像里跑的是上游 reload 版本）。保留手动向导但不再自动探测/改写 WAN 协议。
- `install_pbr_cmcc` 注入中国移动 IPv4/IPv6 策略路由用户脚本（`pbr.user.cmcc[6]`）。
- 已删除 `update_lucky` 与 `wrt_core/assets/` 内两个离线归档、`update_mosdns_deconfig`、`update_smartdns`、`update_easytier` 及 `fix_cups_libcups_avahi_depends`。

### 2.7 五种构建模式、容器与 CI/CD

| 模式 | 行为 |
|---|---|
| 默认 | 拉源码 → 8 阶段修正 → 装配 `.config` → `make defconfig` → `make download` → `make -j(nproc+1)`（失败自动 `make -j1 V=s`）→ 收集固件到 `firmware/` |
| `debug` | 执行到 `make defconfig` 停止，不编译，用于检查配置 |
| `container` | 基于 `BUILD_TARGET_SDK`（默认 `immortalwrt/sdk:openwrt-25.12`）构建镜像，挂载仓库到 `/build` 执行完整构建 |
| `container_debug` | 容器内执行 debug 后进入交互 bash |
| `config_preview` | 仅输出片段解析与装配顺序 |

GitHub Actions 共 3 个工作流：
- `.github/workflows/build_wrt.yml`：手动触发（2 个 Redmi AX6 变体下拉 + `add_fragments`/`remove_fragments`），清理磁盘、初始化 Ubuntu 24.04 环境、`pre_clone_action.sh` 写 `repo_flag` 并过滤国内镜像、`actions/cache` 缓存 `.ccache` 与 `staging_dir/{host,toolchain-*}`、打印构建前后机器快照、上传 `firmware/*.*` 为 artifact。
- `.github/workflows/release_wrt.yml`：同样流程，额外从 `.manifest` 提取内核版本、打包所有 `kmod*.ipk/apk` 为 `kmods_<model>_<kernel>_<date>.tar.gz`、生成含源码/kernel/Wi-Fi 密码/LAN 地址/插件清单的 Release 说明并发布（已移除 `n1_immwrt` 专用 `unifreq/openwrt_packit` 步骤）。
- `.github/workflows/cleanup_cache.yml`：`workflow_run` 成功后按严格 key 正则清理被替代的旧缓存，拒绝非法 key/非数字 cache id 删除。

### 2.8 质量护栏与测试体系

`tests/` 下离线脚本 + `tests/fixtures/` 上游不可变快照（TCPing、CUPS、luci.mk、VIKINGYFY mac80211.uc/10-wifi-detect、PBR 1.2.4、NetWiz RPC 摘录、PassWall `gen_include()` 摘录、qca-nss-ecm Makefile/默认脚本等）验证：配置装配与片段边界、feed 稀疏/单包同步与索引、构建仓库安全（拒绝非独立仓库或错误 origin）、PBR 同步、NetWiz 代理唤醒与自动探测移除、PassWall include 保护、ECM flush hotplug、qca-nss-ecm fw4 nftables include 与 uci-defaults、conntrack 默认值/启动应用、运行时文件安装、Rust host 预编译缓存、tempinfo、Wi-Fi 默认值脚本、首启 Wi-Fi 竞态兜底、ttyd 默认关闭、NSS 日志关闭、ECM flush 的分级触发、root 默认口令（不覆盖已设口令）、品牌字段改写与 banner 信息行、以及 `custom_task` 不再注册 `wireguard_watchdog`、NetWiz 防伪装脚本必须被覆盖且运行时只做 nft 增量插入（`tests/netwiz_guard.sh` 覆盖单条插入、幂等、64 条上限与锁合批）。大部分测试使用临时目录与 stub，无需路由器或完整源码；`tests/feed_index.sh` 需传入上游源码树。

---

## 3. 技术架构

```text
                      ┌───────────────────────────────────────────────┐
                      │  入口：build.sh（设备/模式/片段解析、固件收集）   │
                      └───────────────┬──────────────────┬────────────┘
                                      │                  │ container* 模式
                    ┌─────────────────▼────────┐   ┌──────▼─────────────────┐
                    │ wrt_core/modules/config.sh│   │ modules/container_build.sh│
                    │  compile_base+device+frags│   │ build_container.sh      │
                    └─────────────────┬────────┘   └────────────────────────┘
                                      │
                     ┌────────────────▼────────────────┐
                     │  wrt_core/update.sh（8 静态阶段） │
                     │  lib/{common,network,feed_sync} │
                     └──────┬───────────────┬─────────┘
                            │               │
       ┌────────────────────▼───┐   ┌────────▼─────────────────────────┐
       │ 2 套上游 OpenWrt 源码   │   │ 职责模块 + 7 个 patches          │
       │ feeds/* + custom_feed  │   │ + files/ 运行时脚本               │
       └────────────────────┬───┘   └────────┬─────────────────────────┘
                            └────────┬───────┘
                        ┌────────────▼─────────────┐
                        │ make defconfig / download │
                        │ make -j / firmware/       │
                        └────────────┬─────────────┘
                          ┌──────────▼───────────┐
                          │ GitHub Actions 3 流   │
                          │ artifact / Release    │
                          └──────────────────────┘
```

关键架构特征：
- **静态阶段划分**：`update.sh` 严格区分 `feeds install` 前后的文件树（`feeds/*` vs `package/feeds/*`），避免路径竞态；模块按职责拆成多个 `.sh` + 3 个 `lib/`，加载时只定义函数，执行顺序集中在 `update.sh`。
- **声明式 + 命令式混合**：设备与软件包用声明式 `.ini`/`.config`，需要改写上游 Makefile、init 脚本、Kconfig 的地方用命令式 `sed`/`patch`；关键 patch 使用「先 `--reverse --dry-run` 判断是否已应用，再 `--forward --fuzz=0` 应用」实现幂等与上游漂移检测。
- **安全边界**：`validate_build_repo` 校验构建目录必须是独立 git 仓库、origin 与 `REPO_URL` 一致，且不能位于本编排仓库内部；`clean_up` 每次删除 `.config`/`tmp` 并 `git reset --hard origin/<branch>`，保证可重复构建基线一致。
- **离线可用性**：默认片段与设备配置全部入库；另提供 `scripts/fetch_local_cache.sh` + `scripts/orbstack_build.sh`，可将 Git 镜像与 raw 资源预缓存到 `local_cache/`，在 OrbStack 容器内经 `git insteadOf` 与 `curl`/`wget` shim 完全从本地拉取。

---

## 4. 目标实现情况评估

| 项目目标 | 实现情况 | 证据 |
|---|---|---|
| 多厂商/多平台统一固件产出 | **已实现**：2 个配置覆盖 Qualcomm IPQ807x（Redmi AX6）的 ImmortalWrt(PPE+NSS) 与 LiBwrt(纯 NSS) 双分支，并显式禁用 USB 驱动 | `compilecfg/*.ini`、`README` 设备表 |
| 开箱即用的统一体验 | **已实现**：Vantage 主题 + dashboard、LAN 192.168.1.1、Wi-Fi 密码 12345678、按机型的 Wi-Fi 默认值、conntrack 65536 + 超时收敛（避免数日后 NAT 表耗尽，同时控制在 512 MB 内存可承受范围）、中文默认设置与主题迁移补丁 | `default_settings.sh`、`luci_fixes.sh`、`files/uci-defaults/` |
| 高性能转发（NSS/PPE/HNAT） | **已实现**：按源码族分别启用 `nss` 或 `nssppe`，配套内存 profile、pbuf、启动顺序与诊断工具 | `nss.config`、`nssppe.config`、`target_fixes.sh`、`files/sbin/` |
| Docker nftables 兼容逻辑 | **模块保留，片段已删**：`modules/docker.sh` 的 nftables 兼容修正仍在流水线中执行，但 `docker_deps.config` 已删除、AX6 默认不启用 Docker | `modules/docker.sh` |
| 代理与运维生态整合 | **已收敛**：仅保留 PassWall 及其调用的代理/分流依赖，叠加 PBR、QoS/SQM；AdGuardHome、MosDNS、SmartDNS、EasyTier、Lucky、vlmcsd、OAF、USB/eMMC 挂载与共享已删除 | `custom_feed.sh`、`passwall_fixes.sh`、`deconfig/common/` |
| 稳定性与可重复构建 | **基本实现**：仓库校验、reset 基线、幂等 patch、CI 缓存、测试护栏；但大量 `sed`/`patch` 依赖上游文件结构，上游变更时仍需人工跟进 | `repo.sh`、`feed_fixes.sh`、`tests/` |
| 一键云编译与正式发布 | **已实现**：手动触发构建/发布双流、kmod 归档、Release 说明、缓存清理 | `.github/workflows/` |
| NSS 加速与 OAF 冲突处理 | **已解决**：OAF 与 NSS/ECM 硬件加速不兼容，已移除 OAF 源、配置与测试，保留 NSS/ECM 加速 | `compile_base.config`、`custom_feed.sh`、`feed_fixes.sh` |

**局限与风险**（修改前必须知晓）：
1. **上游漂移敏感**：多处 `sed`/`patch` 使用精确锚点与 `--fuzz=0`，上游 Makefile/init 改动会导致构建立即失败（这是有意的护栏，不是 bug）。
2. **强网络依赖**：构建时动态拉取 2 套上游与 5 个第三方源；可先执行 `scripts/fetch_local_cache.sh --check` / 预拉取以转为本地资源。CI 已配置重试与镜像过滤。
3. **主机平台限制**：需要 Linux + GNU coreutils/patch + Bash ≥ 4.3（使用了 `local -n` nameref）；macOS 默认 bash 3.2 无法运行 `build.sh`，应使用 OrbStack 容器构建。
4. **合规义务**：GPL-3.0，分发固件需履行源码开放与许可证义务；第三方包各有独立许可。
5. **OAF 兼容性**：OpenAppFilter 与硬件加速插件及 PassWall 冲突，已移除；如需应用过滤，需自行关闭 NSS/ECM 后再评估重新引入。
6. **存储与资源**：完整构建通常需要 100GB+ 磁盘、16GB+ 内存；CI 专门增加了释放磁盘步骤。

---

## 5. 适用场景

**适合：**
- 持有 Redmi AX6 的用户，希望在 VIKINGYFY ImmortalWrt（PPE+NSS）与 LiBwrt（纯 NSS）两套上游之间选择，获得精简、带硬件加速与 PassWall 代理能力的开箱固件；
- 希望以「最小代理依赖 + NSS/ECM 加速」为基线自行增补软件包的固件维护者；
- 想学习/复用「多上游 OpenWrt 固件构建工程化」实践（feed 稀疏同步、阶段化补丁、CI 缓存、固件发布、OrbStack 本地资源镜像）的开发者；
- 使用 GitHub Actions 或 OrbStack 云/容器编译，不想本地搭建完整 OpenWrt 编译环境。

**不适合：**
- 需要极致精简、只保留最小套餐的固件（本项目默认功能集偏「All-in-One 家庭网关」）；
- 需要严格生产级可审计供应链/离线全量源码构建的场景（本项目依赖大量实时外部仓库）；
- 在 macOS / Windows 原生环境直接编译（应使用 Ubuntu Linux 或 `container` 模式）。
