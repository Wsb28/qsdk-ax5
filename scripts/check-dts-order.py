#!/usr/bin/env python3
# check-dts-order.py —— DTS 结构守卫：同一节点块内「属性必须全部先于子节点」
#
# 背景：
#   dtc 对每个 { } 块按**书写顺序**解析。只要在某个节点里把属性写在子节点**之后**，
#   dtc 就以 FATAL 中止整次设备树构建：
#       Error: .../ipq6018-ax5.dts:NN.MM-KK Properties must precede subnodes
#       FATAL ERROR: Unable to parse input tree
#       make[6]: *** [.../ipq6018-ax5.dtb] Error 1
#   这类错误在 git diff / 肉眼里极难发现（尤其是「后补一行属性」的改法，很容易顺手
#   写到文件末尾、落到既有子节点之后），代价却是一整轮 QSDK 编译。本脚本用与 dtc
#   相同的规则做秒级静态检查，push 阶段即可拦下，不必等到全量编译。
#
# 判定规则（对齐 dtc）：
#   1) 对每个节点定义块（`/ { ... }`、`&label { ... }` 以及任意嵌套节点）单独判断；
#   2) 块内若已出现子节点，其后不得再出现属性语句；
#   3) `/delete-property/`、`/delete-node/` 视作属性语句（同属「非子节点」语句）。
#   注意：跨块合并（dtsi 的 `/ {}` 与本 dts 的 `/ {}`）不算违规——dtc 亦如此，
#   板级覆盖 dtsi 同名属性（如 status、interrupt-parent）是常规写法。
#
# 用法：
#   ./scripts/check-dts-order.py <file.dts|file.dtsi> [...]
#   全部通过：静默退出 0；发现问题：打印 文件:行号 与节点名，退出 1。
#
# 依赖：仅 Python 3 标准库。

import re
import sys


def check(path):
    """返回 [(行号, 语句名, 所在节点名), ...]，指控『属性位于子节点之后』。"""
    with open(path, encoding="utf-8") as fh:
        s = fh.read()

    # 先把注释与字符串字面量替换成等长空格（保留换行，行号才不会漂移）。
    # 字符串里常含 '='（如 bootargs 的 ubi.mtd=rootfs），不剥离会误判成属性。
    s = re.sub(r"/\*.*?\*/", lambda m: re.sub(r"[^\n]", " ", m.group(0)), s, flags=re.S)
    s = re.sub(r"//[^\n]*", lambda m: re.sub(r"[^\n]", " ", m.group(0)), s)
    s = re.sub(r'"(\\.|[^"\\])*"', lambda m: re.sub(r"[^\n]", " ", m.group(0)), s)

    # 词法：大括号 / 分号 / 等号 各成一个 token；/delete-xxx/ 成一体；其余按空白切。
    toks = []
    for m in re.finditer(r"[{};=]|/[A-Za-z\-]+/|[^\s{};=]+", s):
        toks.append((m.group(0), s.count("\n", 0, m.start()) + 1))

    stack = [{"has_child": False, "name": "<root>"}]
    bad = []
    for i, (tok, row) in enumerate(toks):
        if tok == "{":
            # 上一个 token 是节点名（形如 soc / mdio@90000 / &tlmm 的 tlmm）
            name = toks[i - 1][0] if i > 0 else "?"
            stack[-1]["has_child"] = True
            stack.append({"has_child": False, "name": name})
        elif tok == "}":
            if len(stack) > 1:
                stack.pop()
        elif tok == "=":
            if stack[-1]["has_child"]:
                bad.append((row, toks[i - 1][0], stack[-1]["name"]))
        elif tok in ("/delete-property/", "/delete-node/"):
            if stack[-1]["has_child"]:
                bad.append((row, tok, stack[-1]["name"]))
    return bad


def main(argv):
    files = argv[1:]
    if not files or files[0] in ("-h", "--help"):
        print(__doc__ or "用法：check-dts-order.py <file.dts> [...]")
        return 0

    failed = False
    for path in files:
        try:
            bad = check(path)
        except OSError as exc:
            print("[check-dts-order] 无法读取 %s：%s" % (path, exc), file=sys.stderr)
            failed = True
            continue
        if bad:
            failed = True
            for row, name, node in bad:
                print(
                    "[check-dts-order][ERROR] %s:%d: 属性/%s 出现在节点 '%s' 的子节点之后"
                    % (path, row, name, node),
                    file=sys.stderr,
                )
            print(
                "[check-dts-order] %s 不合规：dtc 要求同一节点内属性全部先于子节点，"
                "否则报 'Properties must precede subnodes' 并中止整次 dtb 构建。"
                "把上列语句移到本节点块内第一个子节点之前即可。" % path,
                file=sys.stderr,
            )
        else:
            print("[check-dts-order] OK %s" % path)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
