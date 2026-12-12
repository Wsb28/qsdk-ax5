# overlay/

对基线的**整文件覆盖**。`scripts/apply-overlays.sh` 会把本目录按同名路径 `rsync` 进源码树。

## 铺设规则

- 本目录内路径 = 源码树内的相对路径，例：
  `overlay/target/linux/ipq60xx/files/.../ipq6018-ax5.dts`
  → `<源码树>/target/linux/ipq60xx/files/.../ipq6018-ax5.dts`
- 覆盖式：若目标已存在，会被本目录版本**整份替换**。基线升级后需重新核对，避免丢掉基线的新改动。

## 当前内容（阶段一）

| 文件 | 类型 | 说明 |
| --- | --- | --- |
| `target/linux/ipq60xx/files/arch/arm64/boot/dts/qcom/ipq6018-ax5.dts` | 新增 | AX5 主设备树：以太网 1WAN+3LAN、QCA8075 PHY、pinctrl、NAND、USB3。 |
| `target/linux/ipq60xx/files/arch/arm64/boot/dts/qcom/ipq6000-xiaomi.dtsi` | 新增 | 小米私有 LED / 按键 / aliases（MAC 指向）/ NAND 分区。 |
| `target/linux/ipq60xx/image/ubinize-ipq60xx_32.cfg` | 新增 | UBI 卷布局：`kernel` / `ubi_rootfs` / `rootfs_data`(autoresize)。 |
| `target/linux/ipq60xx/image/Makefile` | **覆盖** | 比基线多 11 行：为 AX5 生成 `fit-ax5-nand.itb` 与 `*-squashfs-factory.ubi`。 |

## 来源

DTS 与 dtsi 参考自 `xmb505/ax5-32bit-wrt`（`Redmi-AX5` 分支，`GPL-2.0-or-later OR MIT`），做了整理与注释补充。**候选草稿，未经真机编译验证**，落地前必须与本仓所选基线的 `ipq6018.dtsi` / `ipq6018-cpr-regulator.dtsi` 等逐项核对（见 `docs/troubleshooting.md` 的核对清单）。

## 待办

- 阶段二在 DTS 里补 ath11k 无线相关节点（WCSS / Q6 远程处理器 / `wifi` / 供电与时钟 / `qcom,ath11k-calibration-variant`）。
- 核对 NAND 分区定义是否与大分区 MIBIB 完全一致。
