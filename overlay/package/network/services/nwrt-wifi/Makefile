# nwrt-wifi —— QSDK 专有无线栈（qca-wifi）的预编译承载包
#
# 上游原文：xmb505/ax5-32bit-wrt（Redmi-AX5 分支）
#   package/network/services/nwrt-wifi/Makefile，1007 字节。
#   本仓的 Makefile 为逐字节等价的引用（只补中文注释，下面的包定义一字未改）；
#   但同目录 files/rootfs.tgz 已在本仓追加 NSS 固件，并参照上游 AX5-NwrtKernel 分支的
#   v17.0 rootfs 对齐四处：预置有效 lib/firmware/IPQ6018/caldata.bin、采用其
#   qcawificfg80211.sh（私有栈 phy 路径）、etc/config/wireless 加 force_hostapd_attach、
#   read_caldata_to_fs.sh 恢复上游分支写法（见 docs/troubleshooting.md 第 24 节）。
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
#   → 所以 DEPENDS 里的 +kmod-cfg80211-linux 与 +kmod-qca-nss-drv 是硬需求：
#     缺任意一个，qca_ol/umac/wifi_3_0 都加载不进去。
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
	+kmod-cfg80211-linux +kmod-qca-nss-drv +libopenssl +libubus +libuci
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
