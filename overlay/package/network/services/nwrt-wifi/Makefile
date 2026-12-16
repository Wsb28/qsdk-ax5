# nwrt-wifi —— QSDK 专有无线栈（qca-wifi）的预编译承载包
#
# 上游原文：xmb505/ax5-32bit-wrt（Redmi-AX5 分支）
#   package/network/services/nwrt-wifi/Makefile，1007 字节。
#   本仓的 Makefile 沿上游包定义（只补中文注释），唯一一处实质改动是 DEPENDS 里
#   去掉 +kmod-qca-nss-drv：NSS 内核三件套改由本包自带，两边都装会撞 opkg 文件冲突。
#   同目录 files/rootfs.tgz 已在本仓追加 NSS 固件，并参照上游 AX5-NwrtKernel 分支的
#   v17.0 rootfs 对齐四处：预置有效 lib/firmware/IPQ6018/caldata.bin、采用其
#   qcawificfg80211.sh（私有栈 phy 路径）、etc/config/wireless 加 force_hostapd_attach、
#   read_caldata_to_fs.sh 恢复上游分支写法（见 docs/troubleshooting.md 第 24 节）。
#
# 2026-12-16 补入 NSS 内核三件套（治 osif_nss_wifi_soc_setup 的 "nss register id -1"）：
#   真机日志显示：NSS 核本身完全正常（"nss core 0 booted successfully"，
#   "fw of size 861416" 即 12.2 固件），QMI WLFW / regdb / bdwlan 全过，但
#   qca-wifi 在 osif_nss_wifi_soc_setup() 仍拿 "nss register id -1 nss config 3
#   Target Type 19"，紧接着 b15_dma_inv_range Oops（Modules linked in 里
#   qca_nss_drv / qca_nss_dp / qca_ssdk 都在）。换 12.1->12.2 固件崩溃点一字未变，
#   所以根因不在固件版本，而在内核侧那颗 NSS 驱动：基线内编的 qca_nss_drv 与包内
#   预编译 qca-wifi（NWRT QSDK 12.2）的 wifili 数据面接口不配套。
#   现从同一参照件 AX5-NwrtKernel v17.0 rootfs 原样取整套预编译件（vermagic 同为
#   5.4.213 SMP preempt mod_unload ARMv7 p2v8，sha 已逐字核对）：
#     lib/modules/5.4.213/qca-ssdk.ko    （交换芯片，无外部依赖）
#     lib/modules/5.4.213/qca-nss-dp.ko  （depends qca-ssdk，EDMA 网口）
#     lib/modules/5.4.213/qca-nss-drv.ko （depends qca-nss-dp,qca-ssdk，NSS 核心）
#   并补 init.d/qca-ssdk、init.d/qca-nss-drv 两个实体脚本（包内 rc.d 的
#   S16qca-ssdk / S70qca-nss-drv 原本是指向缺失实体的悬空软链）。加载由
#   S11qcawifi-config-cmd 的 boot_dependency() 按 ssdk->dp->drv 顺序 insmod，
#   每步都有 [ -f /lib/modules/*/xxx.ko ] 存在判断 —— 不依赖基线 feed 包的
#   /etc/modules.d 条目，所以那三包可以整包关掉。
#   符号闭包（逐名核对，不是抽样）：qca-nss-drv.ko 共 157 个未定义符号，其中 9 个
#   由**同一套** dp/ssdk 提供 —— nss_dp_get_netdev_by_nss_if_num /
#   nss_dp_is_in_open_state / nss_dp_override_data_plane / nss_dp_receive /
#   nss_dp_restore_data_plane / nss_dp_start_data_plane / nss_phy_tstamp_rx_buf
#   （dp）与 ppe_vsi_alloc / ppe_vsi_free（ssdk），其余 148 个全部由内核导出。
#   三颗是配套件，必须成套装、不能与基线内编的那三颗混用。
#   qca_ol / umac / wifi_3_0 的 nss_* 未定义引用在 drv 导出集合中缺失数为 0
#   （nss_register_wifili_if / nss_wifili_thread_scheme_alloc 等 wifi3.0 全套都在）。
#   配套改动：configs/diffconfig-stage2 关掉基线的 kmod-qca-nss-{dp,ssdk-nohnat,drv}
#   （同名同路径，两边都装会撞 opkg 的 check_data_file_clashes）。
#   ecm/bridge-mgr/pppoe/vlan/macsec/mcs 等加速件非无线启动必需，本次不引入。
#
# 上游自述：Binary port of the proprietary QSDK WiFi stack, extracted from a
#   running NWRT (QSDK 12.2, ipq60xx_32) install. vermagic matches our kernel
#   (5.4.213 SMP preempt mod_unload ARMv7 p2v8), so the modules load as-is.
#
# 为什么走"预编译"而不是源码：
#   本基线（everything411/qsdk @ ipq60xx）没有 qca-wifi 驱动本体的源码 ——
#   qca/src/qca-wifi/ 下只有一个 telemetry_agent/ 子目录，feeds.conf 里那条
#   src-link wlan ../qca/feeds/wlan 指向的目录在树里也不存在。
#   驱动编不出来，只能引用上游编好的模块。性质等同于厂商固件直接带射频固件
#   二进制（先例：斐讯 K3 直接用 brcmfmac4366c-pcie.bin）。
#
# 与本仓内核的匹配性（本仓已逐项复核，不是照搬就信）：
#   - 内核树 qca/src/linux-5.4/Makefile：VERSION=5 / PATCHLEVEL=4 / SUBLEVEL=213；
#     且 target/linux/ipq60xx/Makefile 会从外部内核树重算 LINUX_VERSION，
#     所以实际内核就是 5.4.213（include/kernel-version.mk 里那个滞后的 .86
#     不参与，别被它误导）；
#   - target/linux/ipq60xx/config-5.4：CONFIG_PREEMPT=y、CONFIG_PREEMPTION=y；
#   - 32 位子目标 ipq60xx_32：ARCH=arm / cortex-a7 -> ARMv7；
#   - 包内 .ko 的 vermagic 实测（qdf/qca_ol/wifi_3_0 三颗均为）：
#     "5.4.213 SMP preempt mod_unload ARMv7 p2v8"。
#   六项（版本 / SMP / preempt / mod_unload / ARMv7 / p2v8）全部对上，可直接 insmod。
#
# 模块的真实依赖（读包内 .ko 的 depends= 字段得到，不是另行约定）：
#   qdf.ko        -> cfg80211
#   umac.ko       -> qdf,cfg80211,qca-nss-drv,mem_manager
#   qca_ol.ko     -> umac,qdf,ipq_cnss2,qca-nss-drv,mem_manager,cfg80211
#   wifi_3_0.ko   -> qca_ol,qdf,qca-nss-drv,umac,cfg80211
#   ath_pktlog.ko -> umac,qdf
#   monitor.ko    -> qca_ol,wifi_3_0,qdf,umac
#   ipq_cnss2.ko / mem_manager.ko -> 无外部依赖
#   → 所以 +kmod-cfg80211-linux 是硬需求，缺它 qdf 都起不来。
#     qca-nss-drv 同样是硬需求，但**不由基线的 kmod-qca-nss-drv 提供**：本包自带
#     v17.0 的 qca-ssdk.ko / qca-nss-dp.ko / qca-nss-drv.ko。故 DEPENDS 里不写
#     +kmod-qca-nss-drv —— 两边都装会在 opkg check_data_file_clashes 处直接失败。
#
# cfg80211 为什么不从包里带：包里没有 cfg80211.ko（.ko 只有上面 8 颗）。它由
#   package/kernel/linux/modules/wireless.mk 的 KernelPackage/cfg80211-linux
#   从内核树 net/wireless/ 现编 —— 与本内核同源，vermagic 天然对齐，比塞一颗
#   外来 .ko 稳；顺带把 CONFIG_CFG80211_WEXT=y 打开。
#
# 许可：qca-wifi 内核模块与其用户态均为 Qualcomm 专有二进制，上游仓库亦按原样
#   分发。本仓只做原样承载、不改其中任何字节；再分发前请自行确认授权。

include $(TOPDIR)/rules.mk

PKG_NAME:=nwrt-wifi
PKG_VERSION:=7682368
PKG_RELEASE:=1

include $(INCLUDE_DIR)/package.mk

define Package/nwrt-wifi
  SECTION:=net
  CATEGORY:=Network
  TITLE:=Proprietary QSDK WiFi stack (qca_ol/umac, hostapd, firmware)
  DEPENDS:=@TARGET_ipq60xx_ipq60xx_32 \
	+kmod-cfg80211-linux +libopenssl +libubus +libuci
endef

define Package/nwrt-wifi/description
  qca-wifi (qca_ol/umac/qdf), qca-hostapd, wpa_supplicant, cnss2,
  IPQ6018 firmware and the QCSDK init/config glue, extracted from a
  working NWRT build for Redmi AX5.
endef

define Build/Compile
endef

define Package/nwrt-wifi/extra_provides
	echo cfg80211.ko
endef

define Package/nwrt-wifi/install
	tar -xzf ./files/rootfs.tgz -C $(1)
endef

$(eval $(call BuildPackage,nwrt-wifi))
