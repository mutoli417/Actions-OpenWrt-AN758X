#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""上游 luci-app-airoha-npu 空值保护不变量校验（替代旧的 patch-airoha-npu.py）

旧补丁退役的原因：它的两处锚点在新版上游已不存在，实测 0 命中、文件零改动，
却只打印 warning 就放过——等于保护名存实亡。现在改为**校验不变量**：
只要上游仍满足下列条件，就不需要补丁；一旦上游把这些保护改掉，构建直接失败，
由人来决定是重新打补丁还是退回版本。

校验项：
  1. 不存在 $(($(devmem ...))) 这种把可能为空的 devmem 输出直接送进算术的写法；
  2. 每个 val=$(devmem ...) 之后都有 [ -n "$val" ] || return 1 之类的空值拦截；
  3. pll_snapshot() 里有一次性的「任一快照为空即 return 1」循环；
  4. 本仓库的 AN758X 加固标记（超频闸门/上限/频率回退/固件版本提取修复）在位。

用法: verify-airoha-npu-guards.py <rpcd 后端文件>
退出码: 0 通过；1 不满足（构建应失败）
"""
import re
import sys

MARKERS = (
    "[AN758X-OC-GUARD]",
    "[AN758X-OC-CAP]",
    "[AN758X-NPU-CLK]",
    "[AN758X-NPU-FW-VER]",
)


def main():
    if len(sys.argv) < 2:
        sys.exit("usage: verify-airoha-npu-guards.py <rpcd file>")
    path = sys.argv[1]
    try:
        src = open(path, encoding="utf-8").read()
    except FileNotFoundError:
        sys.exit("error: target not found: %s" % path)

    errors = []
    warns = []

    # 1. 裸算术
    bare = re.findall(r"\$\(\(\$\(devmem[^)]*\)\)", src)
    if bare:
        errors.append(
            "$(($(devmem ...))) 裸算术 %d 处：devmem 失败时输出为空，"
            "ash 会按 0 参与位运算并写回，可能清掉寄存器其它位" % len(bare)
        )

    # 2. 空值拦截数量
    guard = len(re.findall(r'\[ -n "\$val" \] \|\| return 1', src))
    if guard < 8:
        errors.append("val 空值拦截只有 %d 处（期望 >=8），上游保护可能被削弱" % guard)

    # 3. 快照拒绝
    snap = re.search(r"pll_snapshot\(\) \{.*?\n\}", src, re.S)
    if not snap:
        errors.append("pll_snapshot() 未找到：回滚快照机制缺失")
    elif not re.search(r'\[ -n "\$v" \] \|\| return 1', snap.group(0)):
        errors.append("pll_snapshot() 缺少「任一读空即拒绝」的保护")

    # 4. 本仓库加固标记
    for m in MARKERS:
        if m not in src:
            errors.append("缺少加固标记 %s（patch-airoha-npu-safety.py 未生效？）" % m)

    # 附加提示（不阻断）
    if 'command -v devmem > /dev/null 2>&1' not in src:
        warns.append("未见 devmem 存在性检查")

    for w in warns:
        print("::warning::%s" % w)
    if errors:
        for e in errors:
            print("::error::%s" % e)
        return 1
    print("airoha-npu guards OK: bare=%d guard=%d" % (len(bare), guard))
    return 0


if __name__ == "__main__":
    sys.exit(main())
