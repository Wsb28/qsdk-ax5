#!/usr/bin/env bash
# apply-overlays.sh —— 把本仓 overlay/ 按同名路径铺进基线树
#
# overlay/ 内路径 = 源码树内相对路径；已存在的文件会被整份覆盖。
#
# 重要前提：本 Basline 的内核是「外部内核树」（target/linux/ipq60xx/Makefile 里
# CONFIG_EXTERNAL_KERNEL_TREE 指向仓内 qca/src/linux-5.4），OpenWrt 只把它 ln -s 进
# build_dir，既不套 target/linux/*/patches-*，也不复制 target/linux/*/files/。
# 所以板级设备树必须铺到「内核树内」，即 overlay/qca/src/linux-5.4/arch/...
#
# 铺完还会调用 scripts/patch-vendor-tree.sh 对内核树里「已存在文件」做几处定点登记与适配
# （内核树里的文件没法用 overlay 加一行，只能定点插入）：
#   1) arch/arm/boot/dts/Makefile 的 dtb 列表里加 ipq6018-ax5.dtb；
#   2) drivers/mtd/parsers/{Kconfig,Makefile} 里接上本 overlay 铺入的 SMEM 分区解析器
#      （CONFIG_MTD_QCOM_SMEM_PARTS）——只铺源文件而不登记这两处，等于没编进去；
#   3) 导出 pcie-qcom.c 的 pcie_set_link_speed/width（供树外 ipq_cnss2.ko 解析符号）；
#   4) 宿主 gcc 选项适配（委托 scripts/check-host-gcc-cflags.sh，清掉基线树里当前 gcc 不认识的 -Wno-error=）。
#
# 另外调用 scripts/patch-kernel-config-stage.sh，给内核配置阶段插入一步
# 「NEW 符号自动落定（olddefconfig）」：QSDK 内核树含高通私有符号，目标内核的
# 配置阶段不补这一步，syncconfig 会一次一个地 (NEW) aborted。
#
# 用法：
#   ./scripts/apply-overlays.sh --tree ../qsdk
#   ./scripts/apply-overlays.sh --tree ../qsdk --dry-run
#   ./scripts/apply-overlays.sh --tree ../qsdk --file target/linux/ipq60xx/image/Makefile
set -euo pipefail

TREE=""
DRY_RUN="0"
ONLY_FILES=()
SKIP_VENDOR_PATCH="0"
SKIP_CONFIG_STAGE="0"

log() { printf '[apply-overlays] %s\n' "$*" >&2; }
die() { printf '[apply-overlays][ERROR] %s\n' "$*" >&2; exit 1; }

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SELF_DIR/.." && pwd)"
OVERLAY="$REPO_ROOT/overlay"

usage() {
	cat >&2 <<'EOF'
用法: apply-overlays.sh --tree <源码树> [选项]
  --tree DIR          基线源码树（必填）
  --dry-run           只显示将发生的变化，不落盘
  --file REL          仅铺某一个相对路径（可重复）
  --skip-vendor-patch 跳过收尾的内核树登记（设备树 dtb 列表 + SMEM 分区解析器，默认会执行）
  --skip-config-stage 跳过收尾的内核 NEW 符号自动落定注入（默认会执行）
  -h, --help          显示本帮助
EOF
	exit 0
}

while [ $# -gt 0 ]; do
	case "$1" in
		--tree)              TREE="$2"; shift 2 ;;
		--dry-run)           DRY_RUN="1"; shift ;;
		--file)              ONLY_FILES+=("$2"); shift 2 ;;
		--skip-vendor-patch) SKIP_VENDOR_PATCH="1"; shift ;;
		--skip-config-stage) SKIP_CONFIG_STAGE="1"; shift ;;
		-h|--help)           usage ;;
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
	if [ "${#ONLY_FILES[@]}" -eq 0 ]; then
		check_one "target/linux/ipq60xx/ipq60xx_32/config-default"
		check_one "target/linux/ipq60xx/image/ubinize-ipq60xx_32.cfg"
		check_one "target/linux/ipq60xx/image/Makefile"
		check_one "scripts/mkits.sh"
		check_one "scripts/force-kernel-memory-config.sh"
		check_one "qca/src/linux-5.4/arch/arm/boot/dts/ipq6018-ax5.dts"
		check_one "qca/src/linux-5.4/arch/arm64/boot/dts/qcom/ipq6018-ax5.dts"
		check_one "qca/src/linux-5.4/arch/arm64/boot/dts/qcom/ipq6000-xiaomi.dtsi"
		check_one "qca/src/linux-5.4/drivers/mtd/parsers/qcom_smem_part.c"
		check_one "package/network/services/nwrt-wifi/Makefile"
		check_one "package/network/services/nwrt-wifi/files/rootfs.tgz"

		# 设备树结构守卫：同一节点块内属性必须全部先于子节点。dtc 一旦遇到「属性写在
		# 子节点之后」就以 FATAL 中止整次 dtb 构建（Properties must precede subnodes /
		# Unable to parse input tree），而这种错在 diff 里几乎看不出来，代价却是一整轮
		# 全量编译。板级覆盖 dtsi 的同一属性（status/interrupt-parent 等）属常规写法，
		# 跨块合并不算违规。
		for _dts in \
			"$OVERLAY/qca/src/linux-5.4/arch/arm/boot/dts/ipq6018-ax5.dts" \
			"$OVERLAY/qca/src/linux-5.4/arch/arm64/boot/dts/qcom/ipq6018-ax5.dts" \
			"$OVERLAY/qca/src/linux-5.4/arch/arm64/boot/dts/qcom/ipq6000-xiaomi.dtsi"; do
			[ -f "$_dts" ] || continue
			command -v python3 >/dev/null 2>&1 || die "DTS 结构守卫需要 python3"
			python3 "$SELF_DIR/check-dts-order.py" "$_dts" \
				|| die "设备树结构不合规：属性必须写在子节点之前（见上）"
		done

		# 预编译无线栈整包校验。这是 10 MB 的二进制 tar：被 Git 做换行转换、
		# 传输截断，或被人换成另一个包，都不该继续往下编 —— 一路走到真机才看到
		# "insmod: invalid module format" 的代价太高。这里按 sha256 卡死。
		# 期望值是本仓当前承载包本身（底盘来自上游 xmb505/ax5-32bit-wrt；并参照其“能出双频”的
		# AX5-NwrtKernel v17.0 rootfs 做了四处对齐：预置有效 caldata.bin、采用其
		# qcawificfg80211.sh（私有栈 phy 路径）、wireless 加 force_hostapd_attach、
		# read_caldata_to_fs.sh 恢复上游分支写法。ssdk/dp 由树内自编；drv 因现编件与预编译
		# qca-wifi 的 wifili ABI 不匹配，2026-12-17 起随本包带 v17.0 配套预编译件，见 docs 第 29 节）。
		# 同一值在 .github/workflows/build.yml 也写了一份，改包后两处都要同步。
		WIFI_TGZ="$TREE/package/network/services/nwrt-wifi/files/rootfs.tgz"
		WIFI_TGZ_SHA256="9d53806733e1b8cf7f8abd86cf8deb8330c136b5a549bc29b391985d3032e894"
		_got_sha="$(sha256sum "$WIFI_TGZ" | awk '{print $1}')"
		[ "$_got_sha" = "$WIFI_TGZ_SHA256" ] \
			|| die "nwrt-wifi 的 rootfs.tgz 校验失败：期望 $WIFI_TGZ_SHA256，实际 $_got_sha"

		# 再确认包内确实带着那批 .ko、IPQ6018 固件与用户态工具（而不是空 tar 或错 tar）
		_tar_list="$(tar -tzf "$WIFI_TGZ")" || die "rootfs.tgz 不是可用的 gzip tar"
		for _want in ./lib/modules/5.4.213/qca_ol.ko ./lib/modules/5.4.213/qdf.ko \
			./lib/modules/5.4.213/umac.ko ./lib/modules/5.4.213/wifi_3_0.ko \
			./lib/modules/5.4.213/qca-nss-drv.ko \
			./lib/firmware/IPQ6018/q6_fw.mdt ./lib/firmware/IPQ6018/caldata.bin \
			./lib/firmware/qca-nss0.bin ./lib/firmware/qca-nss0-retail.bin \
			./usr/sbin/cfg80211tool ./lib/wifi/qcawifi.sh; do
			grep -qxF "$_want" <<<"$_tar_list" \
				|| die "rootfs.tgz 内缺少 $_want（包被换过？）"
		done
		log "nwrt-wifi 整包校验通过：sha256 匹配，.ko / 固件 / 用户态工具均在位"
	fi

	# 补可执行位：overlay 里的 *.sh 推到 GitHub 后常常丢掉 +x（网页上传、某些检出
	# 方式都会），而 include/image.mk 的 Image/BuildKernel/MkFIT 是直接以
	# $(TOPDIR)/scripts/mkits.sh 路径执行它的 —— 权限不对会在「镜像阶段最后一步」
	# 才报 Permission denied / Error 126，白等一整轮构建。
	# 这里按目标树内「实际存在」的文件补 +x，不依赖 overlay 源是否带执行位。
	# 两类要补：
	#   1) *.sh —— mkits.sh 等被 include/image.mk 直接以路径执行；
	#   2) base-files/etc/board.d/*（无扩展名）—— preinit 阶段以可执行脚本方式
	#      调用（如 02_network），丢 +x 会静默不跑，表现为驱动在、却无 LAN/WAN。
	while IFS= read -r -d '' _ovsrc; do
		_ovrel="${_ovsrc#"$OVERLAY"/}"
		case "$_ovrel" in
			*.sh | */base-files/etc/board.d/*)
				if [ -e "$TREE/$_ovrel" ]; then
					chmod +x "$TREE/$_ovrel"
					log "补执行位：$_ovrel"
				fi
				;;
		esac
	done < <(find "$OVERLAY" -type f -print0)

	# 内核树登记：全量与 --file 模式都要做，且不依赖脚本的可执行位——
	# GitHub 网页上传（或某些检出方式）会丢可执行位，早前用 `[ -x ... ]` 判定会静默
	# 跳过登记，表现为「Makefile 里没登记 ipq6018-ax5.dtb」却一路编译到内核才报错。
	# 所以这里按存在性判定，并用 bash 显式解释执行。现在登记两处：设备树 dtb 列表 +
	# SMEM 分区解析器（drivers/mtd/parsers 的 Kconfig 与 Makefile）。
	if [ "$SKIP_VENDOR_PATCH" = "0" ]; then
		[ -f "$SELF_DIR/patch-vendor-tree.sh" ] || die "缺 scripts/patch-vendor-tree.sh（无法登记内核树的设备树与 SMEM 分区解析器）"
		log "收尾：登记内核树内的设备树 dtb 列表 + SMEM 分区解析器"
		bash "$SELF_DIR/patch-vendor-tree.sh" --tree "$TREE"

		# 就地断言登记结果：只按文件内容判定，不看脚本权限。这几处任缺一处，构建都会
		# 一路走到底，直到内核启动才表现为「有整片 NAND、无任何分区」；流水线里早停
		# 比真机排查便宜得多。
		KTREE_V=""
		for d in "$TREE"/qca/src/linux-*; do
			[ -d "$d/arch/arm/boot/dts" ] || continue
			KTREE_V="$d"
			break
		done
		[ -n "$KTREE_V" ] || die "找不到内核树（$TREE/qca/src/linux-*），无法断言登记结果"
		grep -qE "^[[:space:]]*ipq6018-ax5\.dtb" "$KTREE_V/arch/arm/boot/dts/Makefile" \
			|| die "内核树 dts/Makefile 未登记 ipq6018-ax5.dtb（登记没生效？）"
		grep -qE "^config[[:space:]]+MTD_QCOM_SMEM_PARTS([[:space:]]|$)" "$KTREE_V/drivers/mtd/parsers/Kconfig" \
			|| die "内核树 drivers/mtd/parsers/Kconfig 未定义 CONFIG_MTD_QCOM_SMEM_PARTS（登记没生效？）"
		grep -q "MTD_QCOM_SMEM_PARTS" "$KTREE_V/drivers/mtd/parsers/Makefile" \
			|| die "内核树 drivers/mtd/parsers/Makefile 未登记 qcom_smem_part.o（登记没生效？）"
		if [ "${#ONLY_FILES[@]}" -eq 0 ]; then
			[ -f "$KTREE_V/drivers/mtd/parsers/qcom_smem_part.c" ] \
				|| die "内核树缺 drivers/mtd/parsers/qcom_smem_part.c（overlay 未铺进去？）"
		fi
		log "登记断言通过：dts/Makefile 的 ipq6018-ax5.dtb + parsers/{Kconfig,Makefile}"
	fi

	# 内核 NEW 符号自动落定注入：与设备树登记同理，按存在性判定 + bash 显式执行，
	# 不依赖脚本的可执行位。QSDK 内核树带私有符号，目标内核的配置阶段若不补这一步，
	# syncconfig 会一次一个地 (NEW) aborted（详见 patch-kernel-config-stage.sh 头注释）。
	if [ "$SKIP_CONFIG_STAGE" = "0" ]; then
		[ -f "$SELF_DIR/patch-kernel-config-stage.sh" ] || die "缺 scripts/patch-kernel-config-stage.sh（无法给内核配置阶段补 NEW 符号自动落定）"
		log "收尾：给内核配置阶段插入 NEW 符号自动落定"
		bash "$SELF_DIR/patch-kernel-config-stage.sh" --tree "$TREE"
		grep -qF '[qsdk-ax5] 内核 NEW 符号自动落定' "$TREE/include/kernel-defaults.mk" \
			|| die "插入后仍未在 include/kernel-defaults.mk 里找到 NEW 符号自动落定标记"
	fi
	log "完成：overlay 已铺入"
else
	log "完成（dry-run）"
fi

log "下一步：./scripts/build.sh --tree $TREE --stage 1"
