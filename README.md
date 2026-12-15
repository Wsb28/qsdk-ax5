# 阶段二 cnss2 符号闭包修复（2026-12-15）

## 真机现象
刷阶段二后 LuCI 有 wifi0/wifi1 但 Device not active；串口约 50 条
`qca_ol: Unknown symbol cnss_* (err -2)`，最终 disable radio。

## 真正断点
这些 cnss_* 由前置模块 ipq_cnss2.ko 导出；该 ko 自身有 240 个未定义符号，
其中公开内核树没有承载的有：
1. pcie_set_link_speed / pcie_set_link_width —— 公开 pcie-qcom.c 只有 static
   helper，无 EXPORT_SYMBOL；cnss2 本体是树外模块（Kconfig help 明示），
   内核不编译它、只负责提供符号。
2. ramdump 6 符号 —— drivers/soc/qcom/ramdump.o，CONFIG_IPQ_SUBSYSTEM_RAMDUMP。
3. coresight_abort —— coresight.o，CONFIG_CORESIGHT。
其余 mhi_*/qmi_*/rproc_*/platform_msi_*/pinctrl_* 已由既有配置或平台默认提供。

## 改动（3 个文件，按仓内路径覆盖）
- scripts/patch-vendor-tree.sh：新增「任务3」，把 static helper 提升为全局
  pcie_set_link_speed 并导出；新增/导出 pcie_set_link_width（0x80 Link Control
  的 target link width 字段，保留只读状态位）。幂等、带锚点签名与落盘前断言；
  dry-run 判断已修为 = "1"。
- overlay/target/linux/ipq60xx/ipq60xx_32/config-default：新增
  CONFIG_IPQ_SUBSYSTEM_RAMDUMP=y、CONFIG_CORESIGHT=y、CONFIG_CORESIGHT_CTI=y；
  修正第4条关于 pcie 符号来源的过时注释。
- docs/troubleshooting.md：新增 21.9，记录 nm -u 反查符号提供者的完整方法。

## 验证
- 真实基线内核树沙盘：任务3首次落盘（speed/width 各1定义、2导出行、旧名0），
  二次运行全幂等跳过；--dry-run 不落盘。
- 配置无重复键、无 y/not-set 矛盾；脚本 bash -n 通过。
- C 级真编译依赖完整内核树，交由 CI 全量内核编译兜底。

## 下一步
提交后 Actions 用「阶段 2」重编；刷入后串口不应再出现
pcie_set_link_*、cnss_*、ramdump、coresight_abort 的 Unknown symbol，
wifi0/wifi1 应可 Enable 并关联。
