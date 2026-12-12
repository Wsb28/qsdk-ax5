#!/usr/bin/env bash
# apply-overlays.sh —— 把本仓 overlay/ 按同名路径铺进基线树
#
# overlay/ 内路径 = 源码树内相对路径；已存在的文件会被整份覆盖。
#
# 用法：
#   ./scripts/apply-overlays.sh --tree ../qsdk
#   ./scripts/apply-overlays.sh --tree ../qsdk --dry-run
#   ./scripts/apply-overlays.sh --tree ../qsdk --file target/linux/ipq60xx/image/Makefile
set -euo pipefail

TREE=""
DRY_RUN="0"
ONLY_FILES=()

log() { printf '[apply-overlays] %s\n' "$*" >&2; }
die() { printf '[apply-overlays][ERROR] %s\n' "$*" >&2; exit 1; }

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/.." && pwd)"
OVERLAY="$REPO_ROOT/overlay"

usage() {
	cat >&2 <<'EOF'
用法: apply-overlays.sh --tree <源码树> [选项]
  --tree DIR     基线源码树（必填）
  --dry-run      只显示将发生的变化，不落盘
  --file REL     仅铺某一个相对路径（可重复）
  -h, --help     显示本帮助
EOF
	exit 0
}

while [ $# -gt 0 ]; do
	case "$1" in
		--tree)    TREE="$2"; shift 2 ;;
		--dry-run) DRY_RUN="1"; shift ;;
		--file)    ONLY_FILES+=("$2"); shift 2 ;;
		-h|--help) usage ;;
		*) die "未知参数：$1（-h 查看用法）" ;;
	esac
done

[ -n "$TREE" ] || die "必须用 --tree 指定源码树"
[ -d "$TREE" ] || die "源码树不存在：$TREE"
[ -d "$OVERLAY" ] || die "overlay 目录不存在：$OVERLAY"
command -v rsync >/dev/null 2>&1 || die "未找到 rsync（apt-get install rsync）"

[ -e "$TREE/target/linux/ipq60xx" ] || die "$TREE 不像 QSDK 树（缺 target/linux/ipq60xx）"

RSYNC_ARGS=(-a)

if [ "$DRY_RUN" = "1" ]; then
	RSYNC_ARGS+=(--dry-run)
	log "模式：dry-run（不落盘）"
fi

if [ "${#ONLY_FILES[@]}" -gt 0 ]; then
	for rel in "${ONLY_FILES[@]}"; do
		src="$OVERLAY/$rel"
		[ -e "$src" ] || die "overlay 内不存在：$rel"
		log "铺入 $rel"
		rsync "${RSYNC_ARGS[@]}" "$src" "$TREE/$rel"
	done
else
	log "全量铺入：$OVERLAY/  ->  $TREE/"
	rsync "${RSYNC_ARGS[@]}" "$OVERLAY/" "$TREE/"
fi

if [ "$DRY_RUN" = "0" ]; then
	# 核对关键文件确实到位
	check_one() {
		[ -e "$TREE/$1" ] || die "预期文件缺失：$1"
	}
	check_one "target/linux/ipq60xx/files/arch/arm64/boot/dts/qcom/ipq6018-ax5.dts"
	check_one "target/linux/ipq60xx/files/arch/arm64/boot/dts/qcom/ipq6000-xiaomi.dtsi"
	check_one "target/linux/ipq60xx/image/ubinize-ipq60xx_32.cfg"
	check_one "target/linux/ipq60xx/image/Makefile"
	log "完成：overlay 已铺入"
else
	log "完成（dry-run）"
fi

log "下一步：./scripts/build.sh --tree $TREE --stage 1"
