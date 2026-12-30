# 稳定性缺陷修复与 ARM64 虚拟机镜像构建进度（暂停备忘）

> 记录时间：2026-12-29（更新：2026-12-30，补充第二轮加固、qca-nss-ecm fw4 include 修复与首启 Wi-Fi/ttyd 修复）
> 当前状态：代码修复已整理并推送至 `origin/main`（在上游 `c9596d2` 之上三个提交：`80b6535` 第二轮加固、`db23f77` 首启 Wi-Fi 竞态与 ttyd、随后的文档提交），离线测试在 Linux 容器全部通过；ARM64 VMDK/原生 HDD 镜像已产出并在 Parallels Desktop 27.1.0 实机启动验证（LuCI/SSH 可达），存放于 `firmware/arm64_vm/`，但早于 2026-12-30 的稳定性修复。
> 关联任务：任务 #10（排查数日后失网）、#11（离线测试）、#12（构建 ARM64 虚拟机镜像）、#16–#20（稳定性加固，均已完成）。

---

## 1. 用户目标

1. 排查“用本仓库源码构建的固件运行几天后，路由后面的设备没有外网”的代码 bug，并自行测试。
2. 如无阻塞问题，构建一个 ARM64 镜像，供 Parallels Desktop（PD）虚拟机测试长期稳定性。

---

## 2. 已定位的稳定性缺陷与修复（已整理进当前 main 提交；后续加固见第 6、7 节）

### 2.1 根因：conntrack 首启配置被跳过 + 上限过低 + 超时过长

`wrt_core/files/uci-defaults/991_custom_settings` 原实现：

```sh
current_value=$(sysctl -n net.netfilter.nf_conntrack_max)
if [ "$current_value" -lt 65535 ]; then
    sed -i '/nf_conntrack_max/d' /etc/sysctl.conf
    echo "net.netfilter.nf_conntrack_max = 65535" >>/etc/sysctl.conf
    sysctl -p
fi
```

问题链：

1. OpenWrt `uci-defaults` 在首次开机早期执行，`nf_conntrack` 内核表可能尚未就绪，`sysctl -n net.netfilter.nf_conntrack_max` 返回失败，`current_value` 为空，`[ "" -lt 65535 ]` 报错并**整段跳过**，导致 `/etc/sysctl.conf` 完全没有 conntrack 配置。
2. 即使写入成功，上限仅 `65535`；Linux 默认 `nf_conntrack_tcp_timeout_established=432000`（5 天），配合 P2P/长连接，数天后连接跟踪表被占满，内核打印 `nf_conntrack: table full, dropping packet`，LAN 侧设备无法新建外网连接（表现为“路由后面的设备没有外网”，而 LAN 与 LuCI 仍可访问）。
3. 未调整 `nf_conntrack_buckets`（hash 表大小），大上限下哈希链过长。

修复（`991_custom_settings` 已重写）：

- 无条件幂等清理并写入 `/etc/sysctl.conf`：`nf_conntrack_max=131072`、`tcp_timeout_established=86400`、`close_wait=60`、`fin_wait=120`、`time_wait=120`、`udp_timeout=30`、`udp_timeout_stream=180`、`icmp_timeout=30`；不再依赖 `sysctl -n` 返回值。
- 写入 `/etc/modprobe.d/nf_conntrack.conf`：`options nf_conntrack hashsize=32768`（内核内置时无害，模块编译时生效）。
- `/proc/sys/net/netfilter` 已存在时执行 `sysctl -p` 立即生效；首次启动由后续 sysctl 阶段应用。
- 保留解除 `dropbear.main.DirectInterface` 限制的逻辑。
- 注：第二轮加固（§6）已将上限调整为 `nf_conntrack_max=262144`、`tcp_timeout_established=43200`、`hashsize=65536`，并改由 `S99custom_task:enforce_conntrack_settings` 显式加载模块、应用并校验最终值。

### 2.2 次要问题：每日强制 drop_caches

`wrt_core/modules/target_fixes.sh` 的 `set_custom_task()` 原会写入 cron：

```sh
15 3 * * * sync && echo 3 > /proc/sys/vm/drop_caches
```

`drop_caches` **不会回收 nf_conntrack 表项**，反而清页缓存、`sync` 阻塞，长期运行带来抖动。已删除注入行，保留 `sed -i '/drop_caches/d' /etc/crontabs/root` 清理旧固件遗留项及 WireGuard watchdog 逻辑。

### 2.3 同步改动

- 新增 `tests/conntrack_defaults.sh`：隔离 `/etc` 验证首启 `sysctl -n` 失败时仍写入全部参数、重复执行字节一致、`hashsize` 与 dropbear 清理、`custom_task` 不再注入 `drop_caches`。
- 更新 `DEVELOPER_GUIDE.md`、`PROJECT_ANALYSIS.md` 中 conntrack 上限描述。

