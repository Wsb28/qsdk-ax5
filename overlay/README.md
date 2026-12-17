# overlay/

对基线的**整文件覆盖**。`scripts/apply-overlays.sh` 会把本目录按同名路径 `rsync` 进源码树，
铺完再调用 `scripts/patch-vendor-tree.sh` 做内核树里的两处定点登记
（设备树 dtb 列表 + SMEM 分区解析器），
并调用 `scripts/patch-kernel-config-stage.sh` 给内核配置阶段插入「NEW 符号自动落定」。

## 铺设规则

- 本目录内路径 = 源码树内的相对路径，例：
  `overlay/qca/src/linux-5.4/arch/arm/boot/dts/ipq6018-ax5.dts`
  → `<源码树>/qca/src/linux-5.4/arch/arm/boot/dts/ipq6018-ax5.dts`
- 覆盖式：若目标已存在，会被本目录版本**整份替换**。基线升级后需重新核对，避免丢掉基线的新改动。

## 落点为什么是 `qca/src/linux-5.4/`

本基线的内核是**外部内核树**：`target/linux/ipq60xx/Makefile` 里
`CONFIG_EXTERNAL_KERNEL_TREE` 指向仓内 `qca/src/linux-5.4`，OpenWrt 在
`include/kernel-defaults.mk` 的 `Kernel/Prepare/Default` 里只做 `ln -s`，不调用 `Kernel/Patch`。后果：

- `target/linux/ipq60xx/patches-5.4/` 里的补丁**不会被套用**；
- `target/linux/ipq60xx/files/` 里的文件**不会被复制进内核树**。

所以板级设备树必须直接铺进内核树本身；而给内核树里**已有文件**（如
`arch/arm/boot/dts/Makefile`）加一行，只能靠 `scripts/patch-vendor-tree.sh` 定点登记。

## 当前内容（阶段一 + 阶段二新增）

| 文件 | 类型 | 说明 |
| --- | --- | --- |
| `qca/src/linux-5.4/arch/arm64/boot/dts/qcom/ipq6018-ax5.dts` | 新增 | AX5 主设备树：以太网 1WAN+3LAN、QCA8075 PHY、pinctrl、NAND、USB3。32 位构建也用它。 |
| `qca/src/linux-5.4/arch/arm64/boot/dts/qcom/ipq6000-xiaomi.dtsi` | 新增 | 小米私有 LED / 按键 / aliases（MAC 指向）/ NAND 分区。 |
| `qca/src/linux-5.4/drivers/mtd/parsers/qcom_smem_part.c` | 新增 | QCA 的 SMEM 分区解析器，**未改一行**（取自基线自带的 `target/linux/ipq806x/patches-4.14/0031-mtd-add-SMEM-parser-for-QCOM-platforms.patch`）。32 位内核缺它就「整片 NAND 认得出、一个分区都不建」（`ubi.mtd=1` 报 -19、`ubi.mtd=rootfs` 报 -2，卡 Waiting for root device）；**光铺源文件没用**，`patch-vendor-tree.sh` 还会把它登记进同目录的 `Kconfig` 与 `Makefile`。 |
| `qca/src/linux-5.4/arch/arm/boot/dts/ipq6018-ax5.dts` | 新增 | 32 位（`ARCH=arm`）跳板：`#include <arm64/qcom/ipq6018-ax5.dts>` + 同目录 `ipq6018.dtsi`。写法对齐基线自带的 32 位跳板。 |
| `target/linux/ipq60xx/ipq60xx_32/config-default` | **覆盖** | 32 位内核配置：**只**补「arm 侧才可见、上游通用/目标配置里都没有值」的符号（`ARCH_MULTIPLATFORM`/`ARCH_MULTI_V7`/`CPU_V7`/`VFP`/`NEON`，以及 QSDK 私有符号）。**上游已有的符号一律不写**——写了不但冗余，还可能把上游取值改掉、或平白展开菜单引出 (NEW)。反面例子：补 `CONFIG_VT=y` 会把通用配置的 `# CONFIG_VT is not set` 翻成打开，在 `CONFIG_EXPERT=y` 下多出 `CONSOLE_TRANSLATIONS` 这个 NEW，syncconfig 直接中止。 |
| `target/linux/ipq60xx/image/ubinize-ipq60xx_32.cfg` | 新增 | UBI 卷布局：`kernel` / `ubi_rootfs` / `rootfs_data`(autoresize)。 |
| `target/linux/ipq60xx/image/Makefile` | **覆盖** | 比基线多 11 行：为 AX5 生成 `fit-ax5-nand.itb` 与 `*-squashfs-factory.ubi`。 |
| `scripts/mkits.sh` | **覆盖** | 比基线多一行：让 `-c` 生效，FIT 的 configuration 节点名成为 `config@cp03-c1`。基线把 `-c` 解析进 `CONFIGDEF` 后从未使用，`include/image.mk` 传的配置名全落空、只剩 `config@1`；红米 AX5 的 U-Boot（高通 `config_select`）按板名挑 `/configurations` 节点，挑不到就报 `Config not available` 停在命令行。详见 `docs/troubleshooting.md` 第七节。 |
| `package/network/services/nwrt-wifi/Makefile` 与同目录 `files/rootfs.tgz` | 新增（阶段二） | QSDK 专有无线栈（qca-wifi）的**预编译承载包**：8 颗 .ko（qca_ol/umac/qdf/wifi_3_0/mem_manager/ipq_cnss2/monitor/ath_pktlog）+ qca hostapd/wpa_supplicant + cnss2 守护 + `/lib/firmware/IPQ6018/` 固件 + QSDK 的 init 与配置胶水。10 MB 整包底盘**引用自** `xmb505/ax5-32bit-wrt`（`Redmi-AX5` 分支）的同名文件；本仓在其内保留/追加以 NSS 加速核固件（`qca-nss0-retail.bin`/`qca-nss0.bin`）与预置 caldata，并在换基线到 xmb505 同源树时**移除了本仓曾自带的 NSS 三件套**（`qca-ssdk/dp/drv` 三颗 `.ko`、`etc/init.d/qca-ssdk` 与 `etc/init.d/qca-nss-drv` 两个 init 脚本，及对应的 `etc/rc.d/S16qca-ssdk`、`S70qca-nss-drv` 两个启动软链，均改由树内自编提供，避免与内编同名同路径撞 opkg）。并参照上游
  `AX5-NwrtKernel` v17.0 rootfs 做了四处对齐：**预置有效 `lib/firmware/IPQ6018/caldata.bin`**（上游做法是预置并让脚本跳过 ART 现场抽取，见 docs 第 24 节）、采用其 `lib/wifi/qcawificfg80211.sh`（qca 私有栈的 phy 路径）、`etc/config/wireless` 加 `force_hostapd_attach`、`lib/read_caldata_to_fs.sh` 恢复上游分支写法，当前 sha256 `9d53806733e1b8cf7f8abd86cf8deb8330c136b5a549bc29b391985d3032e894`。`apply-overlays.sh` 与 `.github/workflows/build.yml` 会先按该 sha256 卡死校验、再断言包内 .ko / 固件 / 用户态工具在位；**改包后须同步这两处哈希常量**。 |

