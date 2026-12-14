#!/usr/bin/env bash
# verify-kernel-config.sh —— 校验 32 位内核配置与设备树登记是否按预期生效
#
# 在源码树完成一次编译后运行：定位 build_dir 下 ipq60xx_32 的内核源码目录，
# 逐项核对 ARM 平台族 / 浮点 / 设备树相关选项，并确认 AX5 设备树已进内核树、
# 已登记进 arch/arm/boot/dts/Makefile 的 dtb 列表、dtb 是否真的编出来。
#
# 背景：QSDK 空 defconfig 下 ARCH=arm 侧的平台族符号（ARCH_MULTIPLATFORM、
# ARCH_MULTI_V7、CPU_V7、VFP、NEON…）在通用配置里没有值，内核 syncconfig 会
# 逐条交互式提问（日志里表现为「… (NEW) aborted!」）。这些值由
# target/linux/ipq60xx/ipq60xx_32/config-default 提供，本脚本就是核对它生效。
#
# 用法：
#   ./scripts/verify-kernel-config.sh --tree ../qsdk
# 退出码：0 = 通过；1 = 与预期不符
set -euo pipefail

TREE=""

log() { printf '[verify-kernel-config] %s\n' "$*" >&2; }
die() { printf '[verify-kernel-config][ERROR] %s\n' "$*" >&2; exit 1; }

usage() {
	cat >&2 <<'EOF'
用法: verify-kernel-config.sh --tree <源码树> [--subtarget NAME]
  --tree DIR       基线源码树（必填）
  --subtarget N    子目标名（默认 ipq60xx_32）
  -h, --help       显示本帮助
EOF
	exit 0
}

SUBTARGET="ipq60xx_32"
while [ $# -gt 0 ]; do
	case "$1" in
		--tree)      TREE="$2"; shift 2 ;;
		--subtarget) SUBTARGET="$2"; shift 2 ;;
		-h|--help)   usage ;;
		*) die "未知参数：$1（-h 查看用法）" ;;
	esac
done
[ -n "$TREE" ] || die "必须用 --tree 指定源码树"
[ -d "$TREE" ] || die "源码树不存在：$TREE"
# 归一成绝对路径：NEW 检查要切到内核目录里执行 conf，相对路径切目录后会失效。
TREE="$(cd "$TREE" && pwd)"

KD=""
for d in "$TREE"/build_dir/target-*/linux-ipq60xx_${SUBTARGET}/linux-*; do
	[ -d "$d" ] || continue
	KD="$d"
	break
done
if [ -z "$KD" ]; then
	log "尚未走到内核配置阶段（构建早期即失败），跳过校验"
	exit 0
fi

if [ ! -f "$KD/.config" ]; then
	die "内核 .config 未生成（$KD）——配置阶段未完成；多半是 kconfig 交互式提问被中止，请看构建日志尾部的「(NEW)」提问"
fi

FAIL=0

# --- 诊断：一次列全内核 Kconfig 里「未在 .config 中落定」的 NEW 符号 ---
# 内核 syncconfig 遇到 NEW 会立刻 "(NEW) aborted!"，且只暴露第一个，容易打地鼠。
# 这里不解析某个子命令的输出格式（格式随版本变、也易漏），改用「集合差」：
#   复制 .config 到临时文件 → 用 KCONFIG_CONFIG 指向它跑 conf --olddefconfig
#   → 它把所有 NEW 符号按默认值写进临时文件 → 与原 .config 做符号集合差，
#   差出来的就是「未落定」全集。全程不动真正的 .config。
# 正常构建在 Kernel/Configure 里已由 scripts/patch-kernel-config-stage.sh 注入
# 一步同样的 olddefconfig，所以这里理应为空；非空即说明注入没生效。
CONF_BIN=""
for c in "$KD/scripts/kconfig/conf" "$TREE"/qca/src/linux-*/scripts/kconfig/conf; do
	[ -x "$c" ] || continue
	CONF_BIN="$c"
	break
done

syms_of() {
	awk '
		/^# CONFIG_[A-Za-z0-9_]+ is not set/ { sub(/^# /,""); sub(/ is not set.*/,""); print; next }
		/^CONFIG_[A-Za-z0-9_]+=/            { sub(/=.*/,""); print }
	' "$1" | LC_ALL=C sort -u
}

echo "== 内核符号落定检查（NEW） =="
if [ -n "$CONF_BIN" ]; then
	TMPCONF="$(mktemp)"
	cp -f "$KD/.config" "$TMPCONF"
	( cd "$KD" && KCONFIG_CONFIG="$TMPCONF" ARCH="${KERNEL_ARCH:-arm}" "$CONF_BIN" --olddefconfig Kconfig ) >/dev/null 2>&1 || true
	NEW_LIST="$(comm -13 <(syms_of "$KD/.config") <(syms_of "$TMPCONF") || true)"
	rm -f "$TMPCONF"
	if [ -n "$NEW_LIST" ]; then
		printf '  [FAIL] 仍有 %s 个符号未落定（内核 syncconfig 会以 (NEW) 中止）\n' "$(printf '%s\n' "$NEW_LIST" | grep -c . || true)"
		printf '%s\n' "$NEW_LIST" | sed 's/^/         /'
		printf '         处理：确认 scripts/patch-kernel-config-stage.sh 已注入，或把上面符号补进 config-default\n'
		FAIL=1
	else
		printf '  [OK]   内核符号已全部落定（无 NEW）\n'
	fi
