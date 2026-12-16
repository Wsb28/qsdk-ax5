#!/usr/bin/env bash
# patch-vendor-tree.sh —— 对「基线仓自带的内核源码树」做定点、幂等的小改动
#
# 为什么需要它：本基线把内核做成「外部内核树」。target/linux/ipq60xx/Makefile 里
# CONFIG_EXTERNAL_KERNEL_TREE 指向 qca/src/linux-5.4；OpenWrt 在这种模式下
# （include/kernel-defaults.mk 的 Kernel/Prepare/Default）只做 ln -s，
# 不调用 Kernel/Patch，于是：
#   * target/linux/*/patches-*/ 下的补丁不会被套用；
#   * target/linux/*/files/ 下的文件也不会被复制进内核树。
# 因此改内核树里「已存在的文件」只有两条路：整份覆盖走 overlay/，
# 单点登记走本脚本（可校验、可重复执行、不改基线仓本身）。
#
# 本脚本做四件定点改动，都幂等、锚点缺失即报错，不做猜测式插入：
#
#   1) AX5 设备树：把 ipq6018-ax5.dtb 登记进内核树
#      arch/arm/boot/dts/Makefile 的 dtb-$(CONFIG_ARCH_QCOM) 列表。
#      该文件里这段列表被 ifeq ($(CONFIG_IPQ_FLASH_16M_PROFILE),y) / else 分成两支；
#      锚点取「第一条 ipq6018-*.dtb 条目」，因此插入点必然落在 else 支（普通档，
#      与其余 ipq6018 设备树同一个条件），不会误插进 16M 档那一小段里。
#      32 位构建的 KERNELNAME 含 dtbs，设备树由内核按该列表编进 DTS_DIR
#      （= arch/arm/boot/dts），镜像配方再从 DTS_DIR 取 dtb；不登记就没有 AX5 的 dtb。
#
#   2) SMEM 分区解析器：把 overlay 铺进来的
#      drivers/mtd/parsers/qcom_smem_part.c 接进内核树的
#      drivers/mtd/parsers/{Kconfig,Makefile}（符号 CONFIG_MTD_QCOM_SMEM_PARTS）。
#      这棵 5.4 内核树里原本没有 SMEM 分区解析器，设备树 partitions 节点的
#      compatible 谁都匹配不上，结果就是「整片 NAND 认得出、一个 MTD 分区也不建」，
#      UBI 无从 attach、卡在 Waiting for root device（真机日志实证，见 docs/troubleshooting.md）。
#      注意：只铺源文件而不登记 Kconfig/Makefile，等于没编进去 —— 这正是上一轮踩的坑。
#
#   3) PCIe 符号导出：把内核树 pcie-qcom.c 里 static 的 qcom_pcie_set_link_speed
#      提升为全局并补一个 pcie_set_link_width，供树外 ipq_cnss2.ko 解析符号。
#
#   4) 宿主 GCC 适配：清掉基线树里「当前宿主 gcc 不认识」的 -Wno-error= 选项。
#      xmb505 树的 package/libs/libjson-c/Makefile 无条件写了
#      -Wno-error=calloc-transposed-args（GCC 14 才有的警告名）；GCC 11/12/13 对
#      「未知警告名的 -Wno-error=」不是警告而是致命错误，json-c 的 host 版 configure
#      会直接判「C compiler cannot create executables」，全量构建在宿主包阶段就断掉。
#      只删宿主 gcc 明确不认识的选项，认识的（如 GCC 14 上）原样保留。
#
# 用法：
#   ./scripts/patch-vendor-tree.sh --tree ../qsdk
#   ./scripts/patch-vendor-tree.sh --tree ../qsdk --dry-run
#   ./scripts/patch-vendor-tree.sh --tree ../qsdk --kernel-dir ../qsdk/qca/src/linux-5.4
set -euo pipefail

TREE=""
DRY_RUN="0"
KERNEL_DIR=""

DTB_NAME="ipq6018-ax5"
SMEM_SYM="MTD_QCOM_SMEM_PARTS"
SMEM_OBJ="qcom_smem_part.o"
SMEM_SRC="qcom_smem_part.c"

log()  { printf '[patch-vendor-tree] %s\n' "$*" >&2; }
die()  { printf '[patch-vendor-tree][ERROR] %s\n' "$*" >&2; exit 1; }

usage() {
	cat >&2 <<'EOF'
用法: patch-vendor-tree.sh --tree <源码树> [选项]
  --tree DIR        基线源码树（必填）
  --kernel-dir DIR  直接指定内核树（默认自动探测 <树>/qca/src/linux-*）
  --dry-run         只显示将发生的改动，不落盘
  -h, --help        显示本帮助
EOF
	exit 0
}

while [ $# -gt 0 ]; do
	case "$1" in
		--tree)       TREE="$2"; shift 2 ;;
		--kernel-dir) KERNEL_DIR="$2"; shift 2 ;;
		--dry-run)    DRY_RUN="1"; shift ;;
		-h|--help)    usage ;;
		*) die "未知参数：$1（-h 查看用法）" ;;
	esac
done

[ -n "$TREE" ] || die "必须用 --tree 指定源码树"
[ -d "$TREE" ] || die "源码树不存在：$TREE"

if [ -z "$KERNEL_DIR" ]; then
	for d in "$TREE"/qca/src/linux-*; do
		[ -d "$d" ] || continue
		KERNEL_DIR="$d"
		break
	done
fi
[ -n "$KERNEL_DIR" ] || die "在 $TREE/qca/src/ 下找不到内核树（linux-*），请用 --kernel-dir 指定"
[ -d "$KERNEL_DIR" ] || die "内核树不存在：$KERNEL_DIR"
log "内核树：$KERNEL_DIR"

MK="$KERNEL_DIR/arch/arm/boot/dts/Makefile"
[ -f "$MK" ] || die "缺少 $MK（该基线不像 QSDK 内核树？）"

# 临时目录统一管理：中途 die 也不会在 /tmp 留垃圾。
TMPDIR_P="$(mktemp -d)"
cleanup() { if [ -n "$TMPDIR_P" ]; then rm -rf "$TMPDIR_P"; fi; }
trap cleanup EXIT

# 行数一律用 awk 的 NR 数：它把「末行没有换行符」也算一行，断言比 wc -l 稳。
line_count() { awk 'END { print NR }' "$1"; }

