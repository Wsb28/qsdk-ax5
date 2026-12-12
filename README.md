# 红米 AX5（RA67）QSDK / OpenWrt 分阶段实施方案

**目标仓库**：`rmoyulong/qsdk-ax5`
**文档版本**：v0.2（据实测修订）
**日期**：2026-12-13
**适用机型**：红米 AX5 普通版（RA67，IPQ6000 / 256MB / 128MB NAND）

---

## 一、结论先行

1. **基线**选 `everything411/qsdk` 的 `ipq60xx` 分支：QSDK 12.2.5、内核 5.4.213、OpenWrt 19.07 根文件系统，与机器上现用固件同源，属于最小增量改造。
2. **无线**走开源 `ath11k`（QSDK 侧同样可用），固件取 `IPQ6018/hw1.0`；**256MB 内存不是死结**——现网 QSDK 12.1（Nwrt）固件双频无线开着仍余约 102MB（实测），但仍先出一个"无无线过渡件"作保底与排障基线。
3. **内核 6.x** 不做"把 QSDK 5.4 升级内核"（不可行），而是**换基**到 OpenWrt 主线 `qualcommax/ipq60xx`（6.6 / 6.12）。
4. **交付物只有两类文件**：`*factory.ubi`（不死 U-Boot 网页刷）与 `*sysupgrade.bin`（LuCI 内升级）；刷写环节由不死 U-Boot 界面承担，不列入本仓库职责。

---

## 二、目标与边界

### 2.1 目标

- **第一目标**：在 `rmoyulong/qsdk-ax5` 中自行编译出"无线可用"的 QSDK 5.4（内核 5.4）红米 AX5 OpenWrt 固件。
- **第二目标**：论证并试做内核 6.x 版本。

### 2.2 边界（本次不做）

- 不做 U-Boot 与 MIBIB 的制作、刷写（已由不死 U-Boot + 大分区解决）。
- 不做内存硬件改焊。
- 不改动 SBL1 / QSEE / RPM / CDT 等引导链分区。
- 不做闭源 qca-wifi 的授权或固件逆向（仅在必要时作为备选路线评估）。

---

## 三、硬件与现状盘点

### 3.1 硬件平台

| 项目 | 参数 |
| --- | --- |
| SoC | 高通 IPQ6000（4×Cortex-A53 @1.2GHz + 1.5GHz NPU）|
| 内存 | 256MB |
| 闪存 | 128MB SPI-NAND（ONFI）|
| 无线 | QCN5022（2.4G 2×2，574Mbps）+ QCN5052（5G 2×2，1201Mbps）|
| 交换 | QCA8075（1×WAN + 3×LAN 千兆）|
| 引导 | U-Boot 2016.01，双系统分区（`0:QSEE` / `0:QSEE_1`）|
| 变体 | 普通版 256MB / 京东云无线宝版（内存更大），两者固件不通用 |

### 3.2 现有分区与刷写通道

当前机器已完成不死 U-Boot 与大分区，分区表要点：

- 引导链：`mtd0 SBL1`、`mtd1 MIBIB`、`mtd2 QSEE`、`mtd7 APPSBL`、`mtd8 ART`。
- 大分区后：`rootfs`（UBI 容器）约 **72MiB**，另有 `overlay` 等；启动参数 `ubi.mtd=rootfs root=/dev/ubiblock0_1`。
- 刷写口径（已具备，不在本仓库内）：
  1. `mtd write mibib.bin /dev/mtd1` 与 `mtd write uboot.bin /dev/mtd7`；
  2. 断电按住 Reset 开机，进不死 U-Boot 网页（192.168.1.1）；
  3. 网页上传 **factory UBI** 刷写。

> 由此确定构建侧的唯一硬性产物要求：产出可被上述网页接受的 `*.ubi`，以及可在 LuCI 内升级的 `*sysupgrade.bin`。

### 3.3 参考仓库与资料定位

| 名称 | 定位 | 本方案中的用法 |
| --- | --- | --- |
| `everything411/qsdk` | QSDK 12 个人镜像（ipq50xx / ipq807x / ipq60xx / ipq95xx）| **首选基线**，取 `ipq60xx` 分支 |
| `openwrt-ipq60xx/openwrt-legacy` | 社区 OpenWrt 树，已提交 `redmi,ax5` 机型支持 | **6.x 换基候选** |
| `xmb505/ax5-32bit-wrt`（`Redmi-AX5` 分支）| 在研 32 位 OpenWrt 树，无线尚未打通 | 参考其卡点，避免重复 |
| **本机现用 Nwrt QSDK 12.1 固件**（`backup/Nwrt-ipq6018-redmi_ax5-ap.bin`）| **已知无线可用的 UBI 镜像**（内核 5.4.164，双频可用，余 102MB）| **阶段 1/2 的直接对标物**：从中提取 ath11k 固件与 board-2.bin，比对分区与配置 |
| `ifuturenan/openwrt-AX5`、`breeze303/Redmi-ax5` | 既有 AX5 固件与配置 | 取 DTS、image recipe、配置文件 |
| kwrt / LibWrt（openwrt.ai）| 第三方构建，已为 `qualcommax/ipq60xx` 产出 `redmi_ax5` 的 ubi 与 bin | 6.x 阶段的可运行参照 |

