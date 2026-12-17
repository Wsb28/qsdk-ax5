# qsdk-ax5

红米 AX5（RA67，IPQ6000）的 QSDK / OpenWrt 固件构建仓。

**第一目标**：在本仓自行编译出「无线可用」的 QSDK 5.4（内核 5.4.213，32 位 ARMv7）红米 AX5 OpenWrt 固件。
**第二目标**：换基到 OpenWrt 主线 `qualcommax/ipq60xx`（6.x），探讨内核升级。

配套方案文档：`../红米AX5-QSDK-OpenWrt分阶段实施方案.md`（本仓 README 只保留可操作部分）。

---

## 一、机型与现状

| 项目 | 参数 |
| --- | --- |
| 机型 | 红米 AX5 普通版（RA67） |
| SoC | 高通 IPQ6000（4×Cortex-A53 + NPU） |
| 内存 / 闪存 | 256MB / 128MB SPI-NAND |
| 无线 | QCN5022（2.4G 2×2）+ QCN5052（5G 2×2） |
| 交换 | QCA8075（1WAN + 3LAN） |

机器已刷不死 U-Boot 并完成大分区，现用 QSDK 12.1（Nwrt）固件，无线可用，开机余量约 102MB / 190MB。

- **阶段进度（2026-12-15）**：阶段 1 已打通。自编 32 位（ARMv7，内核 5.4.213）UBI 固件，`factory.ubi` 经不死 U-Boot 刷入后真机完整启动进 LuCI，机型识别为 Redmi AX5，1WAN+3LAN 千兆链路（1.0 Gbps）正常。无线属阶段 2，本版过渡件未含无线。

- 分区形态：rootfs 走 UBI，启动参数 `ubi.mtd=rootfs root=/dev/ubiblock0_1 rootfstype=squashfs`。
- 该机 U-Boot 环境已损坏（`bad CRC, using default environment`），其**内置默认 `bootargs`**
  会顶掉设备树里的 `chosen/bootargs`；因此凡「必须生效」的启动参数都写进设备树的
  `bootargs-append`（U-Boot 会把它追加到命令行末尾，同名参数后到者为准）。
  详见 `docs/troubleshooting.md` 第十二节。
- 本仓只负责**产出固件文件**，刷写交给不死 U-Boot 网页界面，不在本仓职责内。

---

## 二、基线

**默认基线（2026-12-16 起）**：

| 用途 | 仓库 | 分支 | 固定 commit |
| --- | --- | --- | --- |
| **默认基线** | `xmb505/ax5-32bit-wrt` | `Redmi-AX5` | `fa6134e5c4a3` |
| 历史备选 | `everything411/qsdk` | `ipq60xx` | `5de7531914ee` |

- 默认基线就是产出红米 AX5 可运行固件（Nwrt / QSDK 12.2，`ipq60xx_32`）的那棵 QSDK 树。树内自带：
  AX5 设备树（`target/linux/ipq60xx/files/`）、AX5 镜像配方（`config@cp03-c1` + `-squashfs-factory.ubi`）、
  NSS 内编源码（`qca/feeds/nss-host/qca-nss-{drv,dp}` 与 ssdk 的 `nohnat` 变体；当前只内编 dp/ssdk，drv 用承载包内 v17 配套预编译件，见 docs 第 29 节），以及 `nwrt-wifi` 预编译无线栈包。
- **要点**：树内**自编**的 NSS 内核模块与 `nwrt-wifi` 预编译 qca-wifi **同源**（同一 QSDK 12.2 分支 / 同一内核
  5.4.213），wifili 数据面注册配套 —— 这是「能出无线」的前提。
- 上一版把 `everything411/qsdk` 当首选，其内编 NSS 与 `nwrt-wifi` 预编译件**跨树混用**，真机恒定在
  `osif_nss_wifi_soc_setup` 处 `nss register id -1` -> `b15_dma_inv_range` Oops。故降为历史备选，仅在排障对照时用；
  根因与判据见 `docs/troubleshooting.md` 第二十七节。

关键路径（QSDK 树内）：

- 目标目录：`target/linux/ipq60xx/`，32 位子目标 `ipq60xx_32/`（`ARCH=arm`、`CPU_TYPE=cortex-a7`）；
  32 位内核配置在 `ipq60xx_32/config-default`：**只**补「arm 侧才可见、上游通用/目标配置里都没有值」
  的符号（ARM 平台族、CPU、浮点，以及 QSDK 私有补丁引入的符号）；**上游已有的符号一律不写**。
  内核 `syncconfig` 碰到「可见但无值」的符号就 `(NEW) aborted!`，且**只报第一个**；本仓为此在
  内核配置阶段注入了一步 `olddefconfig` 自动落定（见 `scripts/patch-kernel-config-stage.sh`），
  兜底清单由 `scripts/verify-kernel-config.sh` 以集合差列出。
