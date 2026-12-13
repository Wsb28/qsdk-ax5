# overlay/

对基线的**整文件覆盖**。`scripts/apply-overlays.sh` 会把本目录按同名路径 `rsync` 进源码树，
铺完再调用 `scripts/patch-vendor-tree.sh` 做内核树里的定点登记。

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

## 当前内容（阶段一）

| 文件 | 类型 | 说明 |
| --- | --- | --- |
| `qca/src/linux-5.4/arch/arm64/boot/dts/qcom/ipq6018-ax5.dts` | 新增 | AX5 主设备树：以太网 1WAN+3LAN、QCA8075 PHY、pinctrl、NAND、USB3。32 位构建也用它。 |
| `qca/src/linux-5.4/arch/arm64/boot/dts/qcom/ipq6000-xiaomi.dtsi` | 新增 | 小米私有 LED / 按键 / aliases（MAC 指向）/ NAND 分区。 |
| `qca/src/linux-5.4/arch/arm/boot/dts/ipq6018-ax5.dts` | 新增 | 32 位（`ARCH=arm`）跳板：`#include <arm64/qcom/ipq6018-ax5.dts>` + 同目录 `ipq6018.dtsi`。写法对齐基线自带的 32 位跳板。 |
| `target/linux/ipq60xx/ipq60xx_32/config-default` | **覆盖** | 32 位内核配置：补齐 `ARCH_MULTIPLATFORM`/`ARCH_MULTI_V7`/`CPU_V7`/`VFP`/`NEON` 等「arm 侧才可见、通用配置里没有值」的符号，否则内核 `syncconfig` 会交互式提问并中止。 |
| `target/linux/ipq60xx/image/ubinize-ipq60xx_32.cfg` | 新增 | UBI 卷布局：`kernel` / `ubi_rootfs` / `rootfs_data`(autoresize)。 |
| `target/linux/ipq60xx/image/Makefile` | **覆盖** | 比基线多 11 行：为 AX5 生成 `fit-ax5-nand.itb` 与 `*-squashfs-factory.ubi`。 |
| `scripts/mkits.sh` | **覆盖** | 比基线多一行：让 `-c` 生效，FIT 的 configuration 节点名成为 `config@cp03-c1`。基线把 `-c` 解析进 `CONFIGDEF` 后从未使用，`include/image.mk` 传的配置名全落空、只剩 `config@1`；红米 AX5 的 U-Boot（高通 `config_select`）按板名挑 `/configurations` 节点，挑不到就报 `Config not available` 停在命令行。详见 `docs/troubleshooting.md` 第七节。 |

配套的定点登记（`scripts/patch-vendor-tree.sh`）：把 `ipq6018-ax5.dtb` 加进内核树
`arch/arm/boot/dts/Makefile` 的 `dtb-$(CONFIG_ARCH_QCOM)` 列表。32 位构建的 `KERNELNAME`
含 `dtbs`，设备树由内核按该列表编进 `DTS_DIR`(=`arch/arm/boot/dts`)，镜像配方再从那里取 dtb。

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

## 来源

DTS 与 dtsi 参考自 `xmb505/ax5-32bit-wrt`（`Redmi-AX5` 分支，`GPL-2.0-or-later OR MIT`），
做了整理与注释补充。**候选草稿，未经真机编译验证**，落地前必须与本仓所选基线的
`ipq6018.dtsi` / `ipq6018-cpr-regulator.dtsi` 等逐项核对（见 `docs/troubleshooting.md`）。

## 待办

- 阶段二在 DTS 里补 ath11k 无线相关节点（WCSS / Q6 远程处理器 / `wifi` / 供电与时钟 / `qcom,ath11k-calibration-variant`）。
- 核对 NAND 分区定义是否与大分区 MIBIB 完全一致。
