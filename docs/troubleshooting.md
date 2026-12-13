# 排障记录

## 一、"编出来没有无线"的四步定位

按顺序查，别跳步——每步都能独立排除一类原因：

1. **驱动是否编入**：`ls /lib/modules/$(uname -r)/ | grep ath11k` 或 `dmesg | grep -i ath11k`。
   若模块在但报 `failed to load firmware`，是第 2 步。
2. **固件与校准**：确认 `/lib/firmware/IPQ6018/hw1.0/` 下有 `firmware-2.bin` 等，且 `board-2.bin` 里的板级条目匹配本机（`ath11k` 的 `qmi-board-id` / `bus` 与 DTS 的 `qcom,ath11k-calibration-variant` 对应）。
3. **DTS 无线节点**：`ipq6018-ax5.dts` 目前**不含** WCSS / Q6 / wifi 节点，属已知缺口（见文件头 TODO）。缺节点时驱动无法 attach 射频。
4. **内存档位**：256MB 机上若不限制 Q6/NSS 预留，可能起不来或起来就 OOM。

## 二、DTS 落地前的核对清单

`overlay/` 里的 DTS 是**候选草稿**，套用前逐项与所选基线核对：

- [ ] `#include` 的 `ipq6018.dtsi`、`ipq6018-cpr-regulator.dtsi` 在基线树内存在且路径一致
- [ ] `qcom,msm-id` 的值与本机 bootloader 期望一致
- [ ] `chosen/bootargs` 是否与基线的镜像配方耦合（本仓草稿把 bootargs 写在 DTS 内）
- [ ] NAND 分区（`qcom,smem-part`）与大分区 MIBIB 一致 —— **不一致会刷成砖**
- [ ] dp1..dp4 的 `reg`、`qcom,phy-mdio-addr`、`label` 与实物口序一致
- [ ] LED / 按键 GPIO 号与实物一致（`gpio29/30/31/32`、`gpio19`）

## 三、常见坑

| 现象 | 可能原因 | 处理 |
| --- | --- | --- |
| 刷完不启动 | DTS 与分区不匹配 / 镜像超尺寸 | 不死 U-Boot 回刷；查 `sizecheck` 警告 |
| 起 LuCI 但无 WAN | switch/dp 端口映射与实物不符 | 核对 `switch_*_bmp` 与 `port@N` |
| 只有 2.4G 没 5G | 5G 那路射频（QCN5052）校准缺失 | 补 `board-2.bin`，核 `calibration-variant` |
| `ath11k` 报 firmware 加载失败 | 固件版本/路径不符 | 换 ath11k-firmware 源到 codelinaro 版本 |
| 编出来内核特别大 | 误开了调试选项 | 查 `.config` 里 KASAN / DEBUG |

## 四、证据留存

每次刷写与启动，保留：

- 串口完整启动日志（从 U-Boot 到登录提示符）
- `cat /proc/mtd`、`cat /proc/cmdline`
- 刷入的镜像名与 `sha256`

---

## 五、内核侧两个硬约束（2026-12-13 复盘）

这两条都是「看着无关、实际会直接卡死编译」的坑，已在仓里修掉，记录现象与判据备查。

**1. 内核 `syncconfig` 交互式提问 → aborted**

- 现象：`scripts/kconfig/conf --syncconfig Kconfig` 打出
  `ARMv4 based platforms (FA526) (ARCH_MULTI_V4) [N/y/?] (NEW) aborted!`，随后
  `make[7]: *** [scripts/kconfig/Makefile:73: syncconfig] Error 1`，一路冒到 `world` 失败；
  `<NEW>` 之后没有第二次提问，说明 stdin 不可交互。
- 根因：目标切到 `ARCH=arm` 后，`ARCH_MULTIPLATFORM`、`ARCH_MULTI_V7`、`CPU_V7`、`VFP`、`NEON`
  这些符号才可见，而通用配置（`target/linux/generic/config-5.4`）与 `target/linux/ipq60xx/config-5.4`
  里都没有它们的值 ⇒ kconfig 只好问。
- 判据：`grep -E "ARCH_MULTI|ARCH_MULTIPLATFORM|CPU_V7|VFP|NEON" target/linux/generic/config-5.4`
  应当**空**（用 `configs/` 里的顶层差量去补是无效的，那是另一层）。
- 修法：写进子目标 `target/linux/ipq60xx/ipq60xx_32/config-default`（本仓 263 行，随 overlay 铺入）。
  合并顺序是 `generic/config-5.4` → `ipq60xx/config-5.4` → `ipq60xx_32/config-default`（后者最后生效）。