- 内核源码：仓内 `qca/src/linux-5.4/`，是**外部内核树**。OpenWrt 只把它软链进 `build_dir`，
  既不套 `target/linux/*/patches-*`，也不复制 `target/linux/*/files/` —— 板级资产与内核改动必须落在这棵树里。
- 设备树：`qca/src/linux-5.4/arch/arm64/boot/dts/qcom/`（板级内容，32 位共用）
  + `qca/src/linux-5.4/arch/arm/boot/dts/`（32 位跳板，以及 dtb 列表登记）。
- NAND 分区解析器：`qca/src/linux-5.4/drivers/mtd/parsers/qcom_smem_part.c`（QCA 原版，本仓 overlay 铺入，
  开关 `CONFIG_MTD_QCOM_SMEM_PARTS`，并由 `scripts/patch-vendor-tree.sh` 登记进同目录的 Kconfig 与 Makefile）。
  这棵树里原本**没有**任何 SMEM 分区解析器，不登记就等于「整片 NAND 认得出、一个 MTD 分区都不建」，
  UBI 无从 attach（详见 `docs/troubleshooting.md` 第十四节）。
  **别照抄 mainline 的 `qcomsmempart.c` / `CONFIG_MTD_QCOMSMEM_PARTS`** —— 这棵树里没有，写进配置会被 kconfig 静默丢弃。
- 镜像配方：`target/linux/ipq60xx/image/Makefile` 与 `ubinize-ipq60xx_32.cfg`；另覆盖了 `scripts/mkits.sh`，
  让 `-c "config@cp03-c1"` 生效——基线把 `-c` 弃用、FIT 里只剩 `config@1`，而 AX5 的 U-Boot 按板名挑
  `/configurations` 节点，挑不到会报 `Config not available` 停在命令行。
- feeds：`feeds.conf` 为 `src-link` 形式，指向本地 `../qca/feeds/*`，**必须整棵 QSDK 树一起克隆**，不能只取子目录。

---

## 三、四阶段

1. **阶段 0 基线与环境**：拉基线、装依赖、先跑通一次参考机型的完整编译。
2. **阶段 1 设备适配 + 过渡件**：补 DTS 与镜像配方，先出一个**关无线**、能启动能上网的精简件（保底与排障基线）。**✅ 已完成（2026-12-15）**，真机证据见 `docs/troubleshooting.md` 第二十节。
3. **阶段 2 无线打通**：接入 **QSDK 专有无线栈**（预编译 `nwrt-wifi` 整包 + 内核树版 `kmod-cfg80211-linux`；NSS 内核件为「`qca-ssdk` / `qca-nss-dp` 走默认基线树内自编，`qca-nss-drv` 随承载包用与 qca-wifi 严格配套的 v17.0 预编译件」——现编 drv 与预编译 qca-wifi 的 wifili ABI 不匹配，见 docs 第 29 节），目标是出现 `wlan0` / `wlan1` 且能扫描。**不走 ath11k**，理由见本节末。阶段二的内核内存档与 kdump 四项（`IPQ_MEM_PROFILE=256`、`ARCH_IPQ256M=y`、`KEXEC`/`CRASH_DUMP` 关）必须写在**顶层 `.config` 的 `CONFIG_KERNEL_*`**，写进子目标 `config-default` 会被内核配置阶段无声覆盖（见 `docs/troubleshooting.md` 第 32 节）。
4. **阶段 3 性能与稳定性**：NSS 硬件加速、CPU 调频、24 小时稳定性。
5. **阶段 4 内核 6.x**：换基到 `qualcommax/ipq60xx`，复用 DTS 与校准文件。

> 之所以先出无无线过渡件，不是内存不够，而是把「内核 / 分区 / DTS 是否正确」与「无线是否配好」两个变量分开——一次只改一个。

**阶段 2 为什么走 QSDK 原生 qca-wifi、而不是 ath11k：**

- IPQ6000 的无线本来就是 QCA 私有驱动栈（`qca_ol` / `umac` / `qdf`），现用固件也是这一套；
  改走 ath11k 等于同时换驱动、换固件放置方式、换板数据，与阶段一成果不兼容。
