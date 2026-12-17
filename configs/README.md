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
| `../overlay/target/linux/ipq60xx/ipq60xx_32/config-default` | **内核侧配置**（子目标 `config-default`，随 overlay 铺入）：**只**落定「只在 `ARCH=arm` 下可见、通用/目标配置里都没有值」的符号（`ARCH_MULTIPLATFORM`、`ARCH_MULTI_V7`、`CPU_V7`、`VFP`、`NEON`，以及 QSDK 私有符号）。**上游已写过的符号一律不要重复写**；顶层 `.config` 已有 `CONFIG_KERNEL_*` 同名项的符号（`IPQ_MEM_PROFILE`/`ARCH_IPQ256M`/`KEXEC`/`CRASH_DUMP`）一律写在 `diffconfig-*`，写这里会被覆盖（见 `../docs/troubleshooting.md` 第 32 节） | 全部阶段（随 overlay） |
| `diffconfig-stage1` | 无无线过渡件：32 位目标 + NAND/UBI + LuCI，并明确不开 ath11k / qca-wifi | 阶段一 |
| `diffconfig-stage2` | 在 stage1 基础上接入 **QSDK 专有无线栈**：`nwrt-wifi`（预编译整包）+ 内核树版 `kmod-cfg80211-linux`，并**选上**基线内编的 `kmod-qca-nss-{dp,ssdk-nohnat,drv}`（承载包已不再自带这三颗 `.ko`，改由树内自编提供，与预编译 qca-wifi 同源；缺一颗 `build.sh` 直接失败，见 `../docs/troubleshooting.md` 第 27 节）。**不切 ath11k、不用 backports** —— IPQ6000 的无线就是 QCA 私有栈，理由与匹配性核对见 `../README.md` 与 `../overlay/README.md` | 阶段二 |
| `diffconfig-stage3`（待补） | 在 stage2 基础上接入 NSS 硬件加速与 CPU 调频 | 阶段三 |

**必须先落定目标**：QSDK 的 `ipq60xx` 目标下有 `generic`（64 位，`CONFIG_ARM64=y`）与 `ipq60xx_32`（32 位，`cortex-a7`）两个子目标；空 `.config` 时 `make defconfig` 会默认落到 `generic`，编出的内核与固件架构不符。`seed-targets.config` 就是为这件事存在的。

## 注意

- QSDK 的 IPQ 目标是 **32 位**（`ipq60xx_32`，`ARCH=arm`、`cortex-a7`）。配置完成后 `build.sh` 会用 `CONFIG_TARGET_SUBTARGET="..."` 做硬校验，非 `ipq60xx_32` 直接失败。
- 配置里不要混入本机路径（`CONFIG_TARGET_ROOTFS_...` 之类的绝对路径），否则他人拉取后无法复现。
- 阶段二已给出 `diffconfig-stage2`（无线）；它**是阶段一的超集**，`build.sh` 只合并指定文件本身、不叠加 stage1，所以阶段一那些行必须在这里再写一遍。阶段三的差量在首次编译跑通后再用源码树里的 `scripts/diffconfig.sh` 导出，避免提交未经构建验证的 `.config`。
- **别把两层配置搞混，也别以为子目标层最大**：本目录的 `diffconfig-*` 改的是 OpenWrt 顶层 `.config`
  （目标、软件包、rootfs 形态），内核选项一般由子目标的 `config-default` 负责
  （如 `ipq60xx_32/config-default`，见 `../overlay/README.md`）。
- **但顶层 `.config` 里的 `CONFIG_KERNEL_*` 优先级最高**：`Kernel/Configure/Default` 会把顶层 `.config` 里
  所有 `CONFIG_KERNEL_*` 去前缀后**追加到内核配置末尾**（后行覆盖前行），因此对「`config/Config-kernel.in`
  里已定义、且基线顶层 `.config` 已给过值的符号」（如 `KERNEL_IPQ_MEM_PROFILE`、`KERNEL_ARCH_IPQ256M`、
  `KERNEL_KEXEC`、`KERNEL_CRASH_DUMP`），**必须写在 `diffconfig-*` 里**，写进子目标 `config-default`
  会被无声压掉。踩过的例子见 `../docs/troubleshooting.md` 第 32 节。
- 判据是最终内核 `.config` 而不是「写在哪个文件里」：改完跑 `scripts/verify-kernel-config.sh`。
- **内核报 `(NEW) aborted!` 时别只补一个**：`syncconfig` 一遇到未落定符号就立即中止，
  每次只暴露一个，逐个补等于打地鼠。两件事：
  - 现在已在**内核配置阶段**注入了一步自动落定（`scripts/patch-kernel-config-stage.sh`
    给 `include/kernel-defaults.mk` 的 `Kernel/Configure/Default` 加一个 `olddefconfig`），
    新符号按 Kconfig 默认值补齐，正常情况不会再中止；
  - 仍要排查时跑 `scripts/verify-kernel-config.sh`，它用「集合差」列出**全部**未落定符号
    （把 `.config` 复制到临时文件、以 `KCONFIG_CONFIG` 跑 `conf --olddefconfig`，再与原
    `.config` 做符号集合差），逐条补进
    `overlay/target/linux/ipq60xx/ipq60xx_32/config-default` 末尾即可。
- **别把上游已有的符号再写一遍**：写上游已置 `=y` 的符号通常只是冗余；但若上游是
  `# CONFIG_X is not set` 而本仓改成 `CONFIG_X=y`，就等于**改了上游取值**，还可能展开
  一整个配置菜单、在 `CONFIG_EXPERT=y` 之下引出新的 (NEW) 符号。踩过的例子：补
  `CONFIG_VT=y` 会把通用配置的 `# CONFIG_VT is not set` 翻成打开，多出 `CONSOLE_TRANSLATIONS`，
  让 syncconfig 中止（见 `docs/troubleshooting.md` 第十节）。