# ============================================================
# 任务 1：AX5 设备树登记
# ============================================================
register_ax5_dtb() {
	# --- 已经登记过就跳过（幂等）---
	# 行尾的反斜杠用「字符串比较」判断，不写进正则：转义层数太多，容易写出错的正则。
	if awk -v name="$DTB_NAME" '
		function strip(l,   c) {
			sub(/[[:space:]]+$/, "", l)
			c = substr(l, length(l), 1)
			if (c == "\\") { l = substr(l, 1, length(l) - 1); sub(/[[:space:]]+$/, "", l) }
			return l
		}
		strip($0) ~ ("^[[:space:]]*" name "[.]dtb$") { hit = 1 }
		END { exit(hit ? 0 : 1) }
	' "$MK"; then
		log "已登记 ${DTB_NAME}.dtb，跳过"
		return 0
	fi

	# --- 找插入点：第一条同族 ipq6018-*.dtb 条目行，并把所属的 dtb-$(CONFIG_xxx) 块头一起取出 ---
	# 注意：不要求该行「以反斜杠结尾」——列表最后一项本来就不带反斜杠。在任意一条列表项前
	# 插入「\<TAB><name>.dtb \」都是合法的：上一行的反斜杠续到新行，新行的反斜杠再续到原行。
	# 只接受「缩进 + ipq6018-*.dtb（可带行尾反斜杠）」这种普通条目行，注释行（# 开头）不会命中。
	local PREFIX ANCHOR ANCHOR_LINE ANCHOR_BLOCK BEFORE AFTER
	PREFIX="${DTB_NAME%-ax5}-"
	ANCHOR="$(awk -v prefix="$PREFIX" '
		function strip(l,   c) {
			sub(/[[:space:]]+$/, "", l)
			c = substr(l, length(l), 1)
			if (c == "\\") { l = substr(l, 1, length(l) - 1); sub(/[[:space:]]+$/, "", l) }
			return l
		}
		/^dtb-[$][(]CONFIG_[A-Za-z0-9_]+[)]/ { block = $0 }
		!found && strip($0) ~ ("^[[:space:]]*" prefix "[A-Za-z0-9_.-]*[.]dtb$") {
			printf "%d\t%s\n", NR, block
			found = 1
		}
	' "$MK")"

	[ -n "$ANCHOR" ] || die "$MK 里找不到 ${PREFIX}*.dtb 的插入锚点，请人工确认该文件的 dtb 列表结构（不做猜测式插入）"
	ANCHOR_LINE="${ANCHOR%%$'\t'*}"
	ANCHOR_BLOCK="${ANCHOR#*$'\t'}"
	case "$ANCHOR_BLOCK" in
		*CONFIG_ARCH_QCOM*) : ;;
		*) die "锚点所在的块是「$ANCHOR_BLOCK」，不是 CONFIG_ARCH_QCOM 列表，拒绝插入" ;;
	esac

	log "插入点：第 $ANCHOR_LINE 行之前（块：$ANCHOR_BLOCK）"

	if [ "$DRY_RUN" = "1" ]; then
		log "dry-run：将插入一行『\t${DTB_NAME}.dtb \\』，跳过落盘"
		return 0
	fi

	BEFORE="$TMPDIR_P/dts_mk.before"
	AFTER="$TMPDIR_P/dts_mk.after"
	cp "$MK" "$BEFORE"

	awk -v want="$ANCHOR_LINE" -v name="$DTB_NAME" '
		NR == want { printf "\t%s.dtb \\\n", name }
		{ print }
	' "$MK" > "$AFTER"

	# --- 落盘前自检 ---
	[ "$(line_count "$AFTER")" -eq "$(( $(line_count "$BEFORE") + 1 ))" ] \
		|| die "插入后行数异常，已放弃改动"
	[ "$(grep -c "${DTB_NAME}.dtb" "$AFTER")" -eq 1 ] || die "插入后 ${DTB_NAME}.dtb 出现次数不为 1，已放弃改动"
	grep -qE "^[[:space:]]+${DTB_NAME}\.dtb \\\\$" "$AFTER" || die "插入行缩进/格式不对，已放弃改动"

	cat "$AFTER" > "$MK"
	log "已登记 ${DTB_NAME}.dtb"
	echo "---- dts/Makefile 改动预览 ----" >&2
	diff -u "$BEFORE" "$MK" >&2 || true
}

