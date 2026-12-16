#!/usr/bin/env bash
# check-host-gcc-cflags.sh —— 体检（并可清理）基线树里「当前宿主 gcc 不认识」的 -Wno-error= 选项
#
# 为什么需要它：
#   xmb505 树的 package/libs/libjson-c/Makefile 第 33 行无条件写了
#     HOST_CFLAGS += -Wno-implicit-fallthrough -Wno-error=calloc-transposed-args
#   -Wcalloc-transposed-args 是 GCC 14 才引入的警告名。GCC 11/12/13（GitHub 的
#   ubuntu-22.04 runner 是 11.4.0）遇到「未知警告名的 -Wno-error=」不是给警告，
#   而是直接致命报错：
#     cc1: error: '-Wno-error=calloc-transposed-args': no option '-Wcalloc-transposed-args'
#   于是 json-c 的 host 版 configure 判「C compiler cannot create executables」
#   （.configured Error 77 → package_compile Error 2），整条全量构建在宿主包阶段就
#   断掉，跟内核、无线栈、NSS 都无关（实证见 docs/troubleshooting.md 第 28 节）。
#
# 它做什么：
#   把「候选文件里出现的每个 -Wno-error=<名字>」逐个交给宿主 gcc 探测（编译一个空
#   程序）；宿主 gcc **认识**的原样保留（例如将来 runner 升到 GCC 14），**不认识**的
#   才判为隐患。默认只报告（体检）；加 --fix 才就地把隐患清掉。
#
#   候选文件 = 定点 package/libs/libjson-c/Makefile + package/、include/、rules.mk 下
#   含 -Wno-error= 的 Makefile/*.mk（跳过 feeds/、build_dir/），一次把同类隐患扫全。
#
# 为什么单独成脚本：
#   scripts/patch-vendor-tree.sh 的「宿主 GCC 适配」任务委托本脚本执行，本地与云端
#   共用同一份探测逻辑，避免两处实现各自演化后对同一棵树给出不同判定。也可以在拉完
#   基线、正式构建之前单独跑一次做体检（退出码非 0 表示该树会让当前 runner 挂）。
#
# 用法：
#   ./scripts/check-host-gcc-cflags.sh --tree ../qsdk             # 只体检，不改文件
#   ./scripts/check-host-gcc-cflags.sh --tree ../qsdk --fix       # 体检并就地清除隐患
#
# 退出码：
#   0   全部选项与宿主 gcc 相容；或 --fix 执行后已相容
#   1   体检发现「宿主 gcc 不认识」的选项（未改文件；--fix 可清除）
#   2   参数或环境错误
set -euo pipefail

TREE=""
MODE="check"   # check | fix

log() { printf '[check-host-gcc-cflags] %s\n' "$*" >&2; }
die() { printf '[check-host-gcc-cflags][ERROR] %s\n' "$*" >&2; exit 2; }

usage() {
	cat >&2 <<'EOF'
用法: check-host-gcc-cflags.sh --tree <源码树> [选项]
  --tree DIR   基线源码树（必填）
  --fix        就地把「宿主 gcc 不认识」的 -Wno-error= 选项清除（默认只体检，不动文件）
  --dry-run    等价于默认（只体检）
  -h, --help   显示本帮助

退出码: 0=全部相容（或 --fix 后已相容）；1=体检发现隐患；2=参数/环境错误
EOF
	exit 0
}

while [ $# -gt 0 ]; do
	case "$1" in
		--tree)    TREE="$2"; shift 2 ;;
		--fix)     MODE="fix"; shift ;;
		--dry-run) MODE="check"; shift ;;
		-h|--help) usage ;;
		*) die "未知参数：$1（-h 查看用法）" ;;
	esac
done

[ -n "$TREE" ] || die "必须用 --tree 指定源码树"
[ -d "$TREE" ] || die "源码树不存在：$TREE"

if ! command -v gcc >/dev/null 2>&1; then
	log "警告：宿主没有 gcc，无法探测 -Wno-error= 兼容性，本次跳过（正常构建本就需要 gcc）"
	exit 0
fi

# 行数一律用 awk 的 NR 数：它把「末行没有换行符」也算一行，断言比 wc -l 稳。
line_count() { awk 'END { print NR }' "$1"; }