配套的定点登记（`scripts/patch-vendor-tree.sh`）做两件事：

1. 把 `ipq6018-ax5.dtb` 加进内核树 `arch/arm/boot/dts/Makefile` 的 `dtb-$(CONFIG_ARCH_QCOM)`
   列表。32 位构建的 `KERNELNAME` 含 `dtbs`，设备树由内核按该列表编进
   `DTS_DIR`(=`arch/arm/boot/dts`)，镜像配方再从那里取 dtb。
2. 把 `drivers/mtd/parsers/qcom_smem_part.c` 接进同目录的 `Kconfig`（末尾追加
   `config MTD_QCOM_SMEM_PARTS`，追加前先自检 `if/endif`、`menu/endmenu` 配平）与 `Makefile`
   （在 `routerbootpart.o` 那行之后插一行 obj）。**只把源文件拷进去而不登记这两处，解析器不会进编译**；
   真机上就表现为「NAND 整片认得出、一个 MTD 分区都不建」，UBI 无从 attach。两处都定点、幂等、
   锚点缺失即报错退出、落盘前自检行数与出现次数（内核树里的文件不能整份覆盖）。

登记**不要求脚本有可执行位**：`apply-overlays.sh` 按存在性判定、用 `bash` 显式解释执行。
GitHub 网页上传或某些检出方式会丢可执行位，早前用 `[ -x ... ]` 判定会**静默跳过**登记，
表现为云端「铺 overlay」只打印两行、`Makefile` 里却没有 `ipq6018-ax5.dtb`。

反过来，`overlay/scripts/mkits.sh` 会被**基线的镜像 Makefile 直接执行**
（`include/image.mk` 里是 `$(TOPDIR)/scripts/mkits.sh …`，不走解释器回退），所以它**必须带 `+x`**。
为不依赖推送时是否保住权限位，`apply-overlays.sh` 铺入后会遍历 overlay 下所有 `*.sh`、
按目标树内**是否存在**补 `chmod +x`（日志会打印 `补执行位：scripts/mkits.sh`）。缺这一位时，
构建会在**镜像阶段最后一步**报 `Permission denied` / `Error 126`，前面全部白跑。