---

## 四、技术路线判断

### 4.1 为什么这套 IPQ 目标是 32 位

QSDK 系 IPQ 目标在部分源码树里以 `target-arm_cortex-a7_musl_eabi` 交叉工具链编译，即 **32 位 ARMv7**。这既是"ax5-32bit"名称的由来，也解释了机器上 `cat /proc/cpuinfo` 显示 `v7l`、`CPU architecture: 7`。**因此不能直接套用 arm64 的 qualcommax 成品件，DTS 与镜像配方都要按 32 位树处理。**

### 4.2 无线的两条技术路线

| 路线 | 优点 | 代价 |
| --- | --- | --- |
| 开源 `ath11k` | 可维护、可与 6.x 复用、社区在用 | 内存占用高，需专门的内存档位 |
| 闭源 `qca-wifi`（QSDK 原生）| 性能与特性完整 | 与内核强绑定、吃内存、迁移成本高 |

**第一目标取 `ath11k`**：既满足"无线正常"，又能让阶段 4 的换基只改 DTS 与配方，不必重做无线栈。

### 4.3 内存不是死结，但没有随意堆料的余量

社区有一种说法是"IPQ6000 跑 QSDK + ath11k 要 512MB 才有实用性、256MB 开无线只剩个位数"，但本机实测推翻了它：现网 QSDK 12.1（Nwrt）固件双频无线开着，内存显示 190MB 总量、可用 102MB（53%）、缓存 4MB。差别不在硬件，而在内存配置与裁剪——把 Q6/NSS 预留、Linux 内存档位、可裁组件处理对了，256MB 就能带无线跑。因此顺序仍是：

**先出无无线的过渡件（可启动、可上网，作排障与回退基线）→ 再开 ath11k 并施加内存档位 → 最后做性能优化。**

之所以仍先做无无线版，不是为了"内存不够"，而是把"内核/分区/DTS 是否正确"与"无线是否配好"两个变量分开——一次只改一个变量。

### 4.4 组件与分区对应关系（构建侧要改的位置）

- 目标平台：`target/linux/ipq60xx/`
- 设备树：`target/linux/ipq60xx/files/arch/arm/boot/dts/`（32 位树为 `arch/arm`）
- 镜像配方：`target/linux/ipq60xx/image/`（生成 ubi / bin 的 Makefile）
- 无线固件：`package/firmware/ath11k-firmware/`
- 板级校准：`package/firmware/ipq-wifi/`（板级 board-2.bin）
- 设备档案：`target/linux/ipq60xx/base-files/etc/board.d/`、`package/boot/uboot-envtools/`

---

## 五、分阶段实施方案

### 阶段 0：基线与构建环境（0.5–1 天）

**动作**

1. 建仓 `rmoyulong/qsdk-ax5`，目录结构见第六节。
2. 基线二选一并记录 commit：
   - 主选：`everything411/qsdk` 的 `ipq60xx` 分支（QSDK 12.2.5）；
   - 备选：本地已有的 QSDK 12.2.5 完整树（与现用固件同源，最稳）。
3. 构建机：Ubuntu 20.04 / 22.04，4 核 8G 起，磁盘 ≥ 60GB。
4. 依赖安装：

```
sudo apt-get install -y gcc g++ binutils patch bzip2 flex make gettext \
  pkg-config unzip zlib1g-dev libc6-dev subversion libncurses5-dev gawk \
  sharutils curl libxml-parser-perl python-yaml ocaml-nox ocaml \
  ocaml-findlib libssl-dev libfdt-dev device-tree-compiler u-boot-tools
```

5. 初始化 feeds 与首次编译：

```
./scripts/feeds update -a
./scripts/feeds install -a
make defconfig
make -j$(nproc) V=s        # 首次用参考机型，先跑通流水线
```

**验收**：`feeds update/install` 无错；`make` 能产出镜像文件（此时可还不是 AX5）。

**产物**：可编译源码树、`configs/` 基线配置、CI 工作流。