# ============================================================
# 任务 2：SMEM 分区解析器登记（Kconfig + Makefile）
# ============================================================
register_smem_parser() {
	local PDIR MKP KCP BEFORE AFTER ANCHOR_COUNT N_BEFORE

	PDIR="$KERNEL_DIR/drivers/mtd/parsers"
	MKP="$PDIR/Makefile"
	KCP="$PDIR/Kconfig"

	[ -d "$PDIR" ] || die "内核树里没有 $PDIR（基线结构变了？本脚本不做猜测式改动）"
	[ -f "$MKP" ] || die "缺少 $MKP"
	[ -f "$KCP" ] || die "缺少 $KCP"
	[ -f "$PDIR/$SMEM_SRC" ] || log "提示：$PDIR/$SMEM_SRC 还不存在（它由 overlay/ 铺入；正常流程先跑 apply-overlays.sh）"

	# ---------- Makefile：在 routerbootpart.o 那行之后插入 obj 行 ----------
	if grep -q "$SMEM_SYM" "$MKP"; then
		log "parsers/Makefile 已登记 $SMEM_SYM，跳过"
	else
		ANCHOR_COUNT="$(grep -cE '^obj-\$[(]CONFIG_MTD_ROUTERBOOT_PARTS[)]' "$MKP" || true)"
		[ "$ANCHOR_COUNT" -eq 1 ] || die "parsers/Makefile 里 routerbootpart.o 的 obj 行命中 $ANCHOR_COUNT 次（应为 1），拒绝插入"

		if [ "$DRY_RUN" = "1" ]; then
			log "dry-run：将在 parsers/Makefile 的 routerbootpart.o 行之后插入『obj-\$(CONFIG_$SMEM_SYM) += $SMEM_OBJ』"
		else
			BEFORE="$TMPDIR_P/parsers_mk.before"
			AFTER="$TMPDIR_P/parsers_mk.after"
			cp "$MKP" "$BEFORE"
			# 用 index() 子串匹配定位锚点行，避免在 awk 正则里堆转义；上一段已用 grep -c 断言它只出现一次。
			awk -v anchor="CONFIG_MTD_ROUTERBOOT_PARTS" -v sym="$SMEM_SYM" -v obj="$SMEM_OBJ" '
				{ print }
				index($0, anchor) > 0 && /^obj-/ {
					printf "obj-$(CONFIG_%s)\t+= %s\n", sym, obj
				}
			' "$MKP" > "$AFTER"

			# --- 落盘前自检 ---
			[ "$(line_count "$AFTER")" -eq "$(( $(line_count "$BEFORE") + 1 ))" ] \
				|| die "parsers/Makefile 插入后行数异常，已放弃改动"
			[ "$(grep -c "$SMEM_SYM" "$AFTER")" -eq 1 ] || die "parsers/Makefile 插入后 $SMEM_SYM 出现次数不为 1，已放弃改动"
			[ "$(grep -c "$SMEM_OBJ" "$AFTER")" -eq 1 ] || die "parsers/Makefile 插入后 $SMEM_OBJ 出现次数不为 1，已放弃改动"
			# 格式断言用 awk 做「整行精确比对」：把期望行当普通字符串传进去，
			# 不用 grep -E（那条正则里 $ 与 + 的转义层数太多，容易写出永远匹配不上的模式）。
			EXP_LINE="obj-\$(CONFIG_${SMEM_SYM})"$'\t'"+= ${SMEM_OBJ}"
			awk -v want="$EXP_LINE" '
				$0 == want { n++ }
				END { exit(n == 1 ? 0 : 1) }
			' "$AFTER" \
				|| die "parsers/Makefile 插入行格式不对（期望恰好一行『obj-\$(CONFIG_$SMEM_SYM) += $SMEM_OBJ』），已放弃改动"

			cat "$AFTER" > "$MKP"
			log "已登记 parsers/Makefile：obj-\$(CONFIG_$SMEM_SYM) += $SMEM_OBJ"
			echo "---- parsers/Makefile 改动预览 ----" >&2
			diff -u "$BEFORE" "$MKP" >&2 || true
		fi
	fi

	# ---------- Kconfig：在文件末尾追加 config 块 ----------
	if grep -qE "^config[[:space:]]+${SMEM_SYM}([[:space:]]|\$)" "$KCP"; then
		log "parsers/Kconfig 已定义 $SMEM_SYM，跳过"
	else
		# 结构自检：末尾必须处在顶层，否则追加会插进未闭合的 if/menu 里、破坏 Kconfig 结构。
		local IF_N ENDIF_N MENU_N ENDMENU_N if2 endif2 menu2 endmenu2
		IF_N="$(grep -cE '^if[[:space:]]' "$KCP" || true)"
		ENDIF_N="$(grep -cE '^endif' "$KCP" || true)"
		MENU_N="$(grep -cE '^menu[[:space:]]' "$KCP" || true)"
		ENDMENU_N="$(grep -cE '^endmenu' "$KCP" || true)"
		[ "$IF_N" -eq "$ENDIF_N" ] || die "parsers/Kconfig 的 if/endif 不配对（$IF_N/$ENDIF_N），拒绝在末尾追加"
		[ "$MENU_N" -eq "$ENDMENU_N" ] || die "parsers/Kconfig 的 menu/endmenu 不配对（$MENU_N/$ENDMENU_N），拒绝在末尾追加"

		if [ "$DRY_RUN" = "1" ]; then
			log "dry-run：将在 parsers/Kconfig 末尾追加『config $SMEM_SYM（tristate，depends on QCOM_SMEM）』"
		else
			BEFORE="$TMPDIR_P/parsers_kconfig.before"
			AFTER="$TMPDIR_P/parsers_kconfig.after"
			cp "$KCP" "$BEFORE"
			N_BEFORE="$(line_count "$BEFORE")"
			# 用 awk 输出：print 一定补换行，因此文件末尾即使没有换行也不会与追加块粘连。
			# 追加的是 7 行：空行 + config + tristate + depends + help + 两行说明。
			awk -v sym="$SMEM_SYM" '
				{ print }
				END {
					print ""
					print "config " sym
					print "\ttristate \"QCOM SMEM partition parser\""
					print "\tdepends on QCOM_SMEM"
					print "\thelp"
					print "\t  This provides a partition parser for QCOM devices using"
					print "\t  the SMEM partition table, such as IPQ806x / IPQ60xx boot NAND."
				}
			' "$KCP" > "$AFTER"

			# --- 落盘前自检 ---
			[ "$(grep -cE "^config[[:space:]]+${SMEM_SYM}([[:space:]]|\$)" "$AFTER")" -eq 1 ] \
				|| die "parsers/Kconfig 追加后 $SMEM_SYM 定义次数不为 1，已放弃改动"
			[ "$(line_count "$AFTER")" -eq "$(( N_BEFORE + 7 ))" ] \
				|| die "parsers/Kconfig 追加后行数异常（应新增 7 行），已放弃改动"
			if2="$(grep -cE '^if[[:space:]]' "$AFTER" || true)"
			endif2="$(grep -cE '^endif' "$AFTER" || true)"
			menu2="$(grep -cE '^menu[[:space:]]' "$AFTER" || true)"
			endmenu2="$(grep -cE '^endmenu' "$AFTER" || true)"
			[ "$if2" -eq "$endif2" ] && [ "$menu2" -eq "$endmenu2" ] \
				|| die "parsers/Kconfig 追加后 if/menu 结构被破坏，已放弃改动"

			cat "$AFTER" > "$KCP"
			log "已定义 parsers/Kconfig：config $SMEM_SYM（tristate，depends on QCOM_SMEM）"
			echo "---- parsers/Kconfig 改动预览 ----" >&2
			diff -u "$BEFORE" "$KCP" >&2 || true
		fi
	fi
}

