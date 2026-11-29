#!/bin/bash
set -euo pipefail

echo "== WiFi 温度标签：2.4G / 5G =="
# 审计 L1：package/feeds 下全是符号链接，find -P 不跟随 → 完全空转；
#   改扫 feeds/luci 真实目录，按文件内容判定 2.4G/5G，并校验替换计数
#   （旧版不论是否替换都在第一个文件 break）。
tmp_n=0
while IFS= read -r f; do
  grep -qi "['\"]wifi['\"]" "$f" || continue
  if grep -qiE "5g|radio1" "$f"; then label="5G WiFi"; else label="2.4G WiFi"; fi
  LABEL="$label" perl -0pi -e 's/["'"'"']wifi["'"'"']/"$ENV{LABEL}"/i' "$f"
  tmp_n=$((tmp_n + 1))
done < <(find feeds/luci -path "*temp*" -type f 2>/dev/null)
echo "  WiFi 温度标签替换: $tmp_n 个文件"
[ "$tmp_n" -gt 0 ] || echo "  WARN 未找到可替换的 wifi 标签（功能未命中，核对上游温度插件）"

echo "== 隐藏状态概览固件版本行（label+value 成对删除）=="
# 注意：LuCI 版本是运行时通过 RPC 动态拼接的（luciversion.branch/revision），
# 源码里没有 "LuCI Master" 字面量，删除含该文本的行永远无效；
# 这里直接把固件版本这一整行（label+value 成对）从 fields 数组中删除，
# 数组仍为成对结构，渲染循环不会错位。
# 审计 M7：label+value 同行时整行删；上游若把 label 拆成独立行（行尾逗号）
#   则连下一行 value 一起删；下一行仍是 label（含 _( ）时不吞，避免破坏配对。
SYS_JS="feeds/luci/modules/luci-mod-status/htdocs/luci-static/resources/view/status/include/10_system.js"
if [ -f "$SYS_JS" ]; then
  perl -i -ne '
    if (/_\('"'"'Firmware Version'"'"'\)/) {
      $skip_next = /_\('"'"'Firmware Version'"'"'\),\s*$/;
      next;
    }
    if ($skip_next) { $skip_next = 0; next unless /_\(/; }
    print;
  ' "$SYS_JS"
  if grep -q "Firmware Version" "$SYS_JS"; then
    echo "  WARN 10_system.js 仍残留 Firmware Version，请核对上游结构"
  else
    echo "  OK 10_system.js 固件版本行已成对删除"
  fi
else
  echo "  WARN 未找到 $SYS_JS，跳过"
fi

echo "== LuCI 版本补丁完成 =="