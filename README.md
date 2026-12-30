# 编译指南

本仓库用于按设备配置自动拉取 OpenWrt / ImmortalWrt / LiBwrt 源码、应用自定义补丁与软件包配置，并输出固件到 `firmware/` 目录。

## 1. 环境准备

推荐使用 Ubuntu LTS 或其他主流 Linux 发行版。OpenWrt 编译对磁盘空间、内存和文件系统大小写敏感性有要求，建议预留充足磁盘空间并在原生 Linux 文件系统中编译。

## 2. 安装编译依赖

```bash
sudo apt -y update
sudo apt -y full-upgrade
sudo apt install -y dos2unix libfuse-dev
sudo bash -c 'bash <(curl -sL https://build-scripts.immortalwrt.org/init_build_environment.sh)'
```

容器构建还需要已安装并可正常运行的 Docker。

## 3. 获取源码

```bash
git clone https://github.com/qhjkofbobosh/wrt_release.git
cd wrt_release
```

本仓库远程为 `git@github.com:qhjkofbobosh/wrt_release.git`（`origin`），上游基线为 `https://github.com/ZqinKing/wrt_release.git`（`upstream`）。推送代码后可直接使用仓库自带的 GitHub Actions 云编译，无需本地 Linux 环境。

## 4. 编译用法

### 交互式选择

直接运行脚本会列出当前 `wrt_core/compilecfg/*.ini` 与 `wrt_core/deconfig/*.config` 同时存在的设备配置，并提示选择构建模式：

```bash
./build.sh
```

### 直接指定设备

```bash
./build.sh <设备配置名> [debug|container|container_debug|config_preview]
```

构建模式说明：

| 模式 | 命令示例 | 说明 |
| --- | --- | --- |
| 默认 | `./build.sh redmi_ax6_immwrt` | 拉取源码、应用配置、下载依赖并完整编译固件。 |
| `debug` | `./build.sh redmi_ax6_immwrt debug` | 执行到 `make defconfig` 后停止，用于检查配置，不产出固件。 |
| `container` | `./build.sh redmi_ax6_immwrt container` | 使用 Docker 容器执行完整构建，减少本机环境差异。 |
| `container_debug` | `./build.sh redmi_ax6_immwrt container_debug` | 在 Docker 容器中执行 debug 流程并进入交互 shell。 |
| `config_preview` | `./build.sh redmi_ax6_immwrt config_preview` | 只预览配置片段组合，不拉取源码、不写构建目录。 |

可通过环境变量临时追加或移除配置片段：

```bash
ADD_CONFIG_FRAGMENTS=nss ./build.sh redmi_ax6_immwrt config_preview
REMOVE_CONFIG_FRAGMENTS=proxy ./build.sh redmi_ax6_immwrt config_preview
```

GitHub Actions 的手动构建也提供 `add_fragments` 与 `remove_fragments` 输入项，语义与上述环境变量一致。

### GitHub Actions 云编译

- **Build WRT**（`workflow_dispatch`）：选择 `redmi_ax6_immwrt` 或 `redmi_ax6_libwrt`，可选 `add_fragments` / `remove_fragments`；完成后在 Actions 对应运行记录的 Artifact 中下载 `<BUILD_DATE>_<model>`（仅包含 `firmware/*.*`，如 `factory.ubi`、`sysupgrade.bin`、`.manifest`）。单次构建约数十分钟，缓存 `.ccache` 与 `staging_dir`。
- **Release WRT**（`workflow_dispatch`）：同样构建，并额外打包 `kmods_<model>_<kernel>_<date>.tar.gz`、生成 Release 说明并发布 GitHub Release。
- **Cleanup Cache**：构建成功后清理被替代的旧 Actions cache，需要仓库具备删除 cache 的权限。

编译完成后，脚本会从 `<BUILD_DIR>/bin/targets/` 收集固件文件到仓库根目录的 `firmware/`。每次完整构建前会清理旧的目标固件文件，`firmware/Packages.manifest` 会被移除。

## 5. 支持设备

