#!/usr/bin/env bash
# patch-kernel-config-stage.sh —— 给内核配置阶段加一步「NEW 符号自动落定」
#
# 背景（为什么必须加）：
#   目标内核的 .config 由 include/kernel-defaults.mk 的 Kernel/Configure/Default
#   把 generic/config-5.4 + ipq60xx/config-5.4 + ipq60xx_32/config-default 三份
#   合并而成，**合并完不跑 oldconfig** 就直接进 build，build 里才由
#   scripts/kconfig/conf --syncconfig 复核。
#   QSDK 的内核树（qca/src/linux-5.4）带了高通私有补丁，比这三份配置多出若干个
#   符号；syncconfig 一碰到「可见但无值」的符号就打印 (NEW) 并立即中止，
#   而且**一次只报一个**——表现为「补一个符号、重跑一轮、又冒下一个」的打地鼠。
#   实测已先后撞上 ARCH_MULTI_V4 / NF_CONNTRACK_DSCPREMARK_EXT / CONSOLE_TRANSLATIONS。
#
#   对比：同一棵树的**工具链内核头**构建走的是 `yes '' | make oldconfig`，
#   所以它从不在 NEW 符号上翻车。本脚本就是给目标内核补上等价的一步。
#
# 做法：
#   在 Kernel/Configure/Default 的 vermagic 计算之前，定点插入
#       $(KERNEL_MAKE) olddefconfig   （失败则回退 yes "" | $(KERNEL_MAKE) oldconfig）
#   olddefconfig 非交互、把 NEW 符号按 Kconfig 默认值补齐、**不改动已显式赋值的符号**，
#   因此本文件与上游配置里的取值全部保留。插入位置在 `.config` 已由 .config.set
#   复制就位之后、headers_install 之后、vermagic 之前。
#
# 纪律：
#   - 定点：只认 Kernel/Configure/Default 里那一行独特的 vermagic 语句作锚点；
#   - 幂等：已插入过就跳过，不重复插；
#   - 锚点缺失 / 出现多次：直接报错退出，不做猜测式插入。
#
# 用法：
#   ./scripts/patch-kernel-config-stage.sh --tree ../qsdk
#   ./scripts/patch-kernel-config-stage.sh --tree ../qsdk --dry-run
set -euo pipefail

TREE=""
DRY_RUN="0"

log() { printf '[patch-kernel-config-stage] %s\n' "$*" >&2; }
die() { printf '[patch-kernel-config-stage][ERROR] %s\n' "$*" >&2; exit 1; }

usage() {
	cat >&2 <<'EOF'
用法: patch-kernel-config-stage.sh --tree <源码树> [--dry-run]
  在 <树>/include/kernel-defaults.mk 的 Kernel/Configure/Default 里插入一步
  「内核 NEW 符号自动落定（olddefconfig）」，避免 QSDK 私有符号令 syncconfig
  以 (NEW) aborted 中止。定点、幂等、锚点缺失即报错。

  --tree DIR    基线源码树（必填）
  --dry-run     只显示将发生的变化，不改文件
  -h, --help    显示本帮助
EOF
	exit 0
}

while [ $# -gt 0 ]; do
	case "$1" in
		--tree)    TREE="$2"; shift 2 ;;
		--dry-run) DRY_RUN="1"; shift ;;
		-h|--help) usage ;;
		*) die "未知参数：$1（-h 查看用法）" ;;
	esac
done

[ -n "$TREE" ] || die "必须用 --tree 指定源码树"
[ -d "$TREE" ] || die "源码树不存在：$TREE"
TREE="$(cd "$TREE" && pwd)"

TARGET="$TREE/include/kernel-defaults.mk"
[ -f "$TARGET" ] || die "缺少 $TARGET —— 这不像 OpenWrt/QSDK 树"

# 锚点：Kernel/Configure/Default 里计算 vermagic 的那一行（用 index() 做字面匹配，
# 不走正则，免得方括号/斜杠被当成元字符）。
ANCHOR='mkhash md5 > $(LINUX_DIR)/.vermagic'
# 幂等标记：插入块里的固定注释。
MARK='[qsdk-ax5] 内核 NEW 符号自动落定'

if grep -qF "$MARK" "$TARGET"; then
	log "已插入过，跳过：${TARGET#"$TREE"/}"
	exit 0
fi

ANCHOR_COUNT="$(grep -cF "$ANCHOR" "$TARGET" || true)"
if [ "$ANCHOR_COUNT" -eq 0 ]; then
	die "在 ${TARGET#"$TREE"/} 里找不到锚点（期待 Kernel/Configure/Default 内的 vermagic 那一行）：$ANCHOR"
elif [ "$ANCHOR_COUNT" -gt 1 ]; then
	die "锚点在 ${TARGET#"$TREE"/} 里出现 $ANCHOR_COUNT 次（应为 1），拒绝猜测式插入"
fi

# 待插入块：recipe 行必须以 TAB 开头（Makefile 规则）。
INS="$(mktemp)"
trap 'rm -f "$INS" "$INS.out"' EXIT
{
	printf '\t# %s（本段由 scripts/patch-kernel-config-stage.sh 定点插入，请勿手改）\n' "$MARK"
	printf '\t# QSDK 私有内核符号在通用/目标配置里没有条目，内核 syncconfig 会 (NEW) aborted；\n'
	printf '\t# 此处按 Kconfig 默认值补齐，等价工具链内核的 yes "" | make oldconfig。\n'
	printf '\t@echo "[qsdk-ax5] 内核配置：自动落定未定义（NEW）符号"\n'
	printf '\t@$(KERNEL_MAKE) olddefconfig >/dev/null 2>&1 || yes "" | $(KERNEL_MAKE) oldconfig >/dev/null 2>&1 || true\n'
} > "$INS"

OUT="$INS.out"
awk -v insfile="$INS" '
	BEGIN {
		ins = ""
		while ((getline line < insfile) > 0) ins = ins line "\n"
		close(insfile)
		done = 0
	}
	{
		if (!done && index($0, "mkhash md5 > $(LINUX_DIR)/.vermagic") > 0) {
			printf "%s", ins
			done = 1
		}
		print
	}
	END { if (!done) exit 3 }
' "$TARGET" > "$OUT" || die "插入失败（锚点未命中）"

if [ "$DRY_RUN" = "1" ]; then
	log "dry-run：将在 ${TARGET#"$TREE"/} 的 vermagic 行之前插入以下内容"
	sed 's/^/    | /' "$INS" >&2
	log "dry-run：未改文件"
	exit 0
fi

cat "$OUT" > "$TARGET"
log "已插入 NEW 符号自动落定：${TARGET#"$TREE"/}"
log "完成"
