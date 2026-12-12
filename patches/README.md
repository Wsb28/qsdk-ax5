# patches/

对基线的**补丁**，按主题编号。与 `overlay/` 的分工：

- `overlay/`：**整文件覆盖**，用于新增文件（DTS、ubinize 配置）或改动密集、覆盖比打补丁更稳的文件（`image/Makefile`）。
- `patches/`：**行级补丁**，用于在基线已有文件上做小改动，保留上下文，基线漂移时容易 rebase。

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

# 套用
cd ../qsdk
git apply ../qsdk-ax5/patches/0001-xxx.patch
```

## 注意

- 补丁要能对**固定 commit 的基线**干净套用（`git apply --check`），不要依赖工作区里的临时改动。
- 阶段一目前把 DTS 与镜像配方以 `overlay/` 覆盖方式落地，本目录暂为空占位。