else
	printf '  [skip] 未找到 scripts/kconfig/conf，跳过 NEW 检查\n'
fi

echo "== 内核配置阶段注入（NEW 符号自动落定） =="
if grep -qF '[qsdk-ax5] 内核 NEW 符号自动落定' "$TREE/include/kernel-defaults.mk" 2>/dev/null; then
	printf '  [OK]   include/kernel-defaults.mk 已含 NEW 符号自动落定\n'
else
	printf '  [FAIL] include/kernel-defaults.mk 未含 NEW 符号自动落定（跑 scripts/patch-kernel-config-stage.sh）\n'
	FAIL=1
fi

check_on() {
	local sym="$1" why="$2"
	if grep -qx "CONFIG_${sym}=y" "$KD/.config"; then
		printf '  [OK]   %-34s %s\n' "CONFIG_${sym}=y" "$why"
	else
		printf '  [FAIL] %-34s %s\n' "CONFIG_${sym}=y 缺失" "$why"
		FAIL=1
	fi
}

log "内核配置：$KD/.config"
echo "== ARM 平台族（config-default 负责） =="
check_on ARCH_MULTIPLATFORM "32 位多平台前提，ARCH_QCOM 依赖它"
check_on ARCH_MULTI_V7       "按 ARMv7 平台族编译"
check_on CPU_V7              "Cortex-A7 内核"
check_on VFP                 "硬浮点用户态必须由内核管理 VFP"
check_on NEON                "neon-vfpv4 用户态需要内核 NEON 支持"
check_on HAVE_ARM_ARCH_TIMER "32 位不能丢架构定时器，丢了就在 console 之前静默卡死"
check_on ARM_ARCH_TIMER      "arm,armv8-timer 的驱动开关，由 HAVE_ARM_ARCH_TIMER select"
check_on GENERIC_CLOCKEVENTS "时钟事件框架，HAVE_ARM_ARCH_TIMER 亦 select 它"
check_on ARM_PSCI            "DT 用 enable-method=psci / arm,psci-1.0，缺它只剩单核"
echo "== 通用/目标配置应已带上的项 =="
check_on USE_OF              "设备树启动"
check_on SMP                 "4 核 SMP"
check_on AEABI               "EABI"
check_on MMU                 "MMU"

echo "== 32 位串口 console（ttyMSM0，BLSP1 UART3 / qcom,msm-uartdm） =="
# 这些符号由 target/linux/ipq60xx/config-5.4 与 generic/config-5.4 提供，本仓不重复写。
# 注意：不要校验 CONFIG_VT —— 通用配置是 # CONFIG_VT is not set，串口 console 并不需要
# VT，把它打开反而会展开 VT 子菜单、引出 CONSOLE_TRANSLATIONS 这个 (NEW) 符号。
check_on ARCH_QCOM           "SERIAL_MSM 的硬依赖（目标配置提供）"
check_on SERIAL_MSM          "UARTDM 驱动，匹配 qcom,msm-uartdm，注册 ttyMSM"
check_on SERIAL_MSM_CONSOLE  "console=ttyMSM0 生效，连带 earlycon"
check_on SERIAL_CORE         "串口核心层"
check_on SERIAL_CORE_CONSOLE "串口 console 支撑"
check_on SERIAL_EARLYCON     "earlycon 支撑"
check_on TTY                 "TTY 层（通用配置提供）"

echo "== 根挂载（SMEM 分区表 -> UBI attach -> squashfs -> 按卷名挂根） =="
# 真机日志实证卡点（2026-12-14 11:54）：NAND 整片识别正常，但没有「Creating N MTD
# partitions」；ubi.mtd=1 -> cannot open mtd 1, error -19（无 mtd1），
# ubi.mtd=rootfs -> error -2，最后 Waiting for root device。根因是 32 位内核没编
# CONFIG_MTD_QCOMSMEM_PARTS（qcom,smem-part 分区解析器），不是分区名问题。
# 打开它 -> 读 SMEM 分区表 -> 建出 rootfs 等标准分区 -> UBI 才能 attach。
# QCOM_SMEM / QCOM_SCM 由 select 自动带上，这里一并硬校验，防被别处关掉。
check_on MTD_QCOMSMEM_PARTS "qcom,smem-part 解析器；缺它只认整片 NAND、不建分区"
check_on QCOM_SMEM           "MTD_QCOMSMEM_PARTS 的硬依赖（读共享内存分区表）"
check_on QCOM_SCM            "QCOM_SMEM 的硬依赖（安全调用通道）"
check_on MTD_UBI             "UBI 卷（kernel / ubi_rootfs / rootfs_data）"
check_on SQUASHFS            "rootfstype=squashfs 的解压器"