---

## 3. 测试状态

在 macOS（Bash 3.2 / BSD 工具）执行结果：

- 全仓 `bash -n` + `sh -n wrt_core/files/uci-defaults/991_custom_settings`：通过。
- 通过：`ci_preclone.sh`、`conntrack_defaults.sh`（新增）、`feed_sync.sh`、`netwiz.sh`、`pbr_sync.sh`、`repo_safety.sh`、`wifi_defaults.sh`。（`oaf.sh` 已随 OAF 移除而删除）
- 因 macOS/GNU 差异失败（已知，需在 Ubuntu 24.04 或容器复验）：`build_config.sh`（`local -n`）、`runtime_files.sh`（`stat -c`）、`rust_host_prebuilt.sh`（`chmod --reference`）、`tempinfo.sh`（BSD `echo -n`）。
- `feed_index.sh` 需传入上游源码树，未运行。

尚未在真实路由器/虚拟机上做数天稳定性实测——这是构建 ARM64 镜像的目的。

---

## 4. ARM64 虚拟机镜像构建进度

### 4.1 环境约束与方案选择

- 本机：macOS arm64，磁盘仅剩约 11 GB、16 GB RAM，OrbStack Docker 为 `aarch64`、内存上限约 8 GB，**无法从源码全量编译 OpenWrt**（需 100 GB+ 磁盘）。
- 当前仓库仅配置 Redmi AX6（`qualcommax/ipq807x`，NAND/UBI），固件无法在 PD 虚拟机启动。
- 采用方案：ImmortalWrt **25.12.2 `armsr/armv8` 官方 ImageBuilder**（Linux-x86_64，40/49 MB），在 OrbStack 的 `--platform linux/amd64`（Rosetta）容器中运行，注入本仓库的 conntrack/cron 修复文件，产出 **EFI VMDK** 供 PD 直接导入。
- 内核 6.12.103、APK 包管理（25.12 起官方源只提供 `packages.adb`）；本 VM 镜像不含 OAF/NSS/PPE 内核模块（generic armsr 内核无这些驱动），定位为**稳定性复现/验证镜像**。

### 4.2 已完成步骤（产物均在 `/Users/thewire/CodeBuddy/arm64_vm/`）

1. 下载并校验 ImageBuilder：
   - `ib.tar.zst`：`immortalwrt-imagebuilder-25.12.2-armsr-armv8.Linux-x86_64.tar.zst`，SHA-256 `a8c1ffda15e7d79854ff4afd711da3e7224e84945c79f03d80fc6cf48727cb9c` 校验通过。
   - 已解压为 `immortalwrt-imagebuilder-25.12.2-armsr-armv8.Linux-x86_64/`（同时留下未压缩的 `ib.tar` 338 MB，若需省空间可删除）。
2. `make info` 在 alpine:3.21 amd64 容器中验证通过（Target `armsr/armv8`，Profile `generic`）。
3. `repositories` 已全部替换为高速镜像 `https://mirror.nju.edu.cn/immortalwrt/...`（7 个 `packages.adb` 均返回 200；官方 `downloads.immortalwrt.org` 仅约 25 KB/s，NJU 达 4–36 MB/s）。APK 索引已缓存到 `dl/APKINDEX.*`（ADB 格式）。
4. 已准备覆盖层 `files_arm64_vm/`：
   - `etc/uci-defaults/991_custom_settings`（来自本仓库）
   - `etc/sysctl.conf`（同 991 的 conntrack 参数，保证首启即刻生效）
   - `etc/modprobe.d/nf_conntrack.conf`（`hashsize=32768`）
   - `etc/init.d/custom_task`（由 `set_custom_task` 生成，无 `drop_caches`）
   - `etc/config/network`：`eth0` = `br-lan` / `192.168.1.1`，`eth1` = WAN DHCP/DHCPv6（PD 第一块网卡接 LAN，第二块桥接作 WAN）
5. 已中止被中断时仍在运行的临时构建容器 `11c801a7e157` 与后台 Debian 镜像拉取，现场已暂停。

### 4.3 构建命令与结果（已完成）

最终执行的构建命令：

```bash
docker run --rm --platform linux/amd64 \
  -v /Users/thewire/CodeBuddy/arm64_vm:/work \
  -w /work/immortalwrt-imagebuilder-25.12.2-armsr-armv8.Linux-x86_64 \
  docker.1ms.run/library/alpine:3.21 \
  sh -c 'apk add --no-cache make bash perl python3 coreutils findutils grep sed \
    xz bzip2 gzip tar zstd squashfs-tools e2fsprogs util-linux dosfstools rsync openssl \
    patch diffutils gawk unzip wget file qemu-img >/dev/null && \
    make image PROFILE=generic PACKAGES="conntrack tcpdump htop luci-app-pbr" \
    FILES=/work/files_arm64_vm'
```

> 构建前需执行 `touch staging_dir/host/.prereq-build` 跳过 APFS 大小写不敏感的前置检查；`qemu-img` 必须安装，否则生成 VMDK 阶段报 `WARNING: Install qemu-img to create VDI/VMDK images`。完整日志见 `/Users/thewire/CodeBuddy/arm64_vm/make-image.log`。

构建成功（rc=0），产物已复制到 `wrt_release/firmware/arm64_vm/`（gitignored）：

| 文件 | 大小 | 说明 |
|---|---|---|
| `immortalwrt-25.12.2-armsr-armv8-generic-squashfs-combined-efi.hdd` | 42–50 MB | **PD 原生虚拟硬盘（推荐）**，由 `prl_convert` 从上面的 VMDK 转换而来（`--allow-no-os --stand-alone-disk`），PD 27.1.0 实测可启动 |
| `immortalwrt-25.12.2-armsr-armv8-generic-squashfs-combined-efi.vmdk` | 37 MB | **推荐 PD 使用**，squashfs + ext4 overlay，标准路由器布局；SHA-256 `51b2512e...b78e36` 与 `sha256sums` 一致 |
| `immortalwrt-25.12.2-armsr-armv8-generic-ext4-combined-efi.vmdk.gz` | 21 MB | ext4 单分区备选；SHA-256 校验 OK |
| `immortalwrt-25.12.2-armsr-armv8-generic-squashfs-combined-efi.img.gz` | 20 MB | 原始 EFI 镜像压缩包；SHA-256 `f6e26106...de8c5e` 与 `sha256sums` 一致 |
| `immortalwrt-25.12.2-armsr-armv8-generic-squashfs-combined-efi.img` | 428 MB | 解压后的原始 EFI 镜像（PD 直接当磁盘导入的备选）；SHA-256 `f5c2c6b0...21d65d` |
| `immortalwrt-25.12.2-armsr-armv8-generic.manifest` | 7 KB | 包含 `conntrack 1.4.8`、`tcpdump 4.99.6`、`htop 3.5.3`、`luci-app-pbr 1.2.4-r4`、`kernel 6.12.103` 等 |
| `sha256sums` | 1.7 KB | 官方构建校验和（已核对 VMDK 与 img.gz） |

Rootfs 内已确认包含 overlay 文件：`/etc/uci-defaults/991_custom_settings`、`/etc/sysctl.conf`（131072 + 超时参数）、`/etc/modprobe.d/nf_conntrack.conf`、`/etc/init.d/custom_task`、`/etc/config/network`（`eth0` LAN / `eth1` WAN）。

镜像构建过程中损坏/未完成的尝试：无最终产物缺失；`make-image.log` 保存在 `/Users/thewire/CodeBuddy/arm64_vm/make-image.log`。

> 2026-12-29 22:50 针对 PD 无法启动的问题重新打包过镜像（仍是同一套内核/rootfs，仅改引导与网络）：见 4.5。

### 4.4 PD 虚拟机导入建议

> 重要：Apple Silicon 上的 PD 不能直接把 `.img` 当作“安装镜像/ISO”挂到 CD/DVD，也不能直接把 VMDK 作为 Linux 盘使用。应通过 `prl_convert` 转成 Parallels 原生 `.hdd`，再作为**硬盘**挂载。2026-12-29 已转换好：`firmware/arm64_vm/immortalwrt-25.12.2-armsr-armv8-generic-squashfs-combined-efi.hdd`（目录包，里面同名 `.hdd` 为可选中的标记文件）。

