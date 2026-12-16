# files/

板级资产与运行时脚本。**二进制不入库**（见根 `.gitignore`），只放说明与生成/提取脚本。

> **一个例外（阶段二）**：预编译无线栈整包
> `../overlay/package/network/services/nwrt-wifi/files/rootfs.tgz` 是 10 MB 的二进制 tar，
> 它**随包入库**——因为编译时必须有它，放到外部下载路径会让构建受制于别人仓库是否还在。
> 其哈希与合规口径见本文末「来源与合规」。

> ⚠️ 本目录是**仓内**资产目录，和内核树里的 `target/linux/ipq60xx/files/` 不是一回事。
> 本基线的内核是外部内核树，OpenWrt **不会**把 `target/linux/ipq60xx/files/` 复制进内核树
> （见 `../overlay/README.md`）。要进内核树的设备树等文件，请放 `overlay/qca/src/linux-5.4/...`。

## 提取脚本

| 脚本 | 说明 |
| --- | --- |
| `../scripts/extract-nwrt-assets.sh` | 从现用 Nwrt 固件（UBI 镜像）里提取板级参考件：FIT 内的设备树、`kernel.fit` 与 `rootfs.squashfs` 原始镜像、rootfs 内的 sysupgrade 与校准脚本、IPQ6018 的 `bdwlan` 校准集。UBI 与 FIT 解析都用纯 python3 标准库实现，无额外依赖；解开 rootfs 里的文件需要 `PySquashfsImage`（缺失时只导出 `rootfs.squashfs` 并给提示）。 |

用法：

```sh
scripts/extract-nwrt-assets.sh backup/Nwrt-ipq6018-redmi_ax5-ap.bin out/nwrt-assets
```

## 可提取的参考件（2026-12-14 实测）

| 参考件 | 镜像内来源 | 用途 |
| --- | --- | --- |
| `ax5-ref.dtb`（52,889 B） | FIT `/images/fdt@1` 的 `data` 属性 | 现用固件的板级设备树，用于核对 `chosen/bootargs-append`、分区与无线节点 |
| `platform.sh`、`nand.sh`、`common.sh`、`stage2`、`do_stage2` | `/lib/upgrade/` | sysupgrade 实现参考（`ubiformat` / `ubimkvol` / `ubiupdatevol` 按卷刷写） |
| `read_caldata_to_fs.sh`、`81_load_wifi_board_bin` | `/lib/`、`/lib/preinit/` | 本机 ART 分区取板级校准的路线 |
| `IPQ6018/bdwlan.*`（23 个 64 KiB） | `/lib/firmware/IPQ6018/` | QSDK qca-wifi 栈的板级校准集 |
| `IPQ6018/regdb.bin`、`fw_version.txt` | `/lib/firmware/IPQ6018/` | 监管数据库与固件版本记录 |

> 更正（2026-12-14）：本 Nwrt 镜像用的是 QSDK 专有无线栈（`wifi_3_0.ko`、`qca_ol.ko`、`ath_pktlog.ko`），
> **不含 ath11k 的 `board-2.bin` / `firmware-2.bin`**。原先按名字规划 `extract-ath11k-fw.sh` 取不到东西，
> 已改为上表的通用提取脚本；ath11k 板级数据只在第二目标（换基到主线 6.x）落地时才需要。

## 规划内容

| 子项 | 说明 |
| --- | --- |
| `board-2.bin` | ath11k 板级校准数据，IPQ6018 用。**本 Nwrt 镜像里没有**，仅在第二目标（主线 6.x + ath11k）落地时才有意义。 |
| qca-wifi 板级校准 | 本目标的无线栈是 QSDK 专有 `qca-wifi`，校准走 `/lib/read_caldata_to_fs.sh` 从本机 ART 分区读取，参考集见 `IPQ6018/bdwlan.*`。 |
| `mac80211-regdb` | 监管数据库（若需要）。 |
| init / 热插拔脚本 | 板级特化脚本，如无线上电时序、MAC 处理。 |

## 提取脚本（待补）

- `extract-art.sh`：从机器 ART 分区导出板级校准，作为校准来源的权威副本。

## 来源与合规

- 无线固件与校准文件来自上游 ath11k 固件仓库或本机原厂分区，各自从其许可。
- **例外**：`overlay/package/network/services/nwrt-wifi/files/rootfs.tgz` 是 Qualcomm
  **专有的 qca-wifi 无线栈二进制**（内核模块 + 用户态 + IPQ6018 固件）。它底盘取自
  `xmb505/ax5-32bit-wrt`（`Redmi-AX5` 分支）的同名文件，本仓在其上追加了 NSS 固件（`qca-nss0-retail.bin`/`qca-nss0.bin`）；NSS 内核件当前为「ssdk/dp 走基线内编、drv 随本包带 v17.0 配套预编译件」（现编 drv 与 qca-wifi 的 wifili ABI 不匹配，详见 docs 第 29 节），并参照上游
  `AX5-NwrtKernel` v17.0 rootfs 对齐了四处（预置有效 `caldata.bin`、采用其 `qcawificfg80211.sh`、
  `wireless` 加 `force_hostapd_attach`、恢复 `read_caldata_to_fs.sh` 上游分支写法；详见
  docs/troubleshooting.md 第 24 节），当前 sha256
  `9d53806733e1b8cf7f8abd86cf8deb8330c136b5a549bc29b391985d3032e894`。放进本仓只因
  **编译期必需**（本基线没有 qca-wifi 驱动本体源码，见 `../overlay/README.md`）；
  仅用于个人机器的本地移植，**请勿再分发该文件或含它的固件**。
- 已知可用的 Nwrt 固件仅作**对标与提取来源**，不作为本仓产物再分发。