登记口径：定位「第一条同族 `ipq6018-*.dtb` 条目行」并在其前插一行，行尾是否带反斜杠都不影响
判定；插入点的 `dtb-$(CONFIG_xxx)` 块必须是 `CONFIG_ARCH_QCOM`，否则直接报错退出、不改文件；
重复执行会跳过。该文件里同名的 QCOM 列表块有两处（`ifeq ($(CONFIG_IPQ_FLASH_16M_PROFILE),y)`
与其 `else`），`ipq6018-*` 条目在 `else` 大块里，而本基线该 profile 未开（见
`target/linux/ipq60xx/config-5.4`），因此登记落在生效的那一份上。

同一份列表还会被 32 位构建**全量**编译（基线 `target/linux/ipq60xx/Makefile` 的
`KERNELNAME:=zImage Image dtbs`），而 `else` 支里列着 ipq5018 / ipq5332 / ipq8074 / ipq9574
等与本机无关的板子。其中 ipq8074-hk10.c2.dtb 把 qcn9000 预留区 label 整段包在
`#if !defined(__IPQ_MEM_PROFILE_256_MB__)` 里，本仓把内存档落定 256 后这些 label 不落地，
dtc 直接报 `Reference to non-existent node or label "qcn9000_pcie0"`、`dtbs` 目标 FATAL。
为此 `scripts/patch-vendor-tree.sh` 在同一趟里把该列表**收窄成单条 `ipq6018-ax5.dtb`**
（幂等、可 `--dry-run`），只编译本机这一张（详见 `docs/troubleshooting.md` 第 33 节）。

## 内核配置阶段的定点注入（`scripts/patch-kernel-config-stage.sh`）

与设备树登记同理，`include/kernel-defaults.mk` 里的 `Kernel/Configure/Default` 也需要加一行——它
**早已存在于基线树中**，不能用 overlay 整份覆盖（会丢基线的改动），只能定点插入。

原因是：目标内核的配置流程合并完三份配置**不跑 oldconfig** 就直接进 build，由
`conf --syncconfig` 复核；而 QSDK 内核树带高通私有符号，会比这三份配置多出若干项，
syncconfig 一碰到「可见但无值」的符号就 `(NEW) aborted!`，且**一次只报一个**。
对比：同一棵树的**工具链内核头**构建会跑 `yes '' | make oldconfig`，所以它从不在此翻车。

插入内容是在「计算 vermagic 的那一行」之前加一步
`$(KERNEL_MAKE) olddefconfig`（失败回退 `yes "" | $(KERNEL_MAKE) oldconfig`）：非交互、把 NEW
按 Kconfig 默认值补齐、不改动已显式赋值的符号。定点锚点、幂等标记、锚点缺失即报错，全部照
`patch-vendor-tree.sh` 的纪律来。

## 预编译无线栈（阶段二）：`package/network/services/nwrt-wifi/`

这一项与上面那张表不是一类：上面是**覆盖基线里已有的文件**，这里是在基线树里**新增一个包**
（`package/network/services/nwrt-wifi/` 基线本来没有）。

**为什么必须是预编译**：本基线没有 qca-wifi 驱动本体的源码 —— `qca/src/qca-wifi/` 下只有一个
`telemetry_agent/` 子目录，`feeds.conf` 里那条 `src-link wlan ../qca/feeds/wlan` 指向的目录
在树里也不存在（同族的 `wlan-open` / `wlan-hostapd` / `wlan-iw` / `wlan_utils` 倒都在）。
驱动编不出来，只能引用上游编好的模块；做法与厂商固件直接带射频固件二进制同理。

**与本内核的匹配性**（逐项核过，不是"大概能行"）：

| 项 | 本基线取值 | 包内 .ko 的 vermagic |
| --- | --- | --- |
| 版本 | 内核树 `qca/src/linux-5.4/Makefile` = 5.4.213 | `5.4.213` |
| SMP | `target/linux/ipq60xx/config-5.4`：`CONFIG_SMP=y` | 含 `SMP` |
| 抢占 | 同上：`CONFIG_PREEMPT=y` | 含 `preempt` |
| 卸载 | 未开 `MODULE_FORCE_UNLOAD` | 含 `mod_unload` |
| 架构 | 子目标 `ipq60xx_32`：`ARCH=arm` / cortex-a7 | `ARMv7` |
| 页表 | ARMv7 缺省 | `p2v8` |

合起来 vermagic = `5.4.213 SMP preempt mod_unload ARMv7 p2v8`，两边逐字一致，可直接 `insmod`。

> `include/kernel-version.mk` 里写着 `LINUX_VERSION-5.4 = .86`，**别被它误导**：
> 本基线的 `target/linux/ipq60xx/Makefile` 会从**外部内核树**的 `Makefile` 重算
> `LINUX_VERSION`（读其中的 `VERSION` / `PATCHLEVEL` / `SUBLEVEL`），实际生效的是 `5.4.213`，
> 所以模块目录也是 `/lib/modules/5.4.213/`，与包内路径一致。