---

### 阶段 1：设备适配 + 过渡固件（3–5 天）

**动作**

1. 设备树：以既有 AX5 端口（`ifuturenan/openwrt-AX5`、`breeze303/Redmi-ax5`）为蓝本，产出 `redmi-ax5.dts`，核对：内存大小、SPI-NAND 节点、以太网口顺序（QCA8075）、LED、按键、ART 分区 MAC 读取位置。
2. 镜像配方：在 `image/` 中定义 `DEVICE_redmi_ax5`，明确三类产出口径：
   - `*factory.ubi`：供不死 U-Boot 网页刷写（对齐 72MiB 大分区的 UBI 布局）；
   - `*sysupgrade.bin`：LuCI 内升级；
   - `*initramfs.itb`（可选）：调试与救砖。
3. 分区对齐：确保 DTS 内的 UBI/rootfs 分区与已刷的大分区（MIBIB）一致，启动参数与 `ubi.mtd=rootfs` 匹配。
4. **先关闭无线**（不选 ath11k 相关包），出一个"能启动、有线可用"的精简过渡件。

**验收**

- 不死 U-Boot 网页刷 `factory.ubi` → 能启动进 LuCI；
- 在 LuCI 里刷 `sysupgrade.bin` → 升级成功、重启后配置保留；
- 网口 1WAN+3LAN 正常、能拿到地址并上网。

**产物**：`factory.ubi`、`sysupgrade.bin`（无无线版，作为保底件随时可回刷）。

---

### 阶段 2：无线打通（5–10 天，核心难点）

**动作**

1. 打开 ath11k：在配置层启用 `kmod-ath11k`、`ath11k-firmware-ipq6018`、`mac80211`、`cfg80211`。
2. 设备树补齐无线相关节点：WCSS / Q6 远程处理器、`wifi` 节点、供电与时钟、`qcom,ath11k-calibration-variant`。
3. 无线固件与校准：
   - 固件放 `IPQ6018/hw1.0/`（含 `board-2.bin`，约 9.4KB 量级）；
   - 板级校准数据优先从**原厂 ART 分区**提取，或使用社区 `ipq-wifi-*` 板级文件；
   - 固件来源：`quic/upstream-wifi-fw` 或 `clo/ath-firmware/ath11k-firmware`。
4. 内存档位：启用 256MB 内存档位（`ATH11K_MEM_PROFILE_256M` 一类机制，或按树内等价开关裁剪）。
5. 抠内存：释放 Q6 预留、关闭用不到的内核特性、加 zram、精简 busybox 与 LuCI 组件。

**验收**

- 出现 `wlan0` / `wlan1` 两个接口；
- 能扫描到 SSID、能关联、能拿 DHCP、能访问外网；
- 5G 频段可用，`iperf3` 有可接受的基本吞吐。

**排障顺序（无线不起来时按此顺序查）**

1. 固件是否真的加载（dmesg 中 ath11k probe 是否成功、固件文件是否命中）；
2. `board-2.bin` 是否包含本机 BDF（不匹配会 probe 失败或校准异常）；
3. DTS 无线节点是否与 32 位树匹配；
4. 内存档位是否生效、是否 OOM。

**产物**：带无线的 `factory.ubi`、`sysupgrade.bin`。

---

### 阶段 3：性能与稳定性（2–3 天）

**动作**

- 评估并接入 NSS 硬件加速（`qca-nss-dp` / ECM / 无线 offload）；
- 打开 CPU 调频（按负载变频），确认温度与稳定性；
- 仅保留必要服务，固化为 `configs/` 内的可复现配置。

**验收**：局域网有线与无线吞吐达标；连续运行 24 小时无掉线、无 OOM。

**产物**：`configs/*.diffconfig`（可复现构建）。

---

### 阶段 4：内核 6.x（探索，建议单独立分支）

**结论**：不把 QSDK 5.4 的内核往上抬（其 NSS 与无线闭源组件与 6.x 不兼容），而是**换基**。

**动作**

1. 以 `openwrt-ipq60xx/openwrt-legacy`（已含 `redmi,ax5` 支持）或 `qualcommax/ipq60xx` 为基线；
2. 复用阶段 1–3 的 DTS、校准文件、image 配方；
3. 无线沿用 ath11k（主线），按需加 NSS 包。

**参照**：第三方 kwrt / LibWrt 已能为 `qualcommax/ipq60xx` 产出 `redmi_ax5` 的 `factory.ubi` 与 `sysupgrade.bin`，可作为"6.x 能跑起来"的可行性与结果参照。注意 OpenWrt 官方稳定版目前**未收录**红米 AX5，需自行在目标树中加设备。

