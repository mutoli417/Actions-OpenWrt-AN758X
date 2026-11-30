#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""luci-app-airoha-npu NPU 固件版本提取修复补丁（AN758X 定制）

背景：上游锁定版（commit 078003a）已带 DTS 缺失时的默认固件名回退
（``en7581_npu_rv32.bin``），版本提取却走
``tr -c '[:print:]' '\\n'`` 把二进制按可打印/不可打印切段，再用 grep 抓
``TLB...`` 版本串。在本固件的 busybox 实现上，``[:print:]`` 字符类在
``-c`` complement 下不被识别——实测 `echo 'abc 123!' | tr -c '[:print:]' 'X'`
把 9 个可打印字符全部补成 X，等价于逐字节切段；版本串被打散成单字符行，
TLB 正则永远匹配不到，页面固件版本恒显示 Unknown（真机复核：同一份固件
用 `grep -aoE` 直接提取可命中 `2.1.1-TLB7.3.283.1456-62`）。

本补丁把提取命令改为 `grep -a` 直接在二进制上匹配，并替换掉描述旧 tr
方案的注释：
  -a  二进制当文本处理（等价 strings 的大意）
  -oE 输出整段匹配的 TLB 版本号

幂等：已含标记即跳过。锚点缺失时退出码 1，让构建失败而不是静默放过
（与安全加固补丁同一套约定）。

用法: patch-airoha-npu-fwversion.py <rpcd 后端文件>
"""
import sys

TAB = "\t"

VER_MARK = "[AN758X-NPU-FW-VER]"

COMMENT_OLD = (
    TAB + "# No strings applet in a default busybox and no binutils on the image:\n"
    + TAB + "# split the binary on non-printables with tr instead of shelling out.\n"
)

COMMENT_NEW = (
    TAB + "# " + VER_MARK + " busybox tr 的 [:print:] 类在本固件 complement 下不被\n"
    + TAB + "# 识别（逐字节换行，多字符串被打散），TLB 版本号永远匹配不到；\n"
    + TAB + "# 改由 grep -a 直接在二进制上提取（真机验证可命中 2.1.1-TLB7.3.283.1456-62）。\n"
)

TR_OLD = (
    TAB + TAB + 'npu_ver=$(tr -c \'[:print:]\' \'\\n\' < "$npu_fw" 2>/dev/null '
    '| grep -oE \'([0-9]+\\.[0-9]+\\.[0-9]+-)?TLB[0-9.]+[-_a-zA-Z0-9]*\' '
    '| head -1 | sed \'s/[-_]*$//\')\n'
)

TR_NEW = (
    TAB + TAB + 'npu_ver=$(grep -aoE \'([0-9]+\\.[0-9]+\\.[0-9]+-)?TLB[0-9.]+[-_a-zA-Z0-9]*\' "$npu_fw" 2>/dev/null '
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

    if src.count(COMMENT_OLD) != 1:
        die("old tr-comment anchor matched %d, expected 1" % src.count(COMMENT_OLD))
    if src.count(TR_OLD) != 1:
        die("tr extraction anchor matched %d, expected 1" % src.count(TR_OLD))

    src = src.replace(COMMENT_OLD, COMMENT_NEW, 1).replace(TR_OLD, TR_NEW, 1)
    open(path, "w", encoding="utf-8", newline="\n").write(src)
    print("patched OK: npu firmware version extraction via grep -a (%s)" % path)


if __name__ == "__main__":
    main()