TMP_P="$(mktemp -d)"
cleanup() { [ -n "$TMP_P" ] && rm -rf "$TMP_P"; }
trap cleanup EXIT

PROBE_C="$TMP_P/gcc_probe.c"
PROBE_O="$TMP_P/gcc_probe.o"
printf 'int main(void){return 0;}\n' > "$PROBE_C"

log "宿主 gcc：$(gcc -dumpversion 2>/dev/null || echo unknown)"
log "模式：$([ "$MODE" = "fix" ] && echo '体检 + 就地清除（--fix）' || echo '只体检（不改文件）')"

# ---------- 收候选文件 ----------
FILES=()
f="$TREE/package/libs/libjson-c/Makefile"
[ -f "$f" ] && FILES+=("$f")

ROOTS=()
[ -d "$TREE/package" ] && ROOTS+=("$TREE/package")
[ -d "$TREE/include" ] && ROOTS+=("$TREE/include")
[ -f "$TREE/rules.mk" ] && ROOTS+=("$TREE/rules.mk")
if [ "${#ROOTS[@]}" -gt 0 ]; then
	while IFS= read -r x; do
		[ -n "$x" ] && FILES+=("$x")
	done < <(grep -rlE --include='Makefile' --include='*.mk' \
			--exclude-dir=feeds --exclude-dir=build_dir \
			-- '-Wno-error=[A-Za-z0-9_-]+' "${ROOTS[@]}" 2>/dev/null || true)
fi

# 去重（保持首次出现顺序）
UNIQ=()
for item in "${FILES[@]}"; do
	dup=0
	for f in "${UNIQ[@]}"; do
		[ "$f" = "$item" ] && { dup=1; break; }
	done
	[ "$dup" = "0" ] && UNIQ+=("$item")
done

if [ "${#UNIQ[@]}" -eq 0 ]; then
	log "候选范围里没有 -Wno-error= 选项（$TREE 不像含包层的 QSDK 树？），无需处理"
	log "结论：无隐患"
	exit 0
fi
log "候选文件：${#UNIQ[@]} 个"

# ---------- 逐文件探测 ----------
changed=0
total_opt=0
bad_opt=0
for f in "${UNIQ[@]}"; do
	[ -f "$f" ] || continue
	names="$(grep -oE -- '-Wno-error=[A-Za-z0-9_-]+' "$f" | sort -u || true)"
	[ -n "$names" ] || continue

	DROP=()
	while IFS= read -r opt; do
		[ -n "$opt" ] || continue
		total_opt=$((total_opt + 1))
		if gcc "$opt" -c "$PROBE_C" -o "$PROBE_O" >/dev/null 2>&1; then
			log "  [保留] $opt（宿主 gcc 认识）@ ${f#"$TREE"/}"
		else
			bad_opt=$((bad_opt + 1))
			log "  [致命] $opt（宿主 gcc 不认识）@ ${f#"$TREE"/}"
			DROP+=("$opt")
		fi
	done <<< "$names"

	if [ "${#DROP[@]}" -eq 0 ]; then continue; fi

	if [ "$MODE" != "fix" ]; then
		log "  体检：${f#"$TREE"/} 需要清除 ${DROP[*]}（加 --fix 执行）"
		changed=1
		continue
	fi

	BEFORE="$TMP_P/fix.before"
	AFTER="$TMP_P/fix.after"
	cp "$f" "$BEFORE"

	SEDARGS=()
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
	log "  已清除 ${DROP[*]} @ ${f#"$TREE"/}"
	echo "---- ${f#"$TREE"/} 改动预览 ----" >&2
	diff -u "$BEFORE" "$f" >&2 || true
	changed=1
done

# ---------- 结论 ----------
if [ "$changed" = "0" ]; then
	log "结论：宿主 gcc 与树内全部 -Wno-error= 选项相容（共探测 $total_opt 个），无需改动"
	exit 0
fi

if [ "$MODE" = "fix" ]; then
	log "结论：已清除宿主 gcc 不认识的 -Wno-error= 选项（共探测 $total_opt 个唯一选项）"
	exit 0
fi

log "结论：发现 $bad_opt 处宿主 gcc 不认识的 -Wno-error= 选项（共探测 $total_opt 个）；用 --fix 清除"
exit 1
