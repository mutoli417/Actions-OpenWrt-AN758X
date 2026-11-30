#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""luci-app-airoha-npu 中文覆盖翻译补丁（AN758X 定制）

背景：上游 v1.3.0（commit 078003a）的 zh_Hans po 已覆盖页面静态标签，但
仍有 5 处漏译 / 刻意保留英文：

  1) ``SoC Status``：菜单标题写死在 menu.d JSON 里，po 无对应条目。
     LuCI 菜单标题经 i18n 目录查表翻译（先例：luci-app-mosquitto 的 po
     含有与 menu.json title 同名的 ``msgid "Mosquitto"``），补入即可生效；
  2) 超频确认长句（JS 与 pot 模板都缺该条目）；
  3) ``CPU DMA 1`` / ``CPU DMA 2``：上游译文与原文相同，未汉化；
  4) ``SoC``：芯片型号行标签，上游保留原文。

本脚本在 diy-part 阶段、po 改名 ``airoha-npu.po`` 之后执行：已存在的条目
覆盖其 msgstr，缺失的条目追加到文件末尾。幂等，可重复执行。

校验口径：
  - 译文与原文的 ``%d`` / ``%s`` 占位符数量必须一致，否则退出 1；
  - 写完后逐条复核条目存在且译文非空；任一锚点缺失即退出 1，宁可构建
    失败也不静默放过（与旧脚本「未命中就 warning 跳过」相反）。

用法: patch-airoha-npu-i18n.py <zh-Hans po 文件>
"""
import re
import sys

# msgid -> 中文覆盖译文
OVERRIDES = {
    "SoC Status": "芯片状态",
    "%d MHz is above %d MHz, which is as far as this has been tested. "
    "The board may run unstable or stop responding until it is power cycled.":
        "%d MHz 已超过 %d MHz——这是该板卡经过实测的上限。继续运行可能导致"
        "不稳定，或必须断电重启才能恢复。",
    "CPU DMA 1": "CPU DMA 通道 1",
    "CPU DMA 2": "CPU DMA 通道 2",
    "SoC": "芯片型号",
}

PLACEHOLDER = re.compile(r"%[sd]")


def po_escape(s: str) -> str:
    return s.replace("\\", "\\\\").replace('"', '\\"')


def entry_pattern(key: str) -> re.Pattern:
    return re.compile(
        r'msgid "' + re.escape(key) + r'"\nmsgstr "((?:[^"\\]|\\.)*)"'
    )


def main() -> int:
    if len(sys.argv) != 2:
        print(__doc__)
        return 2

    path = sys.argv[1]
    try:
        text = open(path, encoding="utf-8").read()
    except OSError as exc:
        print(f"::error::读取 po 失败: {exc}", file=sys.stderr)
        return 1

    appended = []
    overridden = 0

    for msgid, msgstr in OVERRIDES.items():
        if len(PLACEHOLDER.findall(msgid)) != len(PLACEHOLDER.findall(msgstr)):
            print(f"::error::占位符数量不一致: {msgid[:40]!r}", file=sys.stderr)
            return 1

        key = po_escape(msgid)
        val = po_escape(msgstr)
        pat = entry_pattern(key)
        match = pat.search(text)

        if match:
            if match.group(1) != val:
                text = text[:match.start(1)] + val + text[match.end(1):]
                overridden += 1
        else:
            appended.append((key, val))

    if appended:
        if not text.endswith("\n"):
            text += "\n"
        text += "\n# AN758X 覆盖翻译（patch-airoha-npu-i18n.py）\n"
        for key, val in appended:
            text += f'msgid "{key}"\nmsgstr "{val}"\n\n'

    open(path, "w", encoding="utf-8").write(text)

    # 复核：每条目都在，译文与预期一致
    check = open(path, encoding="utf-8").read()
    for msgid, msgstr in OVERRIDES.items():
        key = po_escape(msgid)
        val = po_escape(msgstr)
        match = entry_pattern(key).search(check)
        if not match or match.group(1) != val:
            print(f"::error::覆盖翻译条目未生效: {msgid[:40]!r}", file=sys.stderr)
            return 1

    print(f"✅ NPU 中文覆盖翻译：覆盖 {overridden} 条，追加 {len(appended)} 条")
    return 0


if __name__ == "__main__":
    sys.exit(main())