- 新建 ARM64 “其他 Linux” 虚拟机（EFI 64 位，Secure Boot 关闭），2 vCPU / ≥ 1 GB RAM。
- 硬盘：删除/替换自带的空硬盘，配置 → 硬件 → **硬盘 → 来源选择 `.hdd`**（文件选择器进入上面 `.hdd` 包后选中同名 `.hdd` 文件，或 Cmd+Shift+G 直接粘贴完整路径）。若保留空硬盘，启动顺序里务必把目标盘放第一位。
- 也可以直接用本次已创建并实测通过的 VM：`/Users/thewire/CodeBuddy/arm64_vm/pd_vm/ImmortalWrt ARM64.pvm`（PD 列表中的 **ImmortalWrt ARM64**），2 vCPU / 2 GB，net0 仅主机、net1 桥接 en0，已挂上述 `.hdd`。
- 不要把我们提供的 `.img` 挂到 CD/DVD：该文件是带 GPT/ESP 分区表的整盘镜像而不是 ISO9660，固件会报 “找不到操作系统”。
- 网卡 1：建议选**仅主机网络**（PD 默认 `10.37.129.0/24`，宿主机 `10.37.129.2`），对应 `eth0` LAN。LAN 配置了 `192.168.1.1/24`、`10.211.55.200/24`（PD 旧版共享网段）、`10.37.129.200/24`（仅主机），宿主机直接访问 `http://10.37.129.200` 或 `ssh root@10.37.129.200`。注意 PD 共享网络的网段会随版本/环境变化（本机实测为 `192.168.10.0/24`），用“共享网络”时镜像里的固定 IP 可能不在该网段，因此优先用仅主机或桥接。
- 网卡 2：**桥接**（如 en0），对应 `eth1` WAN，DHCP/DHCPv6 从上游路由获取地址。
- 启动顺序：只保留目标硬盘（可保留 CD/DVD 但不要连接 `.img`）。
- 首启观察：GRUB 停顿 5 秒显示 `ImmortalWrt` 菜单 → 内核日志打印到 PD 屏幕（`console=tty0`）→ 约 20 秒出现 `br-lan: ... forwarding`。
- 首启后验证：
  ```sh
  sysctl net.netfilter.nf_conntrack_max
  cat /etc/modprobe.d/nf_conntrack.conf
  conntrack -C
  crontab -l | grep drop_caches   # 应为空
  ```
- 稳定性判据：持续跑数天，定期记录 `conntrack -C`、WAN 口 `ping`、LAN 客户端外网连通性，确认不再出现数日后断网。

### 4.5 排查记录：PD 中“卡 BIOS / 无启动项”

**实际原因（2026-12-29 23:18 用户创建的 `~/Parallels/其他 Linux.pvm` 已证实）**：

- 用户的整盘镜像 `.img` 被 PD 当作光盘 ISO 连接到了 **CD/DVD**：`config.pvs` 中 `<CdRom><SystemName>...squashfs-combined-efi.img</SystemName>`，`parallels.log` 记录 `[DVDROM] Connecting device "...combined-efi.img"`。
- 同时虚拟机里唯一的硬盘是 PD 向导新建的空盘 `其他 Linux-0.hdd`（`Disk_size=134217728`、`Bootable=0`），`parallels.log` 反复报 `PRL_WNG_NO_OPERATION_SYSTEM_INSTALLED_EX`，所以 EFI 找不到任何可启动系统。
- 结论：镜像本身可启动；是“挂载方式/磁盘类型”错了（分区磁盘镜像不能放光驱）。

**修复**：用 Parallels 自带转换器生成原生 HDD（需在用户终端执行，Agent 沙箱内包装脚本无法访问 PD 服务）：

```sh
/usr/local/bin/prl_convert \
  /Users/thewire/CodeBuddy/wrt_release/firmware/arm64_vm/immortalwrt-25.12.2-armsr-armv8-generic-squashfs-combined-efi.vmdk \
  --dst=/Users/thewire/CodeBuddy/wrt_release/firmware/arm64_vm/immortalwrt-25.12.2-armsr-armv8-generic-squashfs-combined-efi.hdd \
  --allow-no-os --stand-alone-disk
```

> `--dst` 必须写成目标目录下不存在的 `.hdd` 包路径（写目录会报 “Destination virtual disk already exists”）；`prl_convert` 只接受第三方格式（VMDK 可以，原始 `.img` 会被拒绝 “neither ... third-party virtual disk”）。

**Parallels Desktop 27.1.0 实测结果**：
- 新建 “ImmortalWrt ARM64” VM（`prlctl create ... --distribution other --dst /Users/thewire/CodeBuddy/arm64_vm/pd_vm --no-hdd`，`--device-add hdd --image <...>.hdd`，`--device-set net0 --type host`，`--device-add net --type bridged --iface en0`）。
- 启动日志：`Using EFIA64` → `Virtual machine is ready to boot!` → `[NET0][VIRTIO] AckFeatures` → `OnExitBootServices()`，不再出现 `NO_OPERATION_SYSTEM_INSTALLED`。
- 截屏（`arm64_vm/pd_vm/screen2.png`）可见内核日志与 `br-lan: port 1(eth0) entered forwarding state`。
- 宿主机实测：`ping 10.37.129.200` 0% 丢包；`curl http://10.37.129.200/` 返回 `HTTP/1.1 200 OK`；TCP 22 端口可连接。