- 本基线的 qca-wifi **驱动本体没有源码**：`qca/src/qca-wifi/` 下只有一个 `telemetry_agent/`，
  `feeds.conf` 里 `src-link wlan ../qca/feeds/wlan` 指向的目录在树里也不存在。驱动编不出来，
  所以走**预编译二进制包**——把上游 `xmb505/ax5-32bit-wrt` 的 `nwrt-wifi` 整包作为底盘引用进来（本仓另在其内移除曾自带的 NSS 三件套、并预置了有效 caldata）
  （8 颗 .ko + hostapd / wpa_supplicant + IPQ6018 固件），性质等同于厂商固件直接带射频固件
  二进制（先例：斐讯 K3 直接用 `brcmfmac4366c-pcie.bin`）。
- 可加载性已逐项核过，不是"大概能行"：包内 .ko 的 vermagic 实测为
  `5.4.213 SMP preempt mod_unload ARMv7 p2v8`，与本基线（内核树 5.4.213、
  `CONFIG_SMP=y`、`CONFIG_PREEMPT=y`、32 位子目标 `ipq60xx_32` 即 ARMv7）**逐字一致**，
  可直接 `insmod`。注意 `include/kernel-version.mk` 里那个 `LINUX_VERSION-5.4 = .86` 会误导人：
  `target/linux/ipq60xx/Makefile` 会从外部内核树重算 `LINUX_VERSION`，实际是 `5.4.213`。

---

## 四、目录结构

```
qsdk-ax5/
├── README.md                 本文件
├── configs/                  可复现构建配置（defconfig / diffconfig）
├── docs/                     验收清单、排障记录
├── files/                    板级校准、无线固件、init 脚本（二进制不入库，见其中 README）
├── overlay/                  对基线的覆盖文件（DTS、镜像配方；阶段二另在此覆盖 nwrt-wifi 预编译无线栈包）
├── patches/                  对基线的补丁（按主题编号）
└── scripts/                  拉基线、铺 overlay（含设备树与 SMEM 分区解析器登记、宿主 gcc 选项体检与适配、内核 NEW 符号自动落定）、构建、收产物
```

---

## 五、快速开始

```
# 1. 安装依赖（Ubuntu 20.04 / 22.04，4 核 8G 起，磁盘 >= 60GB）
sudo apt-get install -y gcc g++ binutils patch bzip2 flex make gettext \
  pkg-config unzip zlib1g-dev libc6-dev subversion libncurses5-dev gawk \
  sharutils curl libxml-parser-perl python3-yaml ocaml-nox ocaml \
  ocaml-findlib libssl-dev libfdt-dev device-tree-compiler u-boot-tools rsync

# 2. 拉取并固定基线（默认 ax5 = xmb505/ax5-32bit-wrt @ Redmi-AX5）
./scripts/fetch-base.sh --variant ax5 --dest ../qsdk

# 3. 铺入本仓 overlay（DTS / 镜像配方 / SMEM 分区解析器）
#    收尾会自动做四件事：把 ipq6018-ax5.dtb 登记进内核树的 dts/Makefile；
#    把 SMEM 分区解析器接进内核树 drivers/mtd/parsers 的 Kconfig 与 Makefile；
#    委托 scripts/check-host-gcc-cflags.sh 清掉基线树里「当前宿主 gcc 不认识」的 -Wno-error= 选项（如 libjson-c 那个 GCC 14 专有项）；
#    给内核配置阶段插入「NEW 符号自动落定」，避免 QSDK 私有符号让 syncconfig 打地鼠。
#    登记结果就地断言（dts 列表 / parsers Kconfig / parsers Makefile / 解析器源码），缺一处直接失败。
./scripts/apply-overlays.sh --tree ../qsdk

# 3b.（可选）只体检不改文件：列出基线树里「当前宿主 gcc 不认识」的 -Wno-error= 选项。
#      apply-overlays 收尾已自动清理，这一步用来提前看或单独核；退出码非 0 表示有隐患。
./scripts/check-host-gcc-cflags.sh --tree ../qsdk

# 4. 构建（阶段 1 先生成无无线过渡件）
#    build.sh 会先把子目标落定为 32 位 ipq60xx_32（configs/seed-targets.config），
#    再以 defconfig 为底合并 configs/diffconfig-stage1；子目标不对会直接失败。
./scripts/build.sh --tree ../qsdk --stage 1

# 4b. 阶段 2：接入 QSDK 专有无线栈（预编译）
#     与阶段 1 同一套目标 / rootfs / LuCI，另加 nwrt-wifi + kmod-cfg80211-linux，
#     选上基线内编的 kmod-qca-nss-{dp,ssdk-nohnat}，并关闭内编 kmod-qca-nss-drv
#     （drv 改由承载包内 v17.0 配套预编译件提供，见 docs 第 29 节）。
#     build.sh 阶段二硬校验：dp/ssdk 必须选上、drv 必须关闭内编、承载包必须带 v17 drv.ko。
./scripts/build.sh --tree ../qsdk --stage 2

# 5. 收集产物
./scripts/collect-artifacts.sh --tree ../qsdk --out ./out
```

