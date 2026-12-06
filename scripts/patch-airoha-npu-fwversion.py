#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""luci-app-airoha-npu NPU 固件版本提取修复补丁（AN758X 定制，适配 Enceka v1.4.0）

上游 Enceka v1.4.0 提取固件版本仍走 ``tr -c '[:print:]' '\\n'`` 把二进制按
可打印/不可打印切段，再用 grep 抓 ``TLB...`` 版本串。在本固件的 busybox
实现上，``[:print:]`` 字符类在 ``-c`` complement 下不被识别——实测
``echo 'abc 123!' | tr -c '[:print:]' 'X'`` 把 9 个可打印字符全部补成 X，
等价于逐字节切段；版本串被打散成单字符行，TLB 正则永远匹配不到，页面固件
版本恒显示 Unknown（真机复核：同一份固件用 ``grep -aoE`` 直接提取可命中
``2.1.1-TLB7.3.283.1456-62``）。

本补丁把提取命令改为 ``grep -a`` 直接在二进制上匹配：
  -a  二进制当文本处理（等价 strings 的大意）
  -oE 输出整段匹配的 TLB 版本号

幂等：已含标记即跳过。锚点缺失时退出码 1，让构建失败而不是静默放过
（与安全加固补丁同一套约定）。

用法: patch-airoha-npu-fwversion.py <rpcd 后端文件>
"""
import sys

TAB = "\t"

VER_MARK = "[AN758X-NPU-FW-VER]"

TR_OLD = (
    TAB + TAB + 'C_NPU_VER=$(tr -c \'[:print:]\' \'\\n\' < "$npu_fw" 2>/dev/null '
    '| grep -oE \'([0-9]+\\.[0-9]+\\.[0-9]+-)?TLB[0-9.]+[-_a-zA-Z0-9]*\' '
    '| head -1 | sed \'s/[-_]*$//\')\n'
)

TR_NEW = (
    TAB + TAB + "# " + VER_MARK + " busybox tr 的 [:print:] 类在本固件 complement 下不被\n"
    + TAB + TAB + "# 识别（逐字节换行，版本串被打散）；改 grep -a 直取二进制（真机验证可命中 TLB 版本号）。\n"
    + TAB + TAB + 'C_NPU_VER=$(grep -aoE \'([0-9]+\\.[0-9]+\\.[0-9]+-)?TLB[0-9.]+[-_a-zA-Z0-9]*\' "$npu_fw" 2>/dev/null '
    '| head -1 | sed \'s/[-_]*$//\')\n'
)


def die(msg):
    sys.exit("error: %s" % msg)


def main():
    if len(sys.argv) < 2:
        die("usage: patch-airoha-npu-fwversion.py <rpcd file>")
    path = sys.argv[1]
    try:
        src = open(path, encoding="utf-8").read()
    except FileNotFoundError:
        die("target not found: %s" % path)

    if VER_MARK in src:
        print("skip fw version: already patched")
        open(path, "w", encoding="utf-8", newline="\n").write(src)
        return

    if src.count(TR_OLD) != 1:
        die("tr extraction anchor matched %d, expected 1" % src.count(TR_OLD))

    src = src.replace(TR_OLD, TR_NEW, 1)
    open(path, "w", encoding="utf-8", newline="\n").write(src)
    print("patched OK: npu firmware version extraction via grep -a (%s)" % path)


if __name__ == "__main__":
    main()