- 顺带一条：这份配置把 `CONFIG_VFP` 设为 `y`。本机用户态是**硬浮点**
  （CI 日志里 `--with-float=hard`、`-mfloat-abi=hard`、交叉工具链
  `arm-openwrt-linux-muslgnueabi`），内核必须管理 VFP/NEON 状态；写 `# not set` 会让用户态
  一执行浮点指令就 SIGILL。同时固定 `NEON=y`（`KERNEL_MODE_NEON` 通用配置里已是 `y`）。

**2. 设备树落点与 dtb 登记**

- 现象（预期，尚未在 CI 走到）：镜像阶段取不到 `ipq6018-ax5.dtb`，只出别的板子镜像。
- 根因：本基线的内核是**外部内核树**（`CONFIG_EXTERNAL_KERNEL_TREE` → 仓内 `qca/src/linux-5.4`）。
  OpenWrt 在外部树分支的 `Kernel/Prepare/Default` 只做 `ln -s`，**不调用 `Kernel/Patch`**，
  于是 `target/linux/*/patches-5.4/` 不套用、`target/linux/*/files/` 也不复制进内核树
  （复制动作在 `include/quilt.mk` 的 `Kernel/Patch/Default` 里）。另外 32 位的
  `DTS_DIR` 是 `arch/arm/boot/dts`（内核 `KERNELNAME` 含 `dtbs`，按 `dtb-y` 列表编）。
- 判据：内核树里 `arch/arm/boot/dts/Makefile` 的 `dtb-$(CONFIG_ARCH_QCOM)` 段是否含
  `ipq6018-ax5.dtb`；`arch/arm/boot/dts/ipq6018-ax5.dts`（跳板）与
  `arch/arm64/boot/dts/qcom/ipq6018-ax5.dts`（板级内容）是否都在。
- 修法：两者都铺进 `overlay/qca/src/linux-5.4/...`；dtb 列表那一行由
  `scripts/patch-vendor-tree.sh` 定点登记（幂等、锚点校验、拒绝猜位置）。
- 锚点怎么判：脚本取「第一条同族 `ipq6018-*.dtb` 条目行」，**不要求该行以反斜杠结尾**
  （列表最后一项本来就不带）；在它前面插 `\t<name>.dtb \`，上一行的反斜杠续到新行、
  新行的反斜杠再续到原行，两种位置都合法（已用 `make -f` 解析对照验证）。
- 分支坑：该文件里 `dtb-$(CONFIG_ARCH_QCOM)` 列表出现两次——
  `ifeq ($(CONFIG_IPQ_FLASH_16M_PROFILE),y)` 分支只有 ipq5018 条目，
  我们的 `ipq6018-*.dtb` 在 `else`（大块）分支里。本基线 `target/linux/ipq60xx/config-5.4`
  是 `# CONFIG_IPQ_FLASH_16M_PROFILE is not set`，所以生效的是大块那一份，登记位置正确。
- 实测（2026-12-13，走代理取到基线 `arch/arm/boot/dts/Makefile`，1406 行）：
  插入点第 883 行、diff 只加 1 行、二次运行跳过；`verify-kernel-config.sh` 另有一道
  「dtb 是否真的编出来」的检查（`arch/arm/boot/dts/ipq6018-ax5.dtb`），把登记错分支这类
  问题在 CI 里直接暴露出来。
- 32 位跳板写法（对齐基线自带的 `ipq5018-*.dts`）：
  `#include <arm64/qcom/ipq6018-ax5.dts>` + 同目录 `"ipq6018.dtsi"`；
  `<arm64/...>` 靠内核的 `-I scripts/dtc/include-prefixes` 解析，同目录 `ipq6018.dtsi` 由基线内核树自带。

## 六、第二次云编译复盘（2026-12-13，第二次 CI）

平台族符号补齐后重跑，构建推进得更远，但仍没到镜像阶段。两个新现象都属「上一轮被掩盖」：

**1. `syncconfig` 只报第一个 NEW，别只补一个**

- 现象：这次卡在 `Connection tracking extension for dscp remark target
  (NF_CONNTRACK_DSCPREMARK_EXT) [N/y/?] (NEW) aborted!`，不再是 `ARCH_MULTI_V4`。
- 关键判据：整段 `--syncconfig` 输出里 `(NEW)` **只有 1 处**——`conf` 一遇到未落定符号就立即
  abort，所以**每次只暴露一个**。补一个就重跑一轮，是典型的打地鼠。
