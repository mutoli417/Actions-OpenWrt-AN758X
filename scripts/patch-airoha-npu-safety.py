#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""luci-app-airoha-npu 安全加固补丁（AN758X 定制）

背景：上游 v1.3.0（commit 078003a）已自带 devmem 空值保护——每个
``val=$(devmem ...)`` 后面都跟 ``[ -n "$val" ] || return 1``，``pll_snapshot()``
任一读空即拒绝写入。历史 ``patch-airoha-npu.py`` 依赖的两处正则锚点
（``# Step 6: Wait for PLL lock``、``$(($(devmem ...)))``）在新版中均已不存在，
实测 0 命中、文件零改动，故整体退役，改由本脚本做上游没有的三件事：

  1) [AN758X-OC-GUARD] 超频默认关闭：/etc/config/airoha_npu 的
     settings.overclock_enabled 不为 1 时 set_overclock 直接拒绝；
  2) [AN758X-OC-CAP]   上限 1600 -> 1200 MHz（AN7581 常规档 1200，
     光猫无散热余量，1600 属激进）；
  3) [AN758X-NPU-CLK]  NPU 频率取值回退：an7581 内核只暴露全局
     clk_summary/clk_dump，没有 per-clock 的 clk/npu/clk_rate 目录，
     原路径恒失效导致页面 NPU 频率恒 0。

幂等：已含标记即跳过。关键锚点缺失时退出码 1，让构建失败而不是静默放过
（与旧脚本「未命中就 warning 跳过」相反——那正是它失效后无人发现的原因）。

用法: patch-airoha-npu-safety.py <rpcd 后端文件>
"""
import re
import sys

TAB = "\t"

GATE_MARK = "[AN758X-OC-GUARD]"
CAP_MARK = "[AN758X-OC-CAP]"
CLK_MARK = "[AN758X-NPU-CLK]"

GATE_BLOCK = (
    "\n"
    "\t# " + GATE_MARK + " 超频默认关闭：需 /etc/config/airoha_npu 显式开启。\n"
    "\t# 直接 devmem 改 ARMPLL 属高危操作（无电压控制，超频即等于加压风险），\n"
    "\t# 故固件侧默认拒绝，只有用户主动打开开关才放行。\n"
    "\tif [ \"$(uci -q get airoha_npu.settings.overclock_enabled 2>/dev/null)\" != \"1\" ]; then\n"
    "\t\techo '{\"error\":\"overclock disabled by firmware "
    "(set airoha_npu.settings.overclock_enabled=1 to allow)\"}'\n"
    "\t\treturn\n"
    "\tfi\n"
)

CLK_OLD = (
    "\tlocal npu_clock=0\n"
    "\tif [ -f \"/sys/kernel/debug/clk/npu/clk_rate\" ]; then\n"
    "\t\tnpu_clock=$(cat /sys/kernel/debug/clk/npu/clk_rate 2>/dev/null || echo 0)\n"
    "\tfi\n"
)
CLK_NEW = (
    "\tlocal npu_clock=0\n"
    "\t# " + CLK_MARK + " clk 子系统只注册全局 clk_summary/clk_dump，没有 per-clock 的\n"
    "\t# <name>/clk_rate 目录；原路径在 an7581 上恒不存在 → 页面 NPU 频率恒 0。\n"
    "\tif [ -f \"/sys/kernel/debug/clk/npu/clk_rate\" ]; then\n"
    "\t\tnpu_clock=$(cat /sys/kernel/debug/clk/npu/clk_rate 2>/dev/null || echo 0)\n"
    "\telif [ -r \"/sys/kernel/debug/clk/clk_summary\" ]; then\n"
    "\t\t# 首列层级缩进后找精确字段 npu，取其后第一个 >=6 位纯数字（rate 列）\n"
    "\t\tnpu_clock=$(awk '{for(i=1;i<=NF;i++) if($i==\"npu\"){"
    "for(j=i+1;j<=NF;j++) if($j ~ /^[0-9]+$/ && length($j)>5){print $j; exit}}}' "
    "/sys/kernel/debug/clk/clk_summary 2>/dev/null | head -1)\n"
    "\tfi\n"
    "\tcase \"$npu_clock\" in ''|*[!0-9]*) npu_clock=0 ;; esac\n"
)


def die(msg):
    sys.exit("error: %s" % msg)


def main():
    if len(sys.argv) < 2:
        die("usage: patch-airoha-npu-safety.py <rpcd file>")
    path = sys.argv[1]
    try:
        src = open(path, encoding="utf-8").read()
    except FileNotFoundError:
        die("target not found: %s" % path)

    changed = []

    # --- 1. 超频闸门 ---
    if GATE_MARK in src:
        print("skip gate: already patched")
    else:
        anchor = "set_overclock() {\n"
        if src.count(anchor) != 1:
            die("anchor 'set_overclock() {' matched %d, expected 1" % src.count(anchor))
        src = src.replace(anchor, anchor + GATE_BLOCK, 1)
        changed.append("gate")

    # --- 2. 超频上限 1600 -> 1200 ---
    if CAP_MARK in src:
        print("skip cap: already patched")
    else:
        cap_re = re.compile(r': "\$\{AIROHA_OC_MAX_MHZ:=1600\}"')
        src, n = cap_re.subn(
            ': "${AIROHA_OC_MAX_MHZ:=1200}"  # ' + CAP_MARK + ' 原 1600 过于激进', src
        )
        if n != 1:
            die("AIROHA_OC_MAX_MHZ default matched %d, expected 1" % n)
        changed.append("cap=1200")

    # --- 3. NPU 频率回退 ---
    if CLK_MARK in src:
        print("skip npu clk: already patched")
    elif CLK_OLD in src:
        src = src.replace(CLK_OLD, CLK_NEW, 1)
        changed.append("npu-clk")
    else:
        die("npu clk_rate block not found — upstream layout changed")

    open(path, "w", encoding="utf-8", newline="\n").write(src)
    print("patched OK (%s): %s" % ("+".join(changed) if changed else "noop", path))


if __name__ == "__main__":
    main()