本仓库已裁剪为仅保留 Redmi AX6：

| 厂商 / 平台 | 设备 | 配置名 | 默认片段 |
| --- | --- | --- | --- |
| 红米 | AX6（VIKINGYFY ImmortalWrt，PPE+NSS） | `redmi_ax6_immwrt` | `nssppe,proxy` |
| 红米 | AX6（LiBwrt，纯 NSS） | `redmi_ax6_libwrt` | `nss,proxy` |

两个配置均显式禁用 USB 内核驱动（`kmod-usb-core`、`kmod-usb-dwc3`、`kmod-usb-dwc3-qcom`、`kmod-usb-xhci-hcd`、`kmod-usb2`、`kmod-usb3`、`kmod-usb-storage`）。

示例：

```bash
./build.sh redmi_ax6_immwrt
./build.sh redmi_ax6_libwrt
./build.sh redmi_ax6_libwrt container
```

### 首次开机默认值

- 管理地址 `http://192.168.1.1`，root 默认口令 `password`（`uci-defaults/990_root_password` 首启写入，只在 root 仍为空口令/被锁定时生效，sysupgrade 不会覆盖你改过的口令）。第一次登录请立刻改掉：命令行 `passwd`，或「系统 → 管理权」。SSH 的 22 端口只监听 `lan`，dropbear 用系统密码认证。
- Wi-Fi：5G `Redmi_AX6_5G`（信道 149 / HE80 / 22 dBm）、2.4G `Redmi_AX6`（信道 1 / HE20 / 21 dBm），密码均为 `12345678`；首次开机即已加密（`20-wifi-defaults` 兜底，不会出现“先开放、重启后才加密”）。
- ttyd 网页终端默认关闭；需要时在「系统 → 终端 → 配置」里设好用户名与密码，或 `uci set ttyd.@ttyd[0].enable=1 && uci commit ttyd && /etc/init.d/ttyd start`。

## 6. 配置来源

每个设备由两类文件共同定义：

- `wrt_core/compilecfg/<设备配置名>.ini`：定义源码仓库、分支、构建目录、默认配置片段、可选提交哈希和容器 SDK 镜像。
- `wrt_core/deconfig/<设备配置名>.config`：定义 OpenWrt 目标平台、设备和软件包配置（含 USB 驱动关闭项）。

`redmi_ax6_immwrt` 使用 `VIKINGYFY/immortalwrt` 的 `owrt` 分支，`redmi_ax6_libwrt` 使用 `LiBwrt/openwrt-6.x` 的 `25.12-nss` 分支。`BUILD_TARGET_SDK` 未配置时，容器构建默认使用 `immortalwrt/sdk:openwrt-25.12`。

构建时会按顺序组合配置：

1. `wrt_core/deconfig/common/compile_base.config`（始终生效，不可作为 fragment 名传入或移除）
2. 设备专用 `.config`（可按需用 `=n` 覆盖 `compile_base.config` 中的单项配置）
3. `wrt_core/deconfig/common/<name>.config` 中的有效配置片段

当前保留的片段：

- `proxy`（所有设备默认，启用 PassWall）
- `nssppe`（`redmi_ax6_immwrt` 默认，有线 PPE + 无线 NSS）
- `nss`（`redmi_ax6_libwrt` 默认，纯 NSS 驱动与内存 profile）

`ADD_CONFIG_FRAGMENTS` 会在默认片段后追加，`REMOVE_CONFIG_FRAGMENTS` 会从最终片段中移除对应配置片段。移除只表示“不追加这个 fragment”，不会反向修改设备 `.config` 或 `compile_base.config` 中已经写明的配置。

## 7. 三方插件

当前仅保留 PassWall 及其调用的代理/分流依赖，外加 NetWiz（保留手动配置向导，已禁用自动探测和后台轮询）、usteer-plus、Vantage 主题等基础组件。已删除 AdGuardHome LuCI、MosDNS / geo2txt、SmartDNS（含优化补丁）、EasyTier、Lucky（含离线归档）、vlmcsd / luci-app-vlmcsd 与 OpenAppFilter。

