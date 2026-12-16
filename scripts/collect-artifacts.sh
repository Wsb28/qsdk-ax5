#!/usr/bin/env bash
# collect-artifacts.sh —— 收集构建产物并生成校验和
#
# 用法：
#   ./scripts/collect-artifacts.sh --tree ../qsdk --out ./out
set -euo pipefail

TREE=""
OUT="$PWD/out"
REL_SUBDIR="bin/targets/ipq60xx/ipq60xx_32"

log() { printf '[collect] %s\n' "$*" >&2; }
die() { printf '[collect][ERROR] %s\n' "$*" >&2; exit 1; }

usage() {
	cat >&2 <<'EOF'
用法: collect-artifacts.sh --tree <源码树> [选项]
  --tree DIR   基线源码树（必填）
  --out DIR    产物输出目录（默认 ./out）
  -h, --help   显示本帮助
EOF
	exit 0
}

while [ $# -gt 0 ]; do
	case "$1" in
		--tree)   TREE="$2"; shift 2 ;;
		--out)    OUT="$2"; shift 2 ;;
		-h|--help) usage ;;
		*) die "未知参数：$1（-h 查看用法）" ;;
	esac
done

[ -n "$TREE" ] || die "必须用 --tree 指定源码树"
[ -d "$TREE" ] || die "源码树不存在：$TREE"

SRC="$TREE/$REL_SUBDIR"
[ -d "$SRC" ] || die "产物目录不存在：$SRC（编译是否完成？）"

mkdir -p "$OUT"

# 需要收集的产物类型
PATTERNS=("*.ubi" "*.bin" "*.itb" "*uImage*" "*.manifest" "*config")
found=0
for pat in "${PATTERNS[@]}"; do
	# shellcheck disable=SC2086
	for f in "$SRC"/$pat; do
		[ -e "$f" ] || continue
		cp -f "$f" "$OUT/"
		found=$((found + 1))
	done
done

[ -e "$SRC/.config" ] && cp ".config" "$OUT/"

[ "$found" -gt 0 ] || die "在 $SRC 下没找到任何预期产物"

# 生成校验和（优先 sha256sum）
(
	cd "$OUT"
	if command -v sha256sum >/dev/null 2>&1; then
		sha256sum ./*.ubi ./*.bin ./*.itb 2>/dev/null > SHA256SUMS || true
	else
		shasum -a 256 ./*.ubi ./*.bin ./*.itb 2>/dev/null > SHA256SUMS || true
	fi
)

log "已收集 $found 个产物到 $OUT"
log "清单如下："
if command -v sha256sum >/dev/null 2>&1 && [ -f "$OUT/SHA256SUMS" ]; then
	sed 's/^/  /' "$OUT/SHA256SUMS" >&2
fi

log "刷写提示："
log "  - *-squashfs-factory.ubi  -> 不死 U-Boot 网页（192.168.1.1）首次刷入 / 救砖"
log "  - *-sysupgrade.bin        -> LuCI 系统升级页日常升级"