---

## 六、产物与刷写口径

| 产物 | 用途 | 刷写方式 |
| --- | --- | --- |
| `*-squashfs-factory.ubi` | 首次刷入 / 救砖 | 不死 U-Boot 网页（192.168.1.1） |
| `*-sysupgrade.bin` | 日常升级 | LuCI 系统升级页 |
| `*fit-uImage*.itb`（可选） | 调试、临时启动 | 不死 U-Boot / TFTP |

**纪律**：只写 UBI 区，绝不动 MIBIB 以下的引导链分区；每次刷写前保留一份可用的 MIBIB / APPSBL 备份。

---

## 七、验收

见 `docs/acceptance-checklist.md`。阶段 1 与阶段 2 的成功标志：

- 阶段 1（截至 2026-12-15）：
  - ✅ 不死 U-Boot 刷 `factory.ubi` 完整启动进 LuCI（Redmi AX5，ARMv7，5.4.213，可用内存约 160/212 MB）。
  - ✅ 1WAN+3LAN 正常，LAN 桥 br-lan=eth0/eth1/eth2，真机链路协商到 **1.0 Gbps**。
  - ⏳ `sysupgrade.bin` 在 LuCI 内升级并保留配置：尚未验证（仓内暂无 `lib/upgrade/platform.sh`，计划随阶段 2 一并补，误写卷有变砖风险，验证前只用不死 U-Boot 刷 `factory.ubi`）。
- 阶段 2：出现 `wlan0` / `wlan1`，能扫描、关联、拿 DHCP、访问外网；5G 可用。
  - 内核启动行 `highmem` 非 0（32 位 256MB 内存档生效），`insmod qca_nss_drv` 打印 `set sdma ...` 之后不再 panic。（阶段 2 的首次验证先只看「接口出现 + 能扫描」，关联与外网串到下一步，仍是一次只改一个变量。）

---

## 八、来源与许可

- `overlay/` 下的 DTS 草稿参考自 `xmb505/ax5-32bit-wrt`（`Redmi-AX5` 分支，GPL-2.0-or-later），并做了整理与注释，**仍需与所选基线树的 dtsi 逐项核对**。
- 基线 QSDK 与各参考库的许可各自从其声明。
- `overlay/package/network/services/nwrt-wifi/files/rootfs.tgz` 是 **Qualcomm 专有的 qca-wifi 无线栈二进制**
  （内核模块 + 用户态 + 固件），底盘取自 `xmb505/ax5-32bit-wrt`（`Redmi-AX5` 分支）的同名文件，
  本仓当前的 NSS 件为「`qca-ssdk`/`qca-nss-dp` 走默认基线树内自编、`qca-nss-drv` 随包带 v17.0 配套预编译件」（ssdk/dp 不碰 wifili ABI、现编正常；现编 drv 与预编译 qca-wifi 的 wifili 消息 ABI 不匹配，详见 docs 第 29 节），并参照上游 `AX5-NwrtKernel`
  v17.0 rootfs 对齐了四处（预置 `lib/firmware/IPQ6018/caldata.bin`、采用其 `qcawificfg80211.sh`、
  `wireless` 加 `force_hostapd_attach`、`read_caldata_to_fs.sh` 恢复上游分支写法）。它**只在编译期落进本地 rootfs**，供个人机器移植使用；
  请勿再分发该文件或含它的固件。
- 本仓其余部分只做设备适配与构建编排，不分发基线的二进制或闭源组件。

---

## 九、云端编译（GitHub Actions）

本机跑不动时，交给 GitHub runner 编。工作流 `.github/workflows/build-full.yml`，手动触发
（Actions → build-full → Run workflow）；参数与排障详见 `docs/ci-build.md`。

- **runner 实况**：`ubuntu-22.04` = 4 vCPU / 16 GB / **仅 14 GB SSD**，大临时盘 `/mnt` 自
  2026-01 起不再保证存在。工作流先清理无用预装目录、挑容量最大的盘做构建根，可用 < 20 GiB
  直接失败，不白跑几小时。
- **缓存**：`use_cache` 打开会缓存 `dl/` 下载包，第二次构建明显更快。
- **产物**：`ax5-<variant>-stage<N>` artifact（`out/` 下的 `.ubi` / `.bin` / `.itb` + `SHA256SUMS`）；
  失败时取 `build-log-<variant>` artifact 的日志尾部定位。
- **只有自检**：`.github/workflows/build.yml` 每次 push / PR 秒级跑（脚本语法、overlay 完整性），
  不承担全量编译。