- 一次列全的办法：内核目录里跑 `scripts/kconfig/conf --listnewconfig Kconfig`
  （本次已接入 `verify-kernel-config.sh`，会打印 `== 内核符号落定检查（NEW）==` 并列出全部）。
  凡列出的符号，逐条补进 `overlay/target/linux/ipq60xx/ipq60xx_32/config-default` 末尾。
- 为什么这些符号没有值：它们只存在于基线自带的内核树（`qca/src/linux-5.4`，含高通私有补丁），
  `target/linux/generic/config-5.4`（上游 OpenWrt 版）与 `target/linux/ipq60xx/config-5.4`
  都没有对应条目。
- 顺带确认合并链路：`Kernel/Configure/Default` 只把 `generic/config-5.4` → `ipq60xx/config-5.4`
  → `ipq60xx_32/config-default` 三份**内核配置**合并成 `.config.target`（`scripts/kconfig.pl`），
  **不做** `oldconfig`；随后编译时 `make` 才触发 `syncconfig`。所以 .config 不完整就必然 abort。
- 已用基线同款 `kconfig.pl` 实跑验证：补进 `config-default` 的 `# CONFIG_... is not set`
  在两步合并（`+ +` 与 `m+ +`）之后都留在 `.config` 里，注释行被安全跳过、无告警。

**2. 登记脚本丢了可执行位 → 静默跳过（比报错更麻烦）**

- 现象：云端「铺入 overlay」那一步**只打印两行**（`全量铺入…`、`完成…`），
  但 `记录基线指纹` 一步随即 `::warning::内核树 Makefile 里没登记 ipq6018-ax5.dtb`。
  DTS 三个文件都进去了，唯独 `Makefile` 里那一行没加。
- 根因：早前登记调用写成 `[ -x "$SELF_DIR/patch-vendor-tree.sh" ] && "$SELF_DIR/patch-vendor-tree.sh" …`。
  而仓库文件经 **GitHub 网页上传 / 某些检出方式**推送时会**丢可执行位**，
  `-x` 判定为假 ⇒ 整段登记被静默跳过（不报错，最容易漏看）。
- 本地已复现：把脚本 `chmod -x` 后跑 `apply-overlays.sh`，输出与云端一字不差。
- 修法：改按 `-f`（存在性）判定，并用 `bash "$SELF_DIR/patch-vendor-tree.sh"` 显式解释执行；
  另在工作流里加 `chmod +x scripts/*.sh 2>/dev/null || true` 兜底。
  凡是仓内脚本互相调用，一律别依赖可执行位。

## 七、阶段一刷机后的启动卡点（2026-12-13，真机串口）

`factory.ubi` 刷进去了、UBI 卷也挂上了，但 U-Boot 不进内核、掉回命令行。

**现象**

- `ubi0: attached mtd1 … user volume: 3`——kernel / ubi_rootfs / rootfs_data 三卷都在，卷名也对；
- `Read 0 bytes from volume kernel to 44000000`，紧接 `No size specified -> Using max size (3936256)`；
- `Config not available`，随后回到 `IPQ6018#`。

**别被 `Read 0 bytes` 骗了：它不是「读到 0 字节」**

- U-Boot 的 `ubi read` **先按请求长度回显**一句 `Read %lld bytes from volume %s to %lx`，没给长度就回显 0；
  真正的长度由随后那句 `No size specified -> Using max size (%lld)` 给出（`common/cmd_ubi.c` 的
  `ubi_volume_read`，参数是 `vol->used_bytes`）。所以本机 `kernel` 卷有 **3936256** 字节，
  **卷里有内容**，「kernel 卷是空的」这个方向从一开始就排除了。
- 手动 `ubi read 0x44000000 kernel` 报 `Volume kernel not found!` 是**操作顺序**造成的：前一步
  `ubi part rootfs` 已经把 UBI 卸掉了（本机分区名是 `fs`，不是 `rootfs`；正确是 `ubi part fs`），
  卸下之后再找卷必然找不到。这不是卷的问题。

**根因：FIT 的 configuration 节点名**

- 真卡点是 `Config not available`：U-Boot（高通那套 `config_select`）按**板名**去挑 FIT 的
  `/configurations` 节点，挑不到就打印这句并停住（不是 `default` 回退那条路径）。
- 基线自带 `scripts/mkits.sh` 把 `-c` 解析进 `CONFIGDEF` 后**从未使用**（`c ) CONFIGDEF=$OPTARG;;`
  之后没有任何引用），于是 `include/image.mk` 里
  `-c $(if $(DEVICE_DTS_CONFIG),…,"config@1")` 传的配置名**全部落空**，FIT 里只剩 `config@1`。