**验收**：6.x 版能启动、有线可用；无线在 256MB 下的表现与稳定性达标。

---

## 六、仓库结构建议

```
rmoyulong/qsdk-ax5/
├── README.md                 # 本方案 + 使用说明
├── docs/                     # 排障记录、阶段验收报告
├── configs/                  # defconfig / diffconfig（可复现配置）
├── files/                    # 板级校准、无线固件、init 脚本
├── patches/                  # 按主题编号的补丁
├── scripts/                  # 拉取基线、打包产物、校验
└── .github/workflows/        # CI：编译 + 产物校验
```

**脚本化建议**

- `scripts/fetch-base.sh`：拉取并固定基线 commit；
- `scripts/build.sh`：`feeds update/install` → `make defconfig` → 合并 `configs/` → `make -j`；
- `scripts/collect-artifacts.sh`：把 `factory.ubi`、`sysupgrade.bin` 汇总到统一输出目录并生成校验和。

---

## 七、产物与刷写口径

| 产物 | 用途 | 刷写方式 |
| --- | --- | --- |
| `*-factory.ubi` | 首次刷入 / 救砖 | 不死 U-Boot 网页（192.168.1.1）|
| `*-sysupgrade.bin` | 日常升级 | LuCI 系统升级页面 |
| `*-initramfs.itb`（可选）| 调试、临时启动 | 不死 U-Boot / TFTP |

**纪律**：只写 UBI 区，绝不动 MIBIB 以下的引导链分区；每次刷写前保留一份可用的 MIBIB / APPSBL 备份。

---

## 八、风险与回退

| 风险 | 影响 | 缓解 |
| --- | --- | --- |
| 256MB 内存不足 | 开无线后 OOM、断流 | 先出无无线过渡件保底；启用内存档位；上 zram |
| 无线校准不匹配 | ath11k probe 失败、无 SSID | 优先用原厂 ART 校准；核对 `board-2.bin` |
| DTS 与 32 位树不符 | 启动失败 | 阶段 1 先只做无无线版本，逐项加节点 |
| 补丁与基线漂移 | 后续重建失败 | 固定基线 commit，配置与补丁全部入库 |

**回退**：阶段 1 产出的"无无线过渡件"长期保留，任何时候可通过不死 U-Boot 网页回刷。

---

## 九、阶段验收清单（速查）

- [ ] 阶段 0：`feeds` 通过，`make` 出镜像
- [ ] 阶段 1：`factory.ubi` 可启动进 LuCI；`sysupgrade.bin` 可升级
- [ ] 阶段 2：`wlan0`/`wlan1` 出现，可关联、可上网
- [ ] 阶段 3：有线/无线吞吐达标，24 小时稳定
- [ ] 阶段 4：6.x 版启动成功，无线表现达标

---

## 十、参考资料

1. 基线：<https://github.com/everything411/qsdk>
2. 社区 OpenWrt 树（含 `redmi,ax5` 支持）：<https://github.com/openwrt-ipq60xx/openwrt-legacy/commit/8401a443ff98dd399b0da57f1964130198323c80>
3. 在研 32 位树：<https://github.com/xmb505/ax5-32bit-wrt/tree/Redmi-AX5>
4. 既有 AX5 端口：<https://github.com/ifuturenan/openwrt-AX5>、<https://github.com/breeze303/Redmi-ax5>
5. QSDK 官方说明：<https://wiki.codelinaro.org/en/clo/qsdk/overview>
6. ath11k 固件源：<https://github.com/quic/upstream-wifi-fw>、<https://git.codelinaro.org/clo/ath-firmware/ath11k-firmware>
7. OpenWrt qualcommax/ipq60xx 快照（对照已收录机型）：<https://downloads.openwrt.org/snapshots/targets/qualcommax/ipq60xx/>
8. 不死 U-Boot + 大分区（AX5/RA67）：<https://mbd.pub/o/bread/Ypqbk5dr>
9. AX5 刷 OpenWrt 教程（恩山）：<https://www.right.com.cn/forum/thread-8278695-1-1.html>
10. IPQ6000 / qsdk1225 无线版讨论（恩山）：<https://www.right.com.cn/FORUM/thread-8307768-1-1.html>
11. ath11k 256MB 内存档位参考实现：<https://github.com/hzyitc/openwrt-redmi-ax3000/commit/7b9b4db837b59afe608163ad2aa64f8587d36e0f>
12. IPQ60xx 无线驱动缺失问题（coolsnowwolf/lede #13601）：<https://github.com/coolsnowwolf/lede/issues/13601>