**其它通用排查（若换机器仍出现黑屏/卡固件）**：
1. PD 26/27 的“启用嵌套虚拟化”会导致 ARM64 Linux 卡在固件/EFI stub 后（官方论坛 2026-09），关闭后重启；PD 27.0.0 另有固件挂起缺陷，升级 27.0.2+/27.1.0。
2. 旧镜像 `GRUB_TIMEOUT=0`、无 `console=tty0` 导致屏幕全程黑屏，已在本轮修复（5 秒菜单 + tty0 控制台）；去掉 `serial` 避免 `serial port 'com0' isn't found` 报错。
3. 进 EFI Shell / 无启动项：检查启动顺序只剩目标盘，且磁盘是 `.hdd` 而非 CD/DVD 中的 `.img`。
4. 查看 `~/Parallels/<VM>.pvm/parallels.log` 关键词：`Virtual machine is ready to boot!`、`OnExitBootServices()`、`PRL_WNG_NO_OPERATION_SYSTEM_INSTALLED_EX`、`[DVDROM] Connecting`。

**离线验证结果（2026-12-29）**：在 arm64 Alpine 容器内用 `qemu-system-aarch64 -M virt -cpu max -m 2048 -nographic` + Debian AAVMF（edk2 2025.02）UEFI 固件启动最终 `boot-final.img`：固件识别磁盘 → GRUB 正常显示 5 秒菜单并加载 `/efi/openwrt/vmlinux` → 内核 6.12.103 启动 → `procd: - init -` 完成 → `br-lan` 桥接 `eth0`（virtio-net）进入 forwarding，全程无 GRUB 报错。完整日志在 `/Users/thewire/CodeBuddy/arm64_vm/qemu-final.log`。

---

## 5. 待办清单

- [x] 按 4.3 命令构建 ARM64 VMDK 并校验产物（已完成，产物在 `wrt_release/firmware/arm64_vm/`）。
- [x] 修复 PD 引导可见性/串口报错/网段可达性并重新打包（2026-12-29 22:50）；QEMU UEFI 离线启动验证通过。
- [x] 定位“卡 BIOS 无启动项”根因（镜像被挂为 CD/DVD + 空硬盘），转换为原生 `.hdd` 并在 PD 27.1.0 实机验证启动、LuCI 与 SSH 可达。
- [x] 提交并推送源码修复至 `origin/main`（已含第二轮加固与 ECM include 修复；云编译 `Build WRT` 曾成功产出 `redmi_ax6_libwrt` 固件）。
- [x] 在 Linux 容器中复跑离线测试（13 项全部通过，见第 7 节与 `DEVELOPER_GUIDE.md` 第 7 节）。
- [ ] 在 PD 中做长期稳定性测试；如复现失网，抓取 `dmesg | grep conntrack`、`conntrack -C`、`logread`。
- [x] 第三轮修复并推送 `origin/main`（`db23f77`）：首启 Wi-Fi 竞态兜底 `hotplug.d/ieee80211/20-wifi-defaults` 与 `993_disable_ttyd`，配套测试与文档同步完成（见第 8 节）。
- [ ] 重新触发 `Build WRT`（`redmi_ax6_libwrt`，必要时 `redmi_ax6_immwrt`）验证当前 `origin/main` 的 `zram-swap`、PassWall include 保护、ECM fw4 nftables include、NetWiz 安全脚本，以及首启无线加密与 ttyd 默认关闭。
- [ ] 按需重新生成 `wrt_release-local-package.tar.gz`（当前归档为 2026-12-29，早于第二轮加固与 ECM 修复）。

---

## 6. 第二轮稳定性加固（2026-12-30）

针对 AX6 实机长期运行反馈的 4 类问题完成代码修复与离线测试：

1. **WAN 重拨后 ECM/conntrack 残留**：新增 `wrt_core/files/hotplug.d/iface/30-ecm-flush`，由 `install_ecm_flush_hotplug` 安装到 qualcommax base-files；`wan*` / `pppoe*` `ifup` 时写 `/sys/kernel/debug/ecm/ecm_db/defunct_all` 并执行 `echo f > /proc/net/nf_conntrack`，解决 BRAS 强制重拨后旧 PPPoE 会话加速流丢弃新连接的问题。
2. **conntrack 应用与上限**：`991_custom_settings` 更新为 `nf_conntrack_max=262144`、`tcp_timeout_established=43200`、`hashsize=65536`；`S99custom_task` 新增 `enforce_conntrack_settings`，在 `modprobe nf_conntrack` 之后显式 `sysctl -w` 并校验 `nf_conntrack_max`，失败写日志而不是像 `S11sysctl` 的 `sysctl -e -p` 静默跳过。
3. **PassWall include 残留与 OOM**：新增 `wrt_core/patches/passwall-include-guard.patch`，修改 `gen_include()` 生成的 `/var/etc/passwall.include`：先检查 PassWall 启用（global 或 ACL）且 `script_func` 中存在存活的代理核心 PID，否则删除 `inet passwall` 表并返回，不再用旧快照把 LAN DNS/80/443 劫持到失效端口；同时启用 `zram-swap`、`kmod-zram` 和 BusyBox swap 工具作为压缩交换。
4. **NetWiz 自动探测引擎**：`install_netwiz_safety` 删除 `netwiz-autodetect.sh`，以安全版脚本覆盖 `netwiz-monitor-loop.sh`（空闲 30 秒休眠、不再每 3 秒调用 ubus，移除 WAN 自动探测）与 `netwiz-recovery`（发现遗留 `network.netwiz_wan_bak` 只删除不覆盖当前配置）；`fix_netwiz_permissions` 改为固定 7 个执行文件权限。

