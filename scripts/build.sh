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

# 0) 目标种子：QSDK 的 ipq60xx 目标下有 generic 与 ipq60xx_32 两个子目标，
#    generic/config-default 是 64 位（CONFIG_64BIT=y / CONFIG_ARM64=y）。
#    空 .config 时 `make defconfig` 会默认落到 generic
#    （日志表现为 "# Selected subtarget: generic"），编出的固件架构不符；
#    红米 AX5（IPQ6000，cortex-a7）必须走 32 位的 ipq60xx_32。
#    这里先写入目标种子，随后 defconfig 会以它为底展开（保留已有取值）。
if [ ! -s .config ]; then
	SEED="$REPO_ROOT/configs/seed-targets.config"
	if [ -f "$SEED" ]; then
		cp -f "$SEED" .config
		log "已写入目标种子：$(basename "$SEED")（ipq60xx_32）"
	else
		log "警告：未见 configs/seed-targets.config，目标可能被默认成 64 位 generic"
	fi
fi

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

# 1) 收敛：用 make defconfig（= conf --defconfig=.config，保留已有取值并补足默认）。
#    不要用 `make olddefconfig`：QSDK 存在三处 Kconfig 递归依赖
#    （iptables/strongswan、qca-nss-ecm、qca-nss-drv-lite），会让它返回非 0
#    （日志里 "make -r olddefconfig: build failed"）而中止；
#    而 defconfig 会照常写出 .config（那句 "# configuration written to .config"）。
if ! make defconfig; then
	log "警告：make defconfig 返回非 0（QSDK 已知 Kconfig 递归依赖告警），继续校验 .config 完整性"
fi

# 2) 硬校验：子目标必须为 32 位 ipq60xx_32（符号与 OpenWrt 的 check_config 同源）。
#    校验不过就直接失败，避免把架构不符的固件刷进机器。
SUBTARGET="$(grep -oP 'CONFIG_TARGET_SUBTARGET="\K[^"]+' .config 2>/dev/null | head -1)"
if [ "$SUBTARGET" = "ipq60xx_32" ]; then
	log "目标确认：ipq60xx_32（32 位，arm/cortex-a7）"
else
	die "目标错误：CONFIG_TARGET_SUBTARGET=\"${SUBTARGET:-<空>}\"，应为 ipq60xx_32；QSDK 空 defconfig 默认会选 64 位 generic，请确认 configs/seed-targets.config 已生效"
fi

log "step 4/4: 编译（jobs=$JOBS）"
if [ "$DO_DOWNLOAD" = "1" ]; then
	log "先下载源码包：make download"
	make -j"$JOBS" download
fi
make -j"$JOBS" V=s

log "完成：构建结束"
log "下一步：./scripts/collect-artifacts.sh --tree $TREE"