- 修法：本仓 overlay 覆盖一份 `scripts/mkits.sh`，在 for 循环里补一行
  `[ -n "$CONFIGDEF" ] && CONFIG_ID="${CONFIGDEF#config@}"`（与参考工程 `xmb505/ax5-32bit-wrt`
  的同名补丁一致）。这样 `-c "config@cp03-c1"` 生效，镜像里出现
  `/configurations/config@cp03-c1` 且 `default` 指向它。
- 判据：`grep -a 'config@cp03-c1' <build_dir>/…/fit-ax5-nand.itb` 命中；
  `verify-kernel-config.sh` 已加「FIT 配置节点名」一项自动校验（`itb` 优先，无则看 `its`；
  两者都没到就 `[skip]`）。

**还差一步真机确认**

- 目标是 `cp03-c1`——这是沿用参考工程的值，**尚未在真机上验证过**。若重刷后仍报
  `Config not available`，就把**原厂能用固件**的配置节点名对齐：刷回原固件后，在它的 U-Boot 命令行里
  `ubi part fs` → `ubi read 0x44000000 kernel` → `fdt print /configurations`，把输出的配置节点名发回来，
  改 `overlay/target/linux/ipq60xx/image/Makefile` 里的 `-c` 一处字符串即可。

## 八、第三次云编译复盘：镜像阶段 Permission denied（2026-12-13，第三次 CI）

这一轮前面全过了，卡在**最后一步**——生成 FIT 时执行 `scripts/mkits.sh` 被拒。

**现象**

- 时间线：15:40 起构建，16:04:09 在 `make -C image compile install` 阶段失败，`exit code 2`。
- 结尾几行：
  `.../qsdk-ax5-src/scripts/mkits.sh -D ipq6018-ax5 … -c "config@1" …`
  → `bash: line 1: .../qsdk-ax5-src/scripts/mkits.sh: Permission denied`
  → `make[5]: *** [Makefile:142: kernel_prepare] Error 126` → 一路冒到 `world` 失败。
- 这不是「编译挂了」：内核、`zImage`/`Image`/`Image.gz`/`Image.lzma` 都编出来了，
  `ipq6018-ax5.dtb` 也编出来了，`verify-kernel-config.sh` 里内核符号落定（NEW）、ARM 平台族、
  设备树登记全 `[OK]`。只差生成 FIT 这一跳。

**根因：又是可执行位丢失，这次是 `scripts/mkits.sh`**

- `include/image.mk` 的 `Image/BuildKernel/MkFIT` 宏是**直接以路径执行**脚本
  （`$(TOPDIR)/scripts/mkits.sh …`），不做解释器回退，所以该文件必须带 `+x`。
- 本仓 overlay 覆盖了一份 `scripts/mkits.sh`（让 `-c` 生效，见第七节），
  `apply-overlays.sh` 用 `rsync -a` 铺进源码树——`rsync -a` 保留源权限，而 overlay 源文件经
  **网页上传 / 某些检出方式**推到 GitHub 后丢掉 `+x`，铺进树里就是 644 ⇒ 执行被拒。
- 之前工作流里的 `chmod +x scripts/*.sh` 只覆盖**仓库根**的 `scripts/`，管不到 overlay 下、
  更管不到铺进源码树后的 `<树>/scripts/mkits.sh`。

**修法（本仓已改）**

- `apply-overlays.sh` 铺入后，遍历 overlay 下所有 `*.sh`，按目标树内**是否存在**补 `chmod +x`
  （不依赖 overlay 源权限位）；日志里会打印 `补执行位：scripts/mkits.sh`。
- 工作流「铺入 overlay」一步的兜底 chmod 扩到 `overlay/scripts/*.sh`，并在铺完后对
  `$QS/scripts/mkits.sh` 再显式补一次。
- `build.sh` 在 `cd "$TREE"` 后对缺 `+x` 的 `scripts/mkits.sh` 再兜一次（防手工跳步）。
- `build.yml` 自检新增一条：断言 `apply-overlays.sh` 含补位逻辑、`overlay/scripts/mkits.sh` 存在，防回归。

**判据**

- 本地：`bash scripts/apply-overlays.sh --tree <源码树>` 后，`test -x <树>/scripts/mkits.sh` 为真。
- 云端：日志里出现 `补执行位：scripts/mkits.sh`；不再出现 `Permission denied / Error 126`。

**注**：即便用 `git push`（本地已 `chmod +x`），git 会把 755 记成 mode `100755`、检出即带 `+x`；
但网页上传 / 拖拽会丢，所以流程兜底不能省。

## 九、第四次真机串口：进内核后完全静默（2026-12-14，ttyMSM0 驱动缺失）