新增/更新测试：`tests/ecm_flush.sh`、`tests/passwall.sh`、`tests/netwiz_safety.sh`、`tests/conntrack_defaults.sh`、`tests/runtime_files.sh`、`tests/build_config.sh`。已在 macOS（除依赖 GNU `stat` 的权限断言）和 Debian bookworm 容器全部通过。注意：`zram` 与 `passwall-include-guard.patch` 需重新云编译验证；ARM64 验证镜像尚未包含本轮改动。

---

## 7. qca-nss-ecm fw4 include 修复（2026-12-30）

**问题**：`/etc/firewall.d/qca-nss-ecm` 在 `/etc/uci-defaults/99-qca-nss-ecm` 中注册为 `type=script` 的 fw4 include；脚本在 fw4 加载完整 ruleset 之后才运行并 `nft add chain/rule` 修改 live 表。`forward_wan` 末尾已有 zone verdict `jump`，追加的 `ct state new ... jump ecm_rate_limit` 排在其后永远不可达；每次 `fw4 reload` 的 `flush table inet fw4` 也会清空动态规则，因此这条 1000pps 限速实际从未生效，并会留下 `File exists` / `No such file` 报错。

**修复**：`feed_fixes.sh:fix_qca_nss_ecm_fw4_include`（`update.sh` pre-install 阶段）改写 `feeds/nss_packages/qca-nss-ecm`（仅 LiBwrt 含该包；VIKINGYFY owrt 跳过）：

- `files/99-qca-nss-ecm.nft` → `/etc/nftables.d/99-qca-nss-ecm.nft`：在 `table inet fw4` 作用域声明 `chain ecm_rate_limit`（`limit rate 1000/second burst 1000 packets counter return` + `counter drop`），每次 fw4 加载随 ruleset 重建。
- `files/qca-nss-ecm.nft` → `/etc/firewall.d/qca-nss-ecm.nft`：仅含 `ct state new counter jump ecm_rate_limit comment "!fw4: ECM Rate Limit 1000/pps"`，作为 `type=nftables`、`position=chain-append`、`chain=forward_wan` include 注入，位于 zone verdict jump 之前。
- `files/qca-nss-ecm.defaults` 改写为：fw3 保留旧 `type=script` include；fw4 配置 `type=nftables` + `position=chain-append` + `chain=forward_wan`。
- Makefile 在 `qca-nss-ecm.firewall` 安装行后追加两个 nft 文件安装规则（含 `$(INSTALL_DIR) $(1)/etc/nftables.d`）。

**验证**：`tests/ecm_rate_limit.sh`（安装、幂等、缺包跳过、锚点漂移失败、默认脚本 fw4/fw3 分支）通过；并在 Debian bookworm `--privileged` 容器内用 nft 实测模拟 fw4 ruleset 首次加载与 reload，`forward_wan` 顺序为 fw4 规则 → ECM jump → zone verdict jump，无报错。需重新云编译 LiBwrt 固件验证实机 `/etc/config/firewall` 与 `/etc/nftables.d/99-qca-nss-ecm.nft`。

---

## 8. 首启 Wi-Fi 开放热点与 ttyd 默认关闭（2026-12-30 第三轮）

**问题 1：首启是一整套开放热点，第二次重启才加密。** 解包 21:04 版镜像确认：`lib/wifi/mac80211.uc`（124 行）生成的模板是 `ssid='LibWrt'`、`encryption='none'`、`key=''`；`/etc/init.d/boot` 第 64 行的 `/sbin/wifi config` 在 `kmodloader`（第 66 行）之前，ath11k 尚未注册 phy 所以是空跑；真正建 section 的是 kmodloader 期间 `10-wifi-detect` 触发的 `/sbin/wifi config`，此时 `uci_apply_defaults`（第 68 行）还没执行 `992_set-wifi-uci.sh`，于是首启就带着模板值起来。该源没有 VIKINGYFY 的 `mac80211.uc` 补丁，镜像内也没有 `/usr/libexec/992_set-wifi-uci.sh`，早期挂钩机制完全不生效。

