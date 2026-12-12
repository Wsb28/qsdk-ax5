#!/usr/bin/env bash
# build.sh —— 驱动 QSDK 构建流程
#
# 流程：feeds update/install -> 合并配置 -> make download -> make
#
# 用法：
#   ./scripts/build.sh --tree ../qsdk --stage 1
#   ./scripts/build.sh --tree ../qsdk --config ./configs/diffconfig-stage2
#   ./scripts/build.sh --tree ../qsdk --stage 1 --jobs 8
set -euo pipefail

TREE=""
STAGE=""
CONFIG_FILE=""
JOBS="$(nproc 2>/dev/null || echo 4)"
DO_DOWNLOAD="1"

log() { printf '[build] %s\n' "$*" >&2; }
die() { printf '[build][ERROR] %s\n' "$*" >&2; exit 1; }

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/.." && pwd)"

usage() {
	cat >&2 <<'EOF'
用法: build.sh --tree <源码树> [选项]
  --tree DIR      基线源码树（必填）
  --stage N       阶段编号（1..4），自动选用 configs/diffconfig-stageN（若存在）
  --config FILE   指定配置文件（优先于 --stage）
  --jobs N        并行任务数（默认 nproc）
  --no-download   跳过 make download
  -h, --help      显示本帮助
EOF
	exit 0
}

while [ $# -gt 0 ]; do
	case "$1" in
		--tree)        TREE="$2"; shift 2 ;;
		--stage)       STAGE="$2"; shift 2 ;;
		--config)      CONFIG_FILE="$2"; shift 2 ;;
		--jobs)        JOBS="$2"; shift 2 ;;
		--no-download) DO_DOWNLOAD="0"; shift ;;
		-h|--help)     usage ;;
		*) die "未知参数：$1（-h 查看用法）" ;;
	esac
done

[ -n "$TREE" ] || die "必须用 --tree 指定源码树"
[ -d "$TREE" ] || die "源码树不存在：$TREE"
[ -x "$TREE/scripts/feeds" ] || die "$TREE 不像 OpenWrt/QSDK 树（缺 scripts/feeds）"

# 若给了 --stage 且没显式给 --config，尝试自动挑配置
if [ -z "$CONFIG_FILE" ] && [ -n "$STAGE" ]; then
	for cand in "diffconfig-stage${STAGE}" "defconfig-stage${STAGE}"; do
		if [ -f "$REPO_ROOT/configs/$cand" ]; then
			CONFIG_FILE="$REPO_ROOT/configs/$cand"
			break
		fi
	done
	if [ -z "$CONFIG_FILE" ]; then
		log "警告：未找到 configs/*-stage${STAGE}，将走 make defconfig 默认配置"
		log "（阶段一/二建议先导出 diffconfig 再构建，见 configs/README.md）"
	fi
fi

cd "$TREE"

log "step 1/4: feeds update"
./scripts/feeds update -a

log "step 2/4: feeds install"
./scripts/feeds install -a

log "step 3/4: 配置 .config"
if [ -n "$CONFIG_FILE" ]; then
	[ -f "$CONFIG_FILE" ] || die "配置文件不存在：$CONFIG_FILE"
	case "$(basename "$CONFIG_FILE")" in
		diffconfig-*)
			# diffconfig 是差量：以默认配置为底，再合并差量
			log "以 defconfig 为底，合并差量：$CONFIG_FILE"
			cp -f "$CONFIG_FILE" "$TREE/tmp.diffconfig"
			make defconfig
			./scripts/merge_config.sh -m .config "$TREE/tmp.diffconfig"
			rm -f "$TREE/tmp.diffconfig"
			;;
		*)
			log "直接采用配置：$CONFIG_FILE"
			cp -f "$CONFIG_FILE" .config
			;;
	esac
else
	make defconfig
fi
make olddefconfig

# 确认目标正确（32 位 ipq60xx）
if grep -q 'CONFIG_TARGET_ipq60xx_ipq60xx_32=y' .config 2>/dev/null; then
	log "目标确认：ipq60xx_32（32 位）"
else
	log "警告：.config 里未见到 CONFIG_TARGET_ipq60xx_ipq60xx_32=y，请核对目标选择"
fi

log "step 4/4: 编译（jobs=$JOBS）"
if [ "$DO_DOWNLOAD" = "1" ]; then
	log "先下载源码包：make download"
	make -j"$JOBS" download
fi
make -j"$JOBS" V=s

log "完成：构建结束"
log "下一步：./scripts/collect-artifacts.sh --tree $TREE"