echo "== 设备树登记 =="
MK=""
for d in "$TREE"/qca/src/linux-*; do
	[ -f "$d/arch/arm/boot/dts/Makefile" ] || continue
	MK="$d/arch/arm/boot/dts/Makefile"
	KTREE="$d"
	break
done
if [ -z "$MK" ]; then
	printf '  [FAIL] 找不到内核树的 arch/arm/boot/dts/Makefile\n'
	FAIL=1
else
	if grep -qE "^[[:space:]]*ipq6018-ax5\.dtb[[:space:]]*\\\\[[:space:]]*$" "$MK"; then
		printf '  [OK]   %s 已登记 ipq6018-ax5.dtb\n' "${MK#"$TREE"/}"
	else
		printf '  [FAIL] %s 未登记 ipq6018-ax5.dtb（跑 scripts/patch-vendor-tree.sh）\n' "${MK#"$TREE"/}"
		FAIL=1
	fi
	for f in \
		"arch/arm/boot/dts/ipq6018-ax5.dts" \
		"arch/arm64/boot/dts/qcom/ipq6018-ax5.dts" \
		"arch/arm64/boot/dts/qcom/ipq6000-xiaomi.dtsi" ; do
		if [ -f "$KTREE/$f" ]; then
			printf '  [OK]   %s\n' "$f"
		else
			printf '  [FAIL] 缺 %s（overlay 未铺进去？）\n' "$f"
			FAIL=1
		fi
	done
	# bootargs 断言（真机日志：缺 MTD_QCOMSMEM_PARTS 时无任何分区，ubi.mtd=1 报 -19、
	# ubi.mtd=rootfs 报 -2）。解析器打开后 UBI 分区名是标准 rootfs，必须写 ubi.mtd=rootfs。
	# 只匹配真正的属性赋值（bootargs = "..." 或 bootargs-append = "..."），注释里出现
	# ubiblock0_1 这个词（用于说明"不要再用"）不算数，避免误报。
	BOOTARGS_DTS="$KTREE/arch/arm64/boot/dts/qcom/ipq6018-ax5.dts"
	if [ -f "$BOOTARGS_DTS" ]; then
		if grep -qE 'bootargs(-append)?[[:space:]]*=[[:space:]]*"[^"]*ubiblock0_1' "$BOOTARGS_DTS"; then
			printf '  [FAIL] bootargs 仍把根设备写成 /dev/ubiblock0_1，应回到 mtd:ubi_rootfs\n'
			FAIL=1
		elif grep -qE 'bootargs[[:space:]]*=[[:space:]]*"[^"]*ubi\.mtd=rootfs' "$BOOTARGS_DTS"; then
			printf '  [OK]   bootargs 用 ubi.mtd=rootfs（SMEM 分区表的标准 UBI 分区名）\n'
		else
			printf '  [FAIL] 主 bootargs 缺 ubi.mtd=rootfs，内核将无法 attach UBI 分区\n'
			FAIL=1
		fi
	fi
	if [ -f "$KTREE/arch/arm/boot/Image" ] || [ -f "$KTREE/arch/arm/boot/zImage" ]; then
		if [ -f "$KTREE/arch/arm/boot/dts/ipq6018-ax5.dtb" ]; then
			printf '  [OK]   arch/arm/boot/dts/ipq6018-ax5.dtb 已编出\n'
		else
			printf '  [FAIL] 内核已编到 arch/arm/boot/，但没有 ipq6018-ax5.dtb\n'
			FAIL=1
		fi
	fi
fi

echo "== FIT 配置节点名（U-Boot 挑 configuration 用） =="
FITSRC=""
for f in "$TREE"/build_dir/target-*/linux-ipq60xx_${SUBTARGET}/fit-*-nand.itb; do
	[ -f "$f" ] || continue
	FITSRC="$f"
	break
done
if [ -z "$FITSRC" ]; then
	for f in "$TREE"/build_dir/target-*/linux-ipq60xx_${SUBTARGET}/fit-*-nand.its; do
		[ -f "$f" ] || continue
		FITSRC="$f"
		break
	done
fi
if [ -z "$FITSRC" ]; then
	printf '  [skip] 未找到 fit-*-nand.itb/.its（镜像配方可能还没跑到）\n'
elif grep -qa 'config@cp03-c1' "$FITSRC"; then
	printf '  [OK]   %s 含 config@cp03-c1\n' "${FITSRC#"$TREE"/}"
else
	printf '  [FAIL] %s 不含 config@cp03-c1（overlay/scripts/mkits.sh 的 -c 没生效？）\n' "${FITSRC#"$TREE"/}"
	FAIL=1
fi

if [ "$FAIL" -ne 0 ]; then
	die "校验未通过（见上面的 [FAIL]）"
fi
log "校验通过"