**修复**：
- 新增 `wrt_core/files/hotplug.d/ieee80211/20-wifi-defaults`，由 `target_fixes.sh:install_wifi_early_defaults` 安装到 qualcommax base-files。文件名编号保证它在同一次 `hotplug-call ieee80211` 里排在 `10-wifi-detect` 之后：只对仍处于模板指纹（`ssid=LibWrt` 且 `encryption` 为空/`none`）的 `default_radioN` 调用 `/usr/libexec/992_set-wifi-uci.sh --hotplug radioN`，成功后再延迟 1 秒 `/sbin/wifi reload`，让 hostapd 用新密钥重启。
- `default_settings.sh` 在非 VIKINGYFY 分支额外把 `992` 装到 `/usr/libexec`（755），`/etc/uci-defaults/992` 保留；因此首启与二次开机最终落到同一套配置。
- 边界：用户自定义 SSID 或加密方式不覆盖（靠 `ssid=LibWrt` 指纹判定）；已是加密配置时零写入；非 `add` 事件、缺 `board.json`、helper 不可执行都静默跳过。

**问题 2：ttyd 免密监听 `@lan:7681`。** `/etc/config/ttyd` 只有 `interface '@lan'`、`port 7681`、`command '/bin/login'`，`S99ttyd` 自启，局域网内任何人打开即得 root shell。新增 `uci-defaults/993_disable_ttyd`，首启写 `ttyd.@ttyd[0].enable=0` 并提交，其他 ttyd 参数不动；需要时在 LuCI「系统 → 终端」设凭据后再启用。

**验证**：新增 `tests/wifi_early_defaults.sh`（模板指纹套用、幂等、用户自定义不被覆盖、非 `add` 事件忽略、缺 `board.json`/helper 安全退出、安装路径与 755 权限）与 `tests/ttyd_defaults.sh`（关闭、幂等、缺配置不报错），并同步 `tests/runtime_files.sh` 的安装断言与 `lib/common.sh` 白名单。在 Linux 容器内 `wifi_early_defaults`、`ttyd_defaults`、`wifi_defaults`、`runtime_files`、`ecm_flush`、`ecm_rate_limit`、`conntrack_defaults`、`netwiz`、`netwiz_safety`、`passwall`、`pbr_sync`、`tempinfo`、`build_config`、`repo_safety` 全部通过。

**待实机确认**：首启后直接连 SSID 应要求密码（`logread -e wifi-defaults` 有记录）、`uci get ttyd.@ttyd[0].enable` 为 0、7681 端口不再监听。

---

## 9. 内存与影响面收敛（2026-12-31 第四轮）

针对上一轮四个"改得太狠"的点做收敛，原则是**能不动全局就不动全局**：

1. **conntrack 上限从 262144 降到 65536、hashsize 从 65536 降到 16384**。AX6 只有 512 MB 内存，每条 conntrack 约 300~400 B，262144 最坏要 80~100 MB，叠加 xray 与 zram 后容易 OOM 或把 zram 压爆。65536 最坏约 20~25 MB，家用通常只用到几千条，P2P/下载机也够。`991_custom_settings`、`S99custom_task:enforce_conntrack_settings` 的写入值与校验值同步更新；`tcp_timeout_established` 仍为 43200。
2. **ECM flush 分级，不再无条件清 conntrack**。原实现每次 WAN `ifup` 都 `echo f > /proc/net/nf_conntrack`，同 IP 重拨也会掐断内网长连接、VPN 隧道与下载。现在：`defunct_all` 仍然每次都写（只失效硬件加速缓存，conntrack 状态原样保留，报文走一遍慢路径后重新加速）；只有当该接口 IPv4 地址真的变化（旧 SNAT 映射已成黑洞）时才清空 conntrack，地址记录在 `/var/run/ecm-flush/<iface>`，首次启动无历史记录也不清表。`tests/ecm_flush.sh` 重写覆盖同 IP、变 IP、首次上线、按接口独立记录、缺接口等场景。
3. **NSS 日志**。`/etc/config/nss` 的 `enable_log` 默认 1，`qca-nss-drv` 启动阶段会把 IRQ 绑核等信息刷进 syslog。新增 `service_fixes.sh:quiet_nss_logging`（pre-install 阶段调用），把上游 `files/etc/config/nss` 或 `files/nss.config` 里的 `enable_log` 改为 0，缺包（如 VIKINGYFY 源）时静默跳过；`tests/nss_logging.sh` 覆盖两种布局与幂等。注意该开关本身只影响启动期的少量日志，持续刷屏更可能来自 usteer（`debug_level 2`），单 AP 场景可按需 `uci set usteer.usteer.debug_level='0'`。
4. **dropbear 恢复只监听 lan**。`991` 原来直接 `uci delete dropbear.main.DirectInterface`，dropbear 会绑到 `0.0.0.0:22`；虽然 fw4 的 `wan` 区 `input` 默认 `REJECT`，但只要多一条端口转发/放行规则就会把 root shell 暴露到外网。现在改为显式写回 `'lan'`，并在脚本注释里保留"确实需要时手动解除"的命令；`tests/conntrack_defaults.sh` 的断言同步改成 `uci -q set ... DirectInterface=lan`。