第三次云编译通过、产物收窄为仅 AX5 后，`factory.ubi` 刷机启动，U-Boot 这一侧**全部成功**，
问题第一次落到「跳进内核之后」。

**现象（串口）**

- UBI 正常：`attached mtd1`、72 MiB、3 个用户卷；从 `kernel` 卷读出 **3936256 字节**。
- FIT 正常：`Using 'config@cp03-c1' configuration`，kernel@1 + fdt@cp03-c1（**ipq6018-ax5.dtb**，
  56758 字节）crc32/sha1 校验 OK；解压 OK、设备树装载 OK。
- 打完 `Starting kernel ...` 之后**再无任何字符**，串口静默。

**先排除两个误判**

- 上一轮怀疑的 `Read 0 bytes from volume kernel` **不是读到空**：那是 U-Boot `ubi read` 在未给长度时
  的前置回显，真正长度看紧随的 `Using max size (3936256)`；卷有内容。
- `Config not available` 已随 `config@cp03-c1` 修复消失，本轮 FIT 配置选择成功。

**根因：32 位内核配置里一个串口驱动都没开**

- 设备树 `chosen` 写的是 `console=ttyMSM0,115200n8`、`stdout-path="serial0:115200n8"`，
  串口硬件是 **BLSP1 UART3**，`compatible = qcom,msm-uartdm`。
- 但 32 位 `ipq60xx_32/config-default`（照抄厂商配置）里没有任何串口驱动符号：
  没有 `SERIAL_MSM`、`SERIAL_CORE`，反而显式 `# CONFIG_SERIAL_QCOM_GENI is not set`，
  也没有 `TTY`/`VT`。UARTDM 对应的是老的 **msm_serial**，不是 GENI。
- 没有驱动 ⇒ `ttyMSM0` 注册不出来 ⇒ `console=ttyMSM0` 找不到设备 ⇒ 内核在正常运行，
  但日志一个字都出不到这个串口。属「console 没挂上」而非「内核崩了」。

**5.4 内核里的准确符号（已核对 Kconfig v5.4.213）**

- `CONFIG_SERIAL_MSM=y`：`drivers/tty/serial/msm_serial.c`，`depends on ARCH_QCOM`，
  `select SERIAL_CORE`，匹配 `qcom,msm-uartdm`/`qcom,msm-uart`，注册名 `ttyMSM`。
- `CONFIG_SERIAL_MSM_CONSOLE=y`：`depends on SERIAL_MSM=y`，`select SERIAL_CORE_CONSOLE`
  和 `SERIAL_EARLYCON` —— 开它 `console=ttyMSM0` 才生效，并顺带 earlycon（解压后尽早有输出）。
- 依赖前提：`CONFIG_ARCH_QCOM=y`（本文件原先没有该符号，需显式置 y）。
- 另补 `SERIAL_CORE`/`SERIAL_CORE_CONSOLE`/`TTY`/`VT`/`VT_CONSOLE` 基本支撑。
- **不要**加 `SERIAL_OF_PLATFORM`：那是 8250 端口 DT 枚举专用（`depends SERIAL_8250`），
  msm_serial 自带 OF 匹配表。

**验证（本地，无需编译器）**

- 用基线 `scripts/kconfig.pl` 按真实合并链 generic `config-5.4` → target `config-5.4`
  → `ipq60xx_32/config-default` 实跑合并：最终配置中 `ARCH_QCOM`、`SERIAL_MSM`、
  `SERIAL_MSM_CONSOLE`、`SERIAL_CORE(_CONSOLE)`、`SERIAL_EARLYCON`、`TTY`、`VT`、`VT_CONSOLE`
  全部为 `=y`，且每个符号只有一行、未被上游 not set 压掉；`ARCH_MULTI_V7/CPU_V7/VFP/NEON` 仍为 y。
- `verify-kernel-config.sh` 新增「32 位串口 console」一节，逐项核对上述符号，CI 可直接 FAIL 暴露回归。

**判据**

- 云端：构建后校验新增 8 项串口/TTY 符号全 `[OK]`。
- 真机：重刷后 `Starting kernel ...` 之下应出现内核解压缩与启动日志（`Booting Linux on physical CPU`、
  `Serial: ... msm_serial`、`console [ttyMSM0] enabled`），不再静默。

**仍未覆盖**

- 串口一旦有输出，可能再暴露下一层卡点（根文件系统挂载、switch/EDMA probe 等），需据新日志继续。
- 阶段二 ath11k 无线、`board-2.bin`、WCSS/Q6 节点、内存档位仍未做。
