#!/usr/bin/env bash
# fetch-base.sh —— 拉取并固定 QSDK 基线源码树
#
# 用法：
#   ./scripts/fetch-base.sh --variant primary --dest ../qsdk
#   ./scripts/fetch-base.sh --variant ax5     --dest ../qsdk-ax5-src
#   ./scripts/fetch-base.sh --variant primary --dest ../qsdk --reference /mnt/cache/qsdk.git
#
# 说明：QSDK 树的 feeds.conf 使用 src-link，指向树内 ../qca/feeds/*，
#       因此必须整棵克隆，不能只取 target/ 子目录。
set -euo pipefail

# --- 固定基线（commit 短号即可，git 会解析） ---
PRIMARY_REPO="https://github.com/everything411/qsdk"
PRIMARY_BRANCH="ipq60xx"
PRIMARY_COMMIT="5de7531914ee"

AX5_REPO="https://github.com/xmb505/ax5-32bit-wrt"
AX5_BRANCH="Redmi-AX5"
AX5_COMMIT="fa6134e5c4a3"

VARIANT="primary"
DEST=""
REFERENCE=""
COMMIT_OVERRIDE=""
KEEP_DEPTH="0"

log()  { printf '[fetch-base] %s\n' "$*" >&2; }
die()  { printf '[fetch-base][ERROR] %s\n' "$*" >&2; exit 1; }

usage() {
	cat >&2 <<'EOF'
用法: fetch-base.sh --dest <目录> [选项]
  --variant primary|ax5   选择基线（默认 primary）
  --dest DIR              目标目录（必填）
  --commit SHA            覆盖默认 commit
  --repo URL              覆盖默认仓库
  --branch NAME           覆盖默认分支
  --reference GITDIR      本地缓存仓库，加速克隆
  --keep-depth            保留浅克隆（默认拉全分支历史以解析固定 commit）
  -h, --help              显示本帮助
EOF
	exit 0
}

while [ $# -gt 0 ]; do
	case "$1" in
		--variant)   VARIANT="$2"; shift 2 ;;
		--dest)      DEST="$2"; shift 2 ;;
		--commit)    COMMIT_OVERRIDE="$2"; shift 2 ;;
		--repo)      REPO_OVERRIDE="$2"; shift 2 ;;
		--branch)    BRANCH_OVERRIDE="$2"; shift 2 ;;
		--reference) REFERENCE="$2"; shift 2 ;;
		--keep-depth) KEEP_DEPTH="1"; shift ;;
		-h|--help)   usage ;;
		*) die "未知参数：$1（-h 查看用法）" ;;
	esac
done

case "$VARIANT" in
	primary) REPO="$PRIMARY_REPO"; BRANCH="$PRIMARY_BRANCH"; COMMIT="$PRIMARY_COMMIT" ;;
	ax5)     REPO="$AX5_REPO";     BRANCH="$AX5_BRANCH";     COMMIT="$AX5_COMMIT" ;;
	*) die "未知 variant：$VARIANT（可选 primary / ax5）" ;;
esac

[ -n "${REPO_OVERRIDE:-}" ]   && REPO="$REPO_OVERRIDE"
[ -n "${BRANCH_OVERRIDE:-}" ] && BRANCH="$BRANCH_OVERRIDE"
[ -n "$COMMIT_OVERRIDE" ]     && COMMIT="$COMMIT_OVERRIDE"

[ -n "$DEST" ] || die "必须用 --dest 指定目标目录"
command -v git >/dev/null 2>&1 || die "未找到 git"

if [ -e "$DEST" ] && [ -n "$(ls -A "$DEST" 2>/dev/null || true)" ]; then
	die "目标目录已存在且非空：$DEST（请先清空或换目录）"
fi

log "基线：variant=$VARIANT"
log "仓库：$REPO"
log "分支：$BRANCH   commit：$COMMIT"
log "目标：$DEST"

mkdir -p "$(dirname "$DEST")"

CLONE_ARGS=(--single-branch --branch "$BRANCH")
if [ "$KEEP_DEPTH" = "1" ]; then
	CLONE_ARGS+=(--depth 1)
else
	# 无 blob 的部分克隆：只取提交与树对象，克隆体积远小于全量
	CLONE_ARGS+=(--filter=blob:none)
fi
if [ -n "$REFERENCE" ]; then
	log "使用本地缓存：$REFERENCE"
	CLONE_ARGS+=(--reference-if-able "$REFERENCE")
fi

git clone "${CLONE_ARGS[@]}" "$REPO" "$DEST"

(
	cd "$DEST"
	if [ "$KEEP_DEPTH" != "1" ]; then
		# 解析并切到固定 commit；部分克隆会按需拉取该 commit 的 blob
		git fetch --filter=blob:none origin "$COMMIT" 2>/dev/null || true
		git checkout --detach "$COMMIT" 2>/dev/null || git checkout "$COMMIT"
	fi
	HEAD_SHA="$(git rev-parse HEAD)"
	log "已检出 HEAD=$HEAD_SHA"
	if [ "$KEEP_DEPTH" != "1" ]; then
		case "$HEAD_SHA" in
			"$COMMIT"*) : ;;
			*) log "警告：HEAD 与目标 commit 不完全匹配（浅克隆或短号解析差异），请自行确认" ;;
		esac
	fi
)

# --- 结构自检 ---
for f in Makefile rules.mk feeds.conf target/linux/Makefile; do
	[ -e "$DEST/$f" ] || die "基线结构异常，缺少 $f —— 看起来不是完整的 QSDK 树"
done
[ -d "$DEST/target/linux/ipq60xx" ]  || die "缺少 target/linux/ipq60xx，variant 选错？"
[ -d "$DEST/qca/feeds" ]             || log "提示：未发现 qca/feeds，feeds update 可能失败（若为非 QSDK 树可忽略）"

log "完成：基线已就绪于 $DEST"
log "下一步：./scripts/apply-overlays.sh --tree $DEST"