**模块依赖**（读包内 .ko 的 `depends=` 字段得到，不是另行约定）：

```
qdf.ko        -> cfg80211
umac.ko       -> qdf,cfg80211,qca-nss-drv,mem_manager
qca_ol.ko     -> umac,qdf,ipq_cnss2,qca-nss-drv,mem_manager,cfg80211
wifi_3_0.ko   -> qca_ol,qdf,qca-nss-drv,umac,cfg80211
ath_pktlog.ko -> umac,qdf
monitor.ko    -> qca_ol,wifi_3_0,qdf,umac
ipq_cnss2.ko / mem_manager.ko -> 无外部依赖
```

所以 `+kmod-cfg80211-linux` 是硬需求，少它 `qdf` 都起不来。`qca-nss-drv` 同样是硬需求，
由**默认基线树内自编**的 `kmod-qca-nss-drv`（配套 `kmod-qca-nss-dp` / `kmod-qca-ssdk-nohnat`）提供 ——
换基线到 xmb505 同源树后，树内自编的 NSS 与 `nwrt-wifi` 预编译 qca-wifi 出自同一套
QSDK 12.2 / 同一内核 5.4.213，wifili 数据面注册配套；承载包已不再自带那三颗 `.ko`，
故阶段二**必须选上**基线这三颗内编包（详见 `docs/troubleshooting.md` 第 27 节）。

其中 `cfg80211.ko` **不在包里**，由 `package/kernel/linux/modules/wireless.mk` 的
`KernelPackage/cfg80211-linux`（即 `kmod-cfg80211-linux`）从内核树 `net/wireless/` 现编 ——
同源，vermagic 天然对齐，比塞一颗外来 `.ko` 稳；它顺带把 `CONFIG_CFG80211_WEXT=y` 打开。

**包装的落地路径**：`install` 里是 `tar -xzf ./files/rootfs.tgz -C $(1)`，即整包解到 rootfs 根，
包含 `/lib/modules/5.4.213/*.ko`、`/usr/sbin/{hostapd,wpa_supplicant,cfg80211tool,...}`、
`/lib/firmware/IPQ6018/*`、`/lib/wifi/*`、`/etc/init.d/qca-*` 等。包里也顺带带了少量与本机
无关的散件（`/lib/firmware/QCA9984/hw.1/`、若干对应不上本机 `/etc/init.d` 的 `etc/rc.d/` 链接），
是上游打包时的整机习惯；悬空的 `rc.d` 链接不会被执行，留着不动比删掉更安全（删了要自己维护差异）。

**固件不额外开 UBI 卷**：包内已带 `/lib/firmware/IPQ6018/`（`q6_fw.*`、`m3_fw.*`、`bdwlan.*`、
`regdb.bin`）。包里的 `/etc/init.d/wifi_fw_mount` 会去找 `wifi_fw` 这个 UBI 卷（QSDK 的
"wifi 固件单独放一个卷"布局），本仓的 UBI 只有 `kernel` / `ubi_rootfs` / `rootfs_data` 三个卷，
那一支会找不到卷、原路返回 —— 不影响，因为固件本就在 rootfs 里。

## 来源

DTS 与 dtsi 参考自 `xmb505/ax5-32bit-wrt`（`Redmi-AX5` 分支，`GPL-2.0-or-later OR MIT`），
`drivers/mtd/parsers/qcom_smem_part.c` 取自基线自带的 ipq806x 4.14 补丁（QCA 原版，未改一行，许可随内核树），
做了整理与注释补充。**候选草稿，未经真机编译验证**，落地前必须与本仓所选基线的
`ipq6018.dtsi` / `ipq6018-cpr-regulator.dtsi` 等逐项核对（见 `docs/troubleshooting.md`）。

## 待办

- 阶段二 DTS：按真机日志补无线相关节点。注意 qca-wifi 与 ath11k 对 DTS 的要求不同 —— 后者要
  WCSS / Q6 远程处理器 / `wifi` 供电与时钟 / `qcom,ath11k-calibration-variant`，而 qca-wifi 主要靠
  `/lib/wifi/qcawifi.sh` 装载模块并读 `/ini` 配置。首个里程碑先看 `wlan0` / `wlan1` 能否出现，
  缺什么按 `dmesg` 补什么。
- 核对 NAND 分区的粗粒度与大分区 MIBIB 一致；`partitions` 节点的 `compatible` 必须始终是
  `qcom,smem`（与解析器 `of_match_table` 逐字一致，改了就是一个分区都不建）。