# ============================================================
# 任务 3：导出 pcie_set_link_speed / pcie_set_link_width
# ============================================================
# 背景：树外的高通 cnss2 平台模块 ipq_cnss2.ko 在加载时要解析
#   pcie_set_link_speed / pcie_set_link_width 两个全局符号（nm -u 可见）。
# 公开基线 pcie-qcom.c 里只有 static qcom_pcie_set_link_speed()，没有任何
# EXPORT_SYMBOL，于是 insmod ipq_cnss2 报 unknown symbol，连带 qca_ol 的
# 几十个 cnss_* 符号全部解析失败、radio 被 disable。
# AX5 的集成无线走 AHB（wifi@c000000），这两个函数只在 PCIe 恢复/重扫路径
# 被调用；这里把现有 static helper 提升为全局符号并补一个 width 实现，
# 仅为满足模块符号解析，逻辑与寄存器布局不变。
export_pcie_link_symbols() {
	local F="$KERNEL_DIR/drivers/pci/controller/dwc/pcie-qcom.c"
	local AFTER
	[ -f "$F" ] || { log "提示：缺 $F，跳过 pcie 符号导出（基线不像 QSDK 5.4 树？）"; return 0; }

	# --- 幂等：两个导出都在就跳过 ---
	if [ "$(grep -c '^EXPORT_SYMBOL(pcie_set_link_speed);' "$F")" = "1" ] \
	   && [ "$(grep -c '^EXPORT_SYMBOL(pcie_set_link_width);' "$F")" = "1" ]; then
		log "pcie-qcom.c 已导出 pcie_set_link_speed/width，跳过"
		return 0
	fi

	# 基线漂移保护：连 static helper 的签名都对不上就停止，不做猜测式改动
	grep -q 'static void qcom_pcie_set_link_speed(void __iomem \*dbi_base, u32 speed,' "$F" \
		|| die "pcie-qcom.c 里找不到预期的 qcom_pcie_set_link_speed 签名，基线可能已漂移，已放弃改动"

	AFTER="$TMPDIR_P/pcie-qcom.c.after"
	if [ "$DRY_RUN" = "1" ]; then
		log "dry-run：将提升 qcom_pcie_set_link_speed 为全局并新增/导出 pcie_set_link_width（$F）"
		return 0
	fi

	PCIE_FILE="$F" PCIE_AFTER="$AFTER" python3 - <<'PYPATCH'
import os
p=os.environ["PCIE_FILE"]; out=os.environ["PCIE_AFTER"]
s=open(p,encoding="utf-8").read()

old_sig=("static void qcom_pcie_set_link_speed(void __iomem *dbi_base, u32 speed,\n"
         "\t\t\t\t     u32 max_supported_speed)\n{")
new_sig=("/* Global symbol expected by out-of-tree ipq_cnss2.ko (was static).\n"
         " * AX5 Wi-Fi is AHB-attached; this runs only on PCIe paths.\n"
         " */\n"
         "void pcie_set_link_speed(void __iomem *dbi_base, u32 speed,\n"
         "\t\t\t u32 max_supported_speed)\n{")
assert s.count(old_sig)==1, ("speed sig", s.count(old_sig))
s=s.replace(old_sig,new_sig,1)

tail=("\t\t\tdbi_base + PCIE20_LNK_CONTROL2_LINK_STATUS2);\n\t}\n}\n\n"
      "static int qcom_pcie_get_resources_2_5_0")
assert s.count(tail)==1, ("tail", s.count(tail))
width=("\t\t\tdbi_base + PCIE20_LNK_CONTROL2_LINK_STATUS2);\n\t}\n}\n"
       "EXPORT_SYMBOL(pcie_set_link_speed);\n\n"
       "/* Global symbol expected by out-of-tree ipq_cnss2.ko: program the\n"
       " * target link width field of Link Control register (0x80), keeping\n"
       " * the read-only status bits and other fields intact.\n"
       " */\n"
       "#define PCIE20_LNKCTL_TARGET_LINK_WIDTH_SHIFT\t4\n"
       "#define PCIE20_LNKCTL_TARGET_LINK_WIDTH_MASK\t(0x3f << PCIE20_LNKCTL_TARGET_LINK_WIDTH_SHIFT)\n"
       "\n"
       "void pcie_set_link_width(void __iomem *dbi_base, u32 num_lanes)\n"
       "{\n"
       "\tu32 val;\n\n"
       "\tif (!num_lanes || num_lanes > 0x3f)\n"
       "\t\treturn;\n\n"
       "\tval = readl(dbi_base + PCIE20_LINK_CONTROL_LINK_STATUS_REG);\n"
       "\tval &= ~PCIE20_LNKCTL_TARGET_LINK_WIDTH_MASK;\n"
       "\tval |= (num_lanes << PCIE20_LNKCTL_TARGET_LINK_WIDTH_SHIFT);\n"
       "\twritel(val, dbi_base + PCIE20_LINK_CONTROL_LINK_STATUS_REG);\n"
       "}\n"
       "EXPORT_SYMBOL(pcie_set_link_width);\n\n"
       "static int qcom_pcie_get_resources_2_5_0")
s=s.replace(tail,width,1)

n=s.count("qcom_pcie_set_link_speed(")
s=s.replace("qcom_pcie_set_link_speed(","pcie_set_link_speed(")
assert n==4, ("callsites", n)   # 定义改名后应剩 4 处引用
open(out,"w",encoding="utf-8").write(s)
PYPATCH

	# --- 落盘前自检 ---
	[ "$(grep -c '^void pcie_set_link_speed(void __iomem' "$AFTER")" = "1" ] \
		|| die "pcie-qcom.c 改动后 pcie_set_link_speed 定义数不为 1，已放弃"
	[ "$(grep -c '^void pcie_set_link_width(void __iomem' "$AFTER")" = "1" ] \
		|| die "pcie-qcom.c 改动后 pcie_set_link_width 定义数不为 1，已放弃"
	[ "$(grep -c '^EXPORT_SYMBOL(pcie_set_link_speed);' "$AFTER")" = "1" ] \
		|| die "pcie_set_link_speed 导出数不为 1，已放弃"
	[ "$(grep -c '^EXPORT_SYMBOL(pcie_set_link_width);' "$AFTER")" = "1" ] \
		|| die "pcie_set_link_width 导出数不为 1，已放弃"
	[ "$(grep -c 'qcom_pcie_set_link_speed' "$AFTER")" = "0" ] \
		|| die "仍残留 qcom_pcie_set_link_speed 旧名，已放弃"

	cat "$AFTER" > "$F"
	log "已导出 pcie_set_link_speed/width（pcie-qcom.c）供 ipq_cnss2.ko 解析"
}

