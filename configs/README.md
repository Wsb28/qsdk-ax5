# configs/

本目录存放**可复现构建配置**。目标是把「哪一套软件包被编进了固件」这件事变成版本可控的文本，而不是靠手工在 `menuconfig` 里点。

## 两种形态

| 文件 | 内容 | 生成方式 |
| --- | --- | --- |
| `defconfig-<stage>` | 完整 `.config`（从 `make defconfig` + menuconfig 后导出） | 在源码树执行 `make defconfig` 后 `cp .config ../configs/defconfig-<stage>` |
| `diffconfig-<stage>` | 相对基线 defconfig 的差量 | 在源码树执行 `./scripts/diffconfig.sh > ../configs/diffconfig-<stage>` |

**优先用 `diffconfig`**：它只记录与基线的差异，基线漂移时冲突面最小。

## 已提供的配置

| 文件 | 作用 | 用在哪个阶段 |
| --- | --- | --- |
| `seed-targets.config` | **目标种子**：把子目标落定为 32 位 `ipq60xx_32`。`build.sh` 在 `.config` 为空时自动写入，随后 `make defconfig` 会保留该选择 | 全部阶段（前置） |
| `../overlay/target/linux/ipq60xx/ipq60xx_32/config-default` | **内核侧配置**（子目标 `config-default`，随 overlay 铺入）：落定只在 `ARCH=arm` 下可见、通用配置里没有值的符号（`ARCH_MULTIPLATFORM`、`ARCH_MULTI_V7`、`CPU_V7`、`VFP`、`NEON`…），否则内核 `syncconfig` 会交互式提问并中止 | 全部阶段（随 overlay） |
| `diffconfig-stage1` | 无无线过渡件：32 位目标 + NAND/UBI + LuCI，并明确不开 ath11k / qca-wifi | 阶段一 |
| `diffconfig-stage2`（待补） | 在 stage1 基础上打开 ath11k、IPQ6018 固件与 `board-2.bin`，并施加内存档位 | 阶段二 |
| `diffconfig-stage3`（待补） | 在 stage2 基础上接入 NSS 硬件加速与 CPU 调频 | 阶段三 |

**必须先落定目标**：QSDK 的 `ipq60xx` 目标下有 `generic`（64 位，`CONFIG_ARM64=y`）与 `ipq60xx_32`（32 位，`cortex-a7`）两个子目标；空 `.config` 时 `make defconfig` 会默认落到 `generic`，编出的内核与固件架构不符。`seed-targets.config` 就是为这件事存在的。

## 注意

- QSDK 的 IPQ 目标是 **32 位**（`ipq60xx_32`，`ARCH=arm`、`cortex-a7`）。配置完成后 `build.sh` 会用 `CONFIG_TARGET_SUBTARGET="..."` 做硬校验，非 `ipq60xx_32` 直接失败。
- 配置里不要混入本机路径（`CONFIG_TARGET_ROOTFS_...` 之类的绝对路径），否则他人拉取后无法复现。
- 阶段二、三的差量，在首次编译跑通后再用源码树里的 `scripts/diffconfig.sh` 导出，避免提交未经构建验证的 `.config`。
- **别把两层配置搞混**：本目录的 `diffconfig-*` 改的是 OpenWrt 顶层 `.config`（目标、软件包、rootfs 形态）；
  内核选项由子目标的 `config-default` 负责（如 `ipq60xx_32/config-default`，见 `../overlay/README.md`）。
  内核 `syncconfig` 的交互式提问只认后者，往前者里塞内核符号**不生效**。
  （细节：`Kernel/Configure/Default` 确实会把顶层 `.config` 里**已存在**的 `CONFIG_KERNEL_*`
  转成同名内核符号，但这只对 OpenWrt Kconfig 里**定义过**的 `CONFIG_KERNEL_*` 成立；
  内核私有符号不属于这一类，只能写进内核配置文件。）
- **内核报 `(NEW) aborted!` 时别只补一个**：`syncconfig` 一遇到未落定符号就立即中止，
  每次只暴露一个。跑 `scripts/verify-kernel-config.sh` 会列出**全部**未落定符号
  （它调用 `conf --listnewconfig`），逐条补进
  `overlay/target/linux/ipq60xx/ipq60xx_32/config-default` 末尾即可。