验证：Linux 容器内 `conntrack_defaults`、`ecm_flush`、`nss_logging`、`runtime_files`、`wifi_defaults`、`wifi_early_defaults`、`ttyd_defaults`、`ecm_rate_limit`、`netwiz`、`netwiz_safety`、`passwall`、`pbr_sync`、`tempinfo`、`build_config`、`repo_safety`、`feed_sync` 共 16 项全部通过。待云编译确认：`/proc/sys/net/netfilter/nf_conntrack_max` 为 65536、`/etc/config/nss` 为 `enable_log '0'`、`ip -4 addr show br-lan` 时代 dropbear 只绑 `br-lan`、同 IP 重拨后 `conntrack -C` 计数不清零。

---

## 10. 默认值与品牌（2026-12-31 第五轮）

四件事都是"上游默认值不合适"，都尽量做在最小改动面上：

1. **不再注册 wireguard_watchdog**。上游 `custom_task` 每次启动都往 `/etc/crontabs/root` 追加 `*/15 * * * * /usr/bin/wireguard_watchdog`。该脚本只在存在 WireGuard 接口时才会动手，没配 WireGuard 时每 15 分钟纯空跑（还带一次 ubus 查询）。现在只保留 `sed -i '/wireguard_watchdog/d'` 清历史残留 + 保持 `cronloglevel='9'`，不再写这一行。`tests/wireguard_cron.sh` 用隔离的 `$ETC/crontabs/root` 验证"清理 + 不注册"。
2. **品牌字段**。`os-release` 是构建期产物：厂商 `LibWrt`、型号 `Generic`、修订 `v0`，`HOME_URL` 指向 immortalwrt.org；`device_info` 与 `openwrt_release` 同理；登录 banner 的信息行渲染出内核代号 `Dave's Guitar`。新增 `uci-defaults/994_branding`，首启按 key 改写（`Redmi` / `Redmi AX6` / `v1` / 本仓库链接），banner 只替换第一条分隔线后的那一行、ASCII 图形不动，找不到分隔线结构就原样保留。选运行期改写而不是 patch `include/version.mk`，是为了不绑上游变量名（上游改名也不会静默失效）。`tests/branding.sh` 覆盖四份文件 + 幂等 + 异常 banner 布局。
3. **NetWiz 防伪装不再重载防火墙**。这里先纠正一个事实：仓库里的 `99-netwiz-guard` 早就改成"只插一条 nft 规则"，但 `install_netwiz_safety` 只装了 monitor-loop 与 recovery 两个文件，**漏装了这个热插拔脚本**，所以镜像里跑的仍是上游版本（`iptables -I FORWARD` + `/etc/init.d/firewall reload`）。现在安装函数会一并覆盖它。对"LAN 内设备频繁换 MAC"的场景：判定命中后只 `nft insert rule inet fw4 forward ether saddr <mac> drop`，秒级生效、不动整份 ruleset；uci 规则照常 commit，下次防火墙重载时由 fw4 接管；mkdir 锁把同时到达的租约合批，黑名单上限 64 条，日志合并成一行。
4. **root 默认口令**。镜像 `/etc/shadow` 是 `root:::`（空口令）。新增 `uci-defaults/990_root_password`，只在 root 为空/被锁（`!`、`*`）时写入 `password` 的 `$6$` 哈希并 `chmod 600`；已设置过口令一律不动，sysupgrade 保留 `/etc/shadow` 时不会覆盖。SSH 仍只监听 `lan`（第 9 节），风险等于"局域网内弱口令"，登录后请立刻 `passwd`。

验证：容器内全部离线测试通过（新增 `branding.sh`、`root_password.sh`、`wireguard_cron.sh`，扩展 `netwiz_safety.sh` 与 `conntrack_defaults.sh`）。待实机确认：`/etc/os-release` 无 `immortalwrt`、`uci get system.@system[0].cronloglevel` 为 9、`crontab -l` 无 `wireguard_watchdog`、`/etc/hotplug.d/dhcp/99-netwiz-guard` 里没有 `firewall reload`、SSH 用 `password` 能登录且 `passwd` 改后重启仍生效。