# ============================================================
# 任务 4：适配宿主（runner）GCC —— 清掉基线树里当前 gcc 不认识的 -Wno-error= 选项
# ============================================================
# 为什么：xmb505 树的 package/libs/libjson-c/Makefile 第 33 行无条件写了
#   HOST_CFLAGS += -Wno-implicit-fallthrough -Wno-error=calloc-transposed-args
# -Wcalloc-transposed-args 是 GCC 14 才引入的警告名。GCC 11/12/13（GitHub
# ubuntu-22.04 runner 是 11.4.0）遇到「未知警告名的 -Wno-error=」不是给警告，
# 而是直接致命报错：
#   cc1: error: '-Wno-error=calloc-transposed-args': no option '-Wcalloc-transposed-args'
# 于是 json-c 的 host 版 configure 判「C compiler cannot create executables」
# （.configured Error 77 → package_compile Error 2），整条全量构建在宿主包阶段
# 就断掉，跟内核、无线栈、NSS 都无关（实测复现，见 docs/troubleshooting.md 第 28 节）。
# 做法：只删「宿主 gcc 明确不认识」的 -Wno-error= 选项，宿主 gcc 认识的（例如
# GCC 14 上的这个选项）原样保留；逐文件断言行数不变、被删选项不再出现。
adapt_host_cflags_for_runner_gcc() {
	if ! command -v gcc >/dev/null 2>&1; then
		log "警告：宿主没有 gcc，跳过宿主 gcc 适配（正常构建本就需要 gcc）"
		return 0
	fi

	local PROBE_C PROBE_O
	PROBE_C="$TMPDIR_P/gcc_probe.c"
	PROBE_O="$TMPDIR_P/gcc_probe.o"
	printf 'int main(void){return 0;}\n' > "$PROBE_C"
	log "宿主 gcc：$(gcc -dumpversion 2>/dev/null || echo unknown)"

	# ---------- 收候选文件：定点 + 包层/公共 include 里含 -Wno-error= 的 Makefile/*.mk ----------
	local -a FILES=()
	local f
	f="$TREE/package/libs/libjson-c/Makefile"
	if [ -f "$f" ]; then FILES+=("$f"); fi

	local -a ROOTS=()
	if [ -d "$TREE/package" ]; then ROOTS+=("$TREE/package"); fi
	if [ -d "$TREE/include" ]; then ROOTS+=("$TREE/include"); fi
	if [ -f "$TREE/rules.mk" ]; then ROOTS+=("$TREE/rules.mk"); fi
	if [ "${#ROOTS[@]}" -gt 0 ]; then
		local x
		while IFS= read -r x; do
			if [ -n "$x" ]; then FILES+=("$x"); fi
		done < <(grep -rlE --include='Makefile' --include='*.mk' \
				--exclude-dir=feeds --exclude-dir=build_dir \
				-- '-Wno-error=[A-Za-z0-9_-]+' "${ROOTS[@]}" 2>/dev/null || true)
	fi

	# 去重（保持首次出现顺序）
	local -a UNIQ=()
	local item dup
	for item in "${FILES[@]}"; do
		dup=0
		for f in "${UNIQ[@]}"; do
			if [ "$f" = "$item" ]; then dup=1; break; fi
		done
		if [ "$dup" = "0" ]; then UNIQ+=("$item"); fi
	done
	if [ "${#UNIQ[@]}" -eq 0 ]; then
		log "包层/公共 include 里没有 -Wno-error= 选项，跳过"
		return 0
	fi

	# ---------- 逐文件处理 ----------
	local changed=0 opt names
	for f in "${UNIQ[@]}"; do
		[ -f "$f" ] || continue
		names="$(grep -oE -- '-Wno-error=[A-Za-z0-9_-]+' "$f" | sort -u || true)"
		[ -n "$names" ] || continue

		local -a DROP=()
		while IFS= read -r opt; do
			[ -n "$opt" ] || continue
			if gcc "$opt" -c "$PROBE_C" -o "$PROBE_O" >/dev/null 2>&1; then
				log "保留 $opt（宿主 gcc 认识）@ ${f#"$TREE"/}"
			else
				log "待清除 $opt（宿主 gcc 不认识）@ ${f#"$TREE"/}"
				DROP+=("$opt")
			fi
		done <<< "$names"
		if [ "${#DROP[@]}" -eq 0 ]; then continue; fi

		if [ "$DRY_RUN" = "1" ]; then
			log "dry-run：将从 ${f#"$TREE"/} 清除 ${DROP[*]}"
			changed=1
			continue
		fi

		local BEFORE AFTER
		BEFORE="$(mktemp -p "$TMPDIR_P")"
		AFTER="$(mktemp -p "$TMPDIR_P")"
		cp "$f" "$BEFORE"

		local -a SEDARGS=()
		for opt in "${DROP[@]}"; do
			SEDARGS+=(-e "s/[[:space:]]*${opt}//g")
		done
		sed "${SEDARGS[@]}" "$BEFORE" > "$AFTER"

		# --- 落盘前自检 ---
		if [ "$(line_count "$AFTER")" -ne "$(line_count "$BEFORE")" ]; then
			die "$f 清除选项后行数变化，已放弃改动"
		fi
		for opt in "${DROP[@]}"; do
			if grep -qF -- "$opt" "$AFTER"; then
				die "$f 清除后仍残留 $opt，已放弃改动"
			fi
		done
		if ! grep -qE '(HOST_)?(C|CXX)FLAGS' "$AFTER"; then
			die "$f 清除后看不到 CFLAGS/CXXFLAGS 变量，疑似改坏，已放弃改动"
		fi

		cat "$AFTER" > "$f"
		log "已清除 ${DROP[*]} @ ${f#"$TREE"/}"
		echo "---- ${f#"$TREE"/} 改动预览 ----" >&2
		diff -u "$BEFORE" "$f" >&2 || true
		changed=1
	done

	if [ "$changed" = "0" ]; then
		log "宿主 gcc 与树内 -Wno-error= 选项相容，无需改动"
	fi
}

register_ax5_dtb
register_smem_parser
export_pcie_link_symbols
adapt_host_cflags_for_runner_gcc
log "完成"