第三方源码通过 `wrt_core/modules/custom_feed.sh` 稀疏同步：

| 来源 | 同步内容 |
| --- | --- |
| `kenzok8/small-package` | `xray-core`、`xray-plugin`、`dns2tcp`、`dns2socks`、`haproxy`、`hysteria`、`naiveproxy`、`shadowsocks-rust`、`sing-box`、`v2ray-core`、`v2ray-geodata`、`geoview`、`v2ray-plugin`、`tuic-client`、`chinadns-ng`、`ipt2socks`、`trojan-plus`、`simple-obfs`、`shadowsocksr-libev`、`v2dat` |
| `Openwrt-Passwall/openwrt-passwall-packages` | `tcping` |
| `Openwrt-Passwall/openwrt-passwall` | `luci-app-passwall` |
| `huchd0/luci-app-netwiz` | `luci-app-netwiz` |
| `ZqinKing/luci-app-usteer-plus` | 单包同步 |

相关增删和同步逻辑位于 `wrt_core/update.sh` 编排的 `wrt_core/modules/` 静态阶段。配置片段只选择 Kconfig，不负责 clone 仓库、修改 feeds 或安装 feeds。

## 8. 项目结构说明

- `build.sh`：主编译入口，负责设备选择、模式选择、配置组合、容器构建和固件收集。
- `firmware/`：完整构建后的固件输出目录，由脚本自动创建和刷新。
- `wrt_core/build_container.sh`：容器内构建入口。
- `wrt_core/update.sh`：源码更新、feeds 调整、软件包同步和补丁应用主流程。
- `wrt_core/ci/`：GitHub Actions 环境初始化与预克隆入口。
- `wrt_core/compilecfg/`：设备构建元信息 `.ini`。
- `wrt_core/deconfig/`：设备配置；`common/` 统一保存共享基础配置（`compile_base.config`）及可组合配置片段（`nss`、`nssppe`、`proxy`）。
- `wrt_core/modules/`：按源码同步、目标平台、feed 包、LuCI、服务和 Netfilter 分类的函数模块；`lib/` 提供共享辅助函数。`update.sh` 保持显式阶段顺序，配置钩子分别在 `make defconfig` 前后执行。
- `wrt_core/patches/`：应用到上游源码的补丁文件。
- `wrt_core/files/`：运行时文件，分为 `uci-defaults/`、`init.d/`、`hotplug.d/iface/`、`hotplug.d/ieee80211/`、`ecm/`、`netwiz/`、`sbin/`、`pbr/` 和 `misc/`。
- `scripts/`：OrbStack 容器构建与本地资源缓存脚本（`orbstack_build.sh`、`fetch_local_cache.sh`、`local_cache_bin/`）。
- `.github/workflows/`：Build WRT、Release WRT 与 Cleanup Cache 云编译工作流；`tests/`：离线测试与上游不可变 fixtures。`wrt_core/assets/` 离线归档目录已随 Lucky 删除，不再存在。

`redmi_ax6_immwrt` 使用 `imm-nss/`，`redmi_ax6_libwrt` 使用 `libwrt/`。已有旧构建目录不会自动迁移或删除；启用新目录后会重新准备源码。

## 9. 已移除组件与兼容性说明

