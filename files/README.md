# files/

板级资产与运行时脚本。**二进制不入库**（见根 `.gitignore`），只放说明与生成/提取脚本。

> ⚠️ 本目录是**仓内**资产目录，和内核树里的 `target/linux/ipq60xx/files/` 不是一回事。
> 本基线的内核是外部内核树，OpenWrt **不会**把 `target/linux/ipq60xx/files/` 复制进内核树
> （见 `../overlay/README.md`）。要进内核树的设备树等文件，请放 `overlay/qca/src/linux-5.4/...`。

## 规划内容

| 子项 | 说明 |
| --- | --- |
| `board-2.bin` | ath11k 板级校准数据，IPQ6018 用。约 9.4KB 量级。优先从**原厂 ART 分区**提取，或从已知可用的 Nwrt 固件镜像中取。 |
| `ath11k firmware` | IPQ6018/hw1.0 固件（`firmware-2.bin`、`board-2.bin` 等），随固件包安装。 |
| `mac80211-regdb` | 监管数据库（若需要）。 |
| init / 热插拔脚本 | 板级特化脚本，如无线上电时序、MAC 处理。 |

## 提取脚本（待补）

- `extract-ath11k-fw.sh`：从现用 Nwrt 固件 `Nwrt-ipq6018-redmi_ax5-ap.bin`（UBI）中提取 ath11k 固件与 `board-2.bin`，用于比对与复用。
- `extract-art.sh`：从机器 ART 分区导出板级校准，作为校准来源的权威副本。

## 来源与合规

- 无线固件与校准文件来自上游 ath11k 固件仓库或本机原厂分区，各自从其许可；本仓不分发闭源 qca-wifi 组件。
- 已知可用的 Nwrt 固件仅作**对标与提取来源**，不作为本仓产物再分发。
