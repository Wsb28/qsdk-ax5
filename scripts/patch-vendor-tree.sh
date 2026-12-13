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
# 当前只做一件事：把 ipq6018-ax5.dtb 登记进内核树
# arch/arm/boot/dts/Makefile 的 dtb-$(CONFIG_ARCH_QCOM) 列表。
# 32 位构建的 KERNELNAME 含 dtbs，设备树由内核按该列表编进 DTS_DIR
# （= arch/arm/boot/dts），镜像配方再从 DTS_DIR 取 dtb；不登记就没有 AX5 的 dtb。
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
	exit 0
fi

# --- 找插入点：第一条同族 ipq6018-*.dtb 条目行，并把所属的 dtb-$(CONFIG_xxx) 块头一起取出 ---
# 注意：不要求该行「以反斜杠结尾」——列表最后一项本来就不带反斜杠。在任意一条列表项前
# 插入「\t<name>.dtb \」都是合法的：上一行的反斜杠续到新行，新行的反斜杠再续到原行。
# 只接受「缩进 + ipq6018-*.dtb（可带行尾反斜杠）」这种普通条目行，注释行（# 开头）不会命中。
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

[ -n "$ANCHOR" ] || die "$MK 里找不到 ipq6018-*.dtb 的插入锚点，请人工确认该文件的 dtb 列表结构（不做猜测式插入）"
ANCHOR_LINE="${ANCHOR%%$'\t'*}"
ANCHOR_BLOCK="${ANCHOR#*$'\t'}"
case "$ANCHOR_BLOCK" in
	*CONFIG_ARCH_QCOM*) : ;;
	*) die "锚点所在的块是「$ANCHOR_BLOCK」，不是 CONFIG_ARCH_QCOM 列表，拒绝插入" ;;
esac

log "插入点：第 $ANCHOR_LINE 行之前（块：$ANCHOR_BLOCK）"

if [ "$DRY_RUN" = "1" ]; then
	log "dry-run：将插入一行『\t${DTB_NAME}.dtb \\』，跳过落盘"
	exit 0
fi

BEFORE="$(mktemp)"
AFTER="$(mktemp)"
trap 'rm -f "$BEFORE" "$AFTER"' EXIT
cp "$MK" "$BEFORE"

awk -v want="$ANCHOR_LINE" -v name="$DTB_NAME" '
	NR == want { printf "\t%s.dtb \\\n", name }
	{ print }
' "$MK" > "$AFTER"

# --- 落盘前自检 ---
[ "$(wc -l < "$AFTER")" -eq "$(( $(wc -l < "$BEFORE") + 1 ))" ] || die "插入后行数异常，已放弃改动"
[ "$(grep -c "${DTB_NAME}.dtb" "$AFTER")" -eq 1 ] || die "插入后 ${DTB_NAME}.dtb 出现次数不为 1，已放弃改动"
grep -qE "^	${DTB_NAME}\.dtb \\\\$" "$AFTER" || die "插入行不是制表符缩进，已放弃改动"

cat "$AFTER" > "$MK"
log "已登记 ${DTB_NAME}.dtb"
echo "---- 改动预览 ----" >&2
diff -u "$BEFORE" "$MK" >&2 || true