- **vlmcsd / luci-app-vlmcsd**：KMS 激活模拟器，已从 `compile_base.config` 关闭并从 feed 中移除。
- **OpenAppFilter（OAF）**：官方 FAQ 明确说明 OAF 无法与软硬件加速模块兼容，高通 AX 系列需要禁用/延迟 ECM 才能正常过滤，且与 PassWall 等科学插件存在冲突。本固件默认启用 NSS/ECM 加速，因此已彻底移除 OAF 源、测试与配置默认项。
- **SmartDNS**：PassWall 的 `INCLUDE_SmartDNS` 在 aarch64 默认开启，现已显式关闭（`=n`）并移除 feed 包；默认 DNS 分流继续使用 `chinadns-ng`。
- **`default-settings-chn`**：固件使用 opkg（`CONFIG_USE_APK=n`），构建时用仅保留时区/NTP 的脚本替换上游 `99-default-settings-chinese`，不再写入 `apk_mirror` 或修改不存在的 `/etc/apk`。
- **Wi-Fi 默认国家码**：`992_set-wifi-uci.sh` 仅在国家码未设置时写入默认 `US`，后期可通过 LuCI 或 `uci set wireless.radio0.country='CN'` 等方式修改并持久化。
- **首启 Wi-Fi 开放热点（竞态修复）**：`wifi-scripts` 的 `10-wifi-detect` 在 `kmodloader` 阶段（ath11k 刚注册 phy）就执行 `/sbin/wifi config`，早于 `uci_apply_defaults` 运行 `992_set-wifi-uci.sh`，因此首启按 `mac80211.uc` 模板生成 `ssid=LibWrt` + `encryption=none` 的开放热点，第二次重启才变加密。新增 qualcommax 热插拔脚本 `/etc/hotplug.d/ieee80211/20-wifi-defaults`（编号排在 `10-wifi-detect` 之后），仅当 section 仍是模板指纹（`ssid=LibWrt` 且 `encryption` 为空/`none`）时调用 `/usr/libexec/992_set-wifi-uci.sh --hotplug` 套用本机默认值并 `wifi reload`；用户自定义 SSID 或加密方式不覆盖，没有待处理 radio 时直接退出（幂等）。非 VIKINGYFY 分支的 `992` 同时安装到 `/usr/libexec`（755），`/etc/uci-defaults` 那份保留，首启与二次开机行为一致。
- **NSS 驱动日志**：`qca-nss-drv` 的 `/etc/config/nss` 默认 `enable_log=1`，启动阶段会把 IRQ 绑核等信息刷到 syslog。构建期由 `service_fixes.sh:quiet_nss_logging` 改成 `0`（只影响日志，不影响加速），`files/etc/config/nss` 与 `files/nss.config` 两种上游布局都能命中。
- **dropbear 只监听 lan**：上游默认 `DirectInterface='lan'`，早先的 `991` 会删掉该选项，导致 dropbear 绑到 `0.0.0.0:22`。虽然 fw4 的 `wan` 区 `input` 默认 `REJECT`，但只要多一条端口转发或放行规则，root shell 就会暴露到外网。现在 `991` 把它显式写回 `lan`；确需从其它接口登录时按注释里的命令手动解除。
- **ttyd 默认关闭**：上游 `ttyd` 以空口令监听 `@lan` 的 7681 端口，等价于局域网内任意人可拿到 root shell。新增 `uci-defaults/993_disable_ttyd`，首启把 `ttyd.@ttyd[0].enable` 置 0（`interface`/`port`/`command` 等其他参数一律不动）；需要时在 LuCI 的「系统 → 终端」设好用户名密码后再启用。
- **WAN 重拨后加速表残留（两级处理）**：qualcommax 热插拔脚本 `/etc/hotplug.d/iface/30-ecm-flush` 在 `wan*` / `pppoe*` 接口 `ifup` 时，**总是**写 `ecm_db/defunct_all` 让 ECM 硬件加速缓存失效——它只丢加速缓存、不动 conntrack，已建立的内网互访长连接、VPN 隧道和下载不会被打断；**只有**该接口的 IPv4 地址真的变化（旧 SNAT 映射已黑洞）时才清空 `/proc/net/nf_conntrack`。同 IP 重拨是最常见的情况，此时一条连接都不会断。首次启动因无历史地址记录也不清表。
- **ECM 1000pps 限速规则（fw4 include 修复）**：上游 `qca-nss-ecm` 使用 `type=script` include 在 fw4 加载整份 ruleset 之后直接 `nft add chain/rule`；追加的 `jump ecm_rate_limit` 落在 `forward_wan` 末尾 zone verdict `jump` 之后，永远不可达，重载时规则也会被 `flush table` 清掉。现由 `fix_qca_nss_ecm_fw4_include` 在构建期改为 `type=nftables`：`/etc/nftables.d/99-qca-nss-ecm.nft` 在 `table inet fw4` 内定义 `ecm_rate_limit` 链，`/etc/firewall.d/qca-nss-ecm.nft` 通过 `position=chain-append`、`chain=forward_wan` 注入 `ct state new ... jump ecm_rate_limit`，由 fw4 随 ruleset 一起渲染和重载（仅 LiBwrt 的 `nss_packages` 含该包；fw3 仍保留旧脚本 include）。
- **conntrack 应用可靠性与上限**：`991_custom_settings` 写入 `nf_conntrack_max=65536`、`tcp_timeout_established=43200`、`hashsize=16384`；`S99custom_task` 在 `nf_conntrack` 加载后显式 `modprobe`、逐项 `sysctl -w` 并校验最终值，失败会写系统日志，避免 `S11sysctl` 的 `sysctl -e -p` 静默跳过。上限按 AX6 的 512 MB 内存收敛（每条约 300~400 B，65536 条约 20~25 MB），262144 在最坏情况下要 80~100 MB，重负载时容易 OOM 或把 zram 压爆；家用场景通常只有几千条，6 万条已远高于需求。
- **PassWall include 残留与内存不足**：`passwall-include-guard.patch` 使 fw4 重载时生成的 `/var/etc/passwall.include` 先检查 PassWall 配置启用状态和代理核心进程存活；不满足时删除 `inet passwall` 表而不是用旧快照恢复失效端口。另在 `compile_base.config` 启用 `zram-swap`、`kmod-zram`、LZO 内核后端及 BusyBox swap 命令，为 512 MB 内存的 AX6 提供压缩内存交换，降低 xray-core 被 OOM 杀掉的概率。
- **去掉 wireguard_watchdog 定时任务**：上游 `custom_task` 会在每次启动时往 `/etc/crontabs/root` 追加 `*/15 * * * * /usr/bin/wireguard_watchdog`。该脚本只在存在 WireGuard 接口时才有事可做，本机没配 WireGuard 就是每 15 分钟空跑一次（还带一次 ubus 查询）。现在 `set_custom_task` 只做两件事：删掉这一行的历史残留、保持 `cronloglevel='9'` 减少 crond 日志；完全不再注册它。需要 WireGuard 保活时手动加一条即可。
- **品牌信息修正**：上游 `os-release` / `device_info` 里是 `OPENWRT_DEVICE_MANUFACTURER="LibWrt"`、`PRODUCT="Generic"`、`REVISION="v0"`，`HOME_URL` 等指向 immortalwrt.org，登录 banner 的内核代号是 `Dave's Guitar`。新增 `uci-defaults/994_branding` 在首启按 key 改写这几份文件（厂商 `Redmi`、型号 `Redmi AX6`、修订 `v1`、链接指向本仓库），banner 只替换第一条分隔线后的信息行、ASCII 图形保持原样；键名不存在时追加，找不到 banner 分隔线结构就原样保留，可重复执行。
- **NetWiz 防伪装不再重载防火墙（此前漏装）**：`99-netwiz-guard` 在检测到设备换 MAC 时，上游会 `iptables -I FORWARD` + `nft insert` 再 `/etc/init.d/firewall reload`——每次命中都全量重载防火墙，局域网短时丢包/卡顿。本仓库版本改成只往 `inet fw4 forward` 插一条 `ether saddr ... drop`（秒级、不动整份 ruleset），uci 规则照常 commit 供下次重载接管，并有 mkdir 锁合批与 64 条上限。**此前 `install_netwiz_safety` 只装了监控与恢复两个文件，漏装了这个脚本，镜像里跑的一直是上游的 reload 版本**；现在构建时会一并覆盖。
- **NetWiz 自动探测移除**：构建时删除 `netwiz-autodetect.sh`，将 `netwiz-monitor-loop.sh` 改为空闲 30 秒休眠且不再轮询 WAN carrier，`netwiz-recovery` 只清理遗留 `network.netwiz_wan_bak` 而不覆盖当前配置；保留 LuCI 中的手动配置向导与回滚检查。
