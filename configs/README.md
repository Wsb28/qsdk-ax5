# configs/

本目录存放**可复现构建配置**。目标是把「哪一套软件包被编进了固件」这件事变成版本可控的文本，而不是靠手工在 `menuconfig` 里点。

## 两种形态

| 文件 | 内容 | 生成方式 |
| --- | --- | --- |
| `defconfig-<stage>` | 完整 `.config`（从 `make defconfig` + menuconfig 后导出） | 在源码树执行 `make defconfig` 后 `cp .config ../configs/defconfig-<stage>` |
| `diffconfig-<stage>` | 相对基线 defconfig 的差量 | 在源码树执行 `./scripts/diffconfig.sh > ../configs/diffconfig-<stage>` |

**优先用 `diffconfig`**：它只记录与基线的差异，基线漂移时冲突面最小。

## 规划中的配置

- `diffconfig-stage1`：**无无线过渡件**。关闭 ath11k / mac80211 / Q6 / NSS 无线相关包，保留有线与 LuCI 基础。
- `diffconfig-stage2`：在 stage1 基础上打开 ath11k、IPQ6018 固件、`board-2.bin`，并施加 256MB 内存档位。
- `diffconfig-stage3`：在 stage2 基础上接入 NSS 硬件加速与 CPU 调频。

## 注意

- QSDK 的 IPQ 目标是 **32 位**（`ipq60xx_32`，`ARCH=arm`、`cortex-a7`），导出配置前先确认 `.config` 里 `CONFIG_TARGET_..._32=y`。
- 配置里不要混入本机路径（`CONFIG_TARGET_ROOTFS_...` 之类的绝对路径），否则他人拉取后无法复现。
- 首次编译尚未跑通前，本目录为空占位，勿提交不完整的 `.config`。
