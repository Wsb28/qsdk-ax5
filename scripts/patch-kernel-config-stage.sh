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
# 做法（两步）：
#   在 Kernel/Configure/Default 的 vermagic 计算之前，定点插入
#     1) $(KERNEL_MAKE) olddefconfig
#        —— 非交互、把 NEW 符号按 Kconfig 默认值补齐、**不改动已显式赋值的符号**。
#        —— 【禁止】回退到 `yes "" | oldconfig`：那条路会对每个可见但无值的提问默认
#           回车=n，而 arch/arm/Kconfig 里 HIGHMEM 没有 default（默认即 n），会被打回 n，
#           最终编出 0K highmem 内核（2026-12-17 真机实证，见 docs/troubleshooting.md 第 35 节）。
#     2) bash $(SCRIPT_DIR)/force-kernel-memory-config.sh ...
#        —— 32 位 ipq60xx_32 专属：强制钉死 HIGHMEM/HIGHPTE/BOUNCE/ARM_DMA_MEM_BUFFERABLE/
#           VMSPLIT_2G、清掉 VMSPLIT_3G 等，再【用内核自己的 make】跑一次 olddefconfig 落定，
#           最后就地断言最终 .config。
#        —— 这一步的落定**不能**直接 exec scripts/kconfig/conf：Kconfig 的
#           `source "arch/$SRCARCH/Kconfig"` 与 `$(srctree)/scripts/gcc-version.sh` 取的是
#           **环境变量**，而 srctree/SRCARCH 只有内核顶层 Makefile 会计算并 export；
#           直连 conf 会得到 `Recursive inclusion detected: arch//Kconfig` +
#           `/scripts/gcc-version.sh: not found`，把内核配置目标 `.configured` 打成 Error 1
#           （2026-12-17 CI 实证，见 docs/troubleshooting.md 第 36 节）。
#   插入位置在 `.config` 已由 .config.set 复制就位之后、headers_install 之后、vermagic 之前。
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
	printf '\t# 此处用非交互 olddefconfig 按 Kconfig 默认值补齐（禁止交互 oldconfig 默认回车，\n'
	printf '\t# 那会把无默认值的 HIGHMEM 打回 n，详见 docs/troubleshooting.md 第 35 节）。\n'
	printf '\t@echo "[qsdk-ax5] 内核配置：自动落定未定义（NEW）符号"\n'
	# 先跑一次非交互落定（仅补 NEW 符号）。绝不把 `yes "" | oldconfig` 当兜底：
	# 那条路会对每个无默认值的可见提问默认回车=n，正是 CONFIG_HIGHMEM（无 default）
	# 被打掉、而 CONFIG_ARM_MODULE_PLTS（default y）幸存、最终编出 0K highmem 内核的根因。
	# 失败不再静默吞掉（旧的 `|| true` 会把真实报错埋掉）：非 0 时打印一条警告，
	# 编译阶段内核自己的 syncconfig 还会再复核一次。
	printf '\t@$(KERNEL_MAKE) olddefconfig >/dev/null 2>&1 || echo "[qsdk-ax5] 警告：内核 olddefconfig 返回非 0（NEW 符号可能未全部落定）"\n'
	# 再由独立脚本钉死 32 位 256MB 内存档关键符号（HIGHMEM/HIGHPTE/BOUNCE/
	# ARM_DMA_MEM_BUFFERABLE/VMSPLIT_2G，关 VMSPLIT_3G 等），并**用内核自己的 make**
	# 再跑一次 olddefconfig 落定（绝不能直接调 scripts/kconfig/conf：缺它拿不到的
	# srctree/SRCARCH，会 arch//Kconfig 自包含失败，见 docs/troubleshooting.md 第 36 节），
	# 最后断言最终 .config；失败即中止，杜绝 0K highmem 内核流出。
	printf '\t@bash $(SCRIPT_DIR)/force-kernel-memory-config.sh --kernel-dir "$(LINUX_DIR)" --subtarget "$(SUBTARGET)" --arch arm\n'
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

# 插入后自检：三处关键行必须恰好各出现一次（防止块内容被改坏、或只插进半截而无察觉）。
# 用 grep -F 做字面整行族匹配，不走正则，避免 $ ( ) 被当元字符。
check_ins_once() {
	n="$(grep -cF "$1" "$TARGET" || true)"
	[ "$n" -eq 1 ] || die "插入后自检失败：期望恰好 1 处，实际 $n 处 —— $1"
}
check_ins_once '@echo "[qsdk-ax5] 内核配置：自动落定未定义（NEW）符号"'
check_ins_once '@$(KERNEL_MAKE) olddefconfig >/dev/null 2>&1 || echo "[qsdk-ax5] 警告：内核 olddefconfig 返回非 0'
check_ins_once '@bash $(SCRIPT_DIR)/force-kernel-memory-config.sh --kernel-dir "$(LINUX_DIR)" --subtarget "$(SUBTARGET)" --arch arm'

log "已插入 NEW 符号自动落定：${TARGET#"$TREE"/}"
log "完成"
