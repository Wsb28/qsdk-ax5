# patches/

对基线的**补丁**，按主题编号。与 `overlay/` 的分工：

- `overlay/`：**整文件覆盖**，用于新增文件（DTS、ubinize 配置）或改动密集、覆盖比打补丁更稳的文件（`image/Makefile`）。
- `patches/`：**行级补丁**，用于在基线已有文件上做小改动，保留上下文，基线漂移时容易 rebase。

## ⚠️ 本基线当前不套用本目录（2026-12-13 核实）

本仓所选基线把内核做成**外部内核树**：`target/linux/ipq60xx/Makefile` 里
`CONFIG_EXTERNAL_KERNEL_TREE` 指向仓内 `qca/src/linux-5.4`，OpenWrt 在
`include/kernel-defaults.mk` 的 `Kernel/Prepare/Default`（外部树分支）只做 `ln -s`，
**不调用 `Kernel/Patch`**；而 `Kernel/Patch/Default` 才是套补丁、并复制
`target/linux/*/files/` 的地方（见 `include/quilt.mk`）。于是：

- 放在本目录的 `.patch` **不会被套用**；
- 想把文件放进内核树，只能直接铺在 `overlay/qca/src/linux-5.4/...`；
- 想给内核树里**已有文件**加一行，用 `scripts/patch-vendor-tree.sh`（幂等、带锚点校验）。

哪天基线换成「下载内核 tarball + 套 target patches」的模式，本目录的补丁才会生效；
届时把 `patch-vendor-tree.sh` 里的登记改回成 `0001-*.patch` 更合适。

## 命名

```
<序号>-<主题简述>.patch
```

例：`0001-ipq60xx-32-add-redmi-ax5-dts.patch`。

## 生成与套用

```
# 在源码树里改完后生成
cd ../qsdk
git diff > ../qsdk-ax5/patches/0001-xxx.patch

# 套用（仅当基线处于「tarball + patches」模式时才有意义）
cd ../qsdk
git apply ../qsdk-ax5/patches/0001-xxx.patch
```
