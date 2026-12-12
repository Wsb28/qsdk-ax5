# 排障记录

## 一、"编出来没有无线"的四步定位

按顺序查，别跳步——每步都能独立排除一类原因：

1. **驱动是否编入**：`ls /lib/modules/$(uname -r)/ | grep ath11k` 或 `dmesg | grep -i ath11k`。
   若模块在但报 `failed to load firmware`，是第 2 步。
2. **固件与校准**：确认 `/lib/firmware/IPQ6018/hw1.0/` 下有 `firmware-2.bin` 等，且 `board-2.bin` 里的板级条目匹配本机（`ath11k` 的 `qmi-board-id` / `bus` 与 DTS 的 `qcom,ath11k-calibration-variant` 对应）。
3. **DTS 无线节点**：`ipq6018-ax5.dts` 目前**不含** WCSS / Q6 / wifi 节点，属已知缺口（见文件头 TODO）。缺节点时驱动无法 attach 射频。
4. **内存档位**：256MB 机上若不限制 Q6/NSS 预留，可能起不来或起来就 OOM。

## 二、DTS 落地前的核对清单

`overlay/` 里的 DTS 是**候选草稿**，套用前逐项与所选基线核对：

- [ ] `#include` 的 `ipq6018.dtsi`、`ipq6018-cpr-regulator.dtsi` 在基线树内存在且路径一致
- [ ] `qcom,msm-id` 的值与本机 bootloader 期望一致
- [ ] `chosen/bootargs` 是否与基线的镜像配方耦合（本仓草稿把 bootargs 写在 DTS 内）
- [ ] NAND 分区（`qcom,smem-part`）与大分区 MIBIB 一致 —— **不一致会刷成砖**
- [ ] dp1..dp4 的 `reg`、`qcom,phy-mdio-addr`、`label` 与实物口序一致
- [ ] LED / 按键 GPIO 号与实物一致（`gpio29/30/31/32`、`gpio19`）

## 三、常见坑

| 现象 | 可能原因 | 处理 |
| --- | --- | --- |
| 刷完不启动 | DTS 与分区不匹配 / 镜像超尺寸 | 不死 U-Boot 回刷；查 `sizecheck` 警告 |
| 起 LuCI 但无 WAN | switch/dp 端口映射与实物不符 | 核对 `switch_*_bmp` 与 `port@N` |
| 只有 2.4G 没 5G | 5G 那路射频（QCN5052）校准缺失 | 补 `board-2.bin`，核 `calibration-variant` |
| `ath11k` 报 firmware 加载失败 | 固件版本/路径不符 | 换 ath11k-firmware 源到 codelinaro 版本 |
| 编出来内核特别大 | 误开了调试选项 | 查 `.config` 里 KASAN / DEBUG |

## 四、证据留存

每次刷写与启动，保留：

- 串口完整启动日志（从 U-Boot 到登录提示符）
- `cat /proc/mtd`、`cat /proc/cmdline`
- 刷入的镜像名与 `sha256`
