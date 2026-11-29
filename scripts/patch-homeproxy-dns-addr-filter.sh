#!/usr/bin/env bash
# =============================================================
# patch-homeproxy-dns-addr-filter.sh —— DNS GeoIP address filter 迁移
#
# 背景：sing-box 1.14 起，DNS 规则里的 legacy address filter 字段（裸
#   `ip_cidr` / `ip_is_private` / 裸 IP `rule_set` 等）被标记弃用，
#   1.16.0 移除。同一配置出现 evaluate/respond、match_response、race、
#   query_type、ip_version 等新动作/条件后，legacy DNS 模式被禁用；
#   此时 logical 规则内裸挂 `rule_set: 'geoip-cn'` 会在 `sing-box check`
#   / 启动阶段硬拒绝：
#     validate dns rule[N]: sub rule[1]:
#     Legacy Address Filter Fields in DNS rules ...
#
# 改动（bypass_mainland_china 分支国内兜底 DNS 规则）：
#   1. 在 logical and 规则前注入一条带 tag 的 evaluate 探测规则：
#      未被 geosite-cn / geosite-noncn 命中的域名先经 china-dns 探测；
#   2. logical 子规则的裸 `rule_set: 'geoip-cn'` 改为
#      `match_response: 'cn-ip-probe'`，让 GeoIP 地址匹配发生在上一步
#      已取得的响应上，而不是裸用 legacy address filter。
#
# 依赖与顺序：必须在 v6hybrid / resolver-failover / dns-legacy-strategy
#   之后应用；缺少 odns-n3 三路 race 锚点时直接硬失败，避免把尚未禁用
#   legacy 模式的旧配置误改成新 schema。
#
# 退出码口径（与 dns-legacy-strategy / resolver-failover 一致）：
#   - 包整体缺失：::warning:: 跳过，exit 0；
#   - 已打过补丁：幂等跳过，exit 0；
#   - 上游已自行迁移（无裸 geoip-cn DNS 子规则）：::warning:: 跳过，exit 0；
#   - 目标文件存在但锚点未命中 / 改写失败 / 计数不符：
#     ::error:: 记录，exit 1 中止构建。
#   用法: bash patch-homeproxy-dns-addr-filter.sh [openwrt_dir]
# =============================================================

set -u

RC=0
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
HELPER="$SCRIPT_DIR/patch-homeproxy-dns-addr-filter.py"

OW="${1:-$PWD}"
cd "$OW" || { echo "::error::无法进入 $OW"; exit 1; }

UCS=$(find package/feeds feeds package -name "generate_client.uc" -type f 2>/dev/null | sort -u)

if [ -z "$UCS" ]; then
  echo "::warning::未找到 generate_client.uc，跳过 dns-addr-filter 补丁"
  exit 0
fi

if [ ! -f "$HELPER" ]; then
  echo "::error::缺少 Python 迁移助手 $HELPER，构建中止"
  exit 1
fi

for F in $UCS; do
  if grep -q "addr-filter-migration: cn-ip-probe" "$F" 2>/dev/null; then
    echo "  $F dns-addr-filter 补丁已存在，跳过"
    continue
  fi

  if ! grep -q "rule_set: 'geosite-noncn'" "$F" 2>/dev/null || ! grep -q "type: 'logical'" "$F" 2>/dev/null; then
    echo "::error::$F 未匹配到 DNS logical 锚点（上游可能已重构），保持原样"
    RC=1
    continue
  fi

  if ! grep -q "odns-n3" "$F" 2>/dev/null; then
    echo "::error::$F 缺少 odns-n3 race 锚点（resolver-failover 未先应用），保持原样"
    RC=1
    continue
  fi

  # 上游已自行迁移：目标 DNS 子规则不再出现裸 geoip-cn。
  bare_geo=$(awk '
    /type: '\''logical'\'',/ { in_log=1 }
    in_log && /rule_set: '\''geoip-cn'\''/ { bare++ }
    in_log && /\}\);/ { in_log=0 }
    END { print bare+0 }
  ' "$F" 2>/dev/null)
  if [ "$bare_geo" -eq 0 ]; then
    echo "  $F DNS 裸 GeoIP 规则已不存在（上游已迁移），跳过"
    continue
  fi

  BEFORE=$(md5sum "$F" | cut -d' ' -f1)

  if ! python3 "$HELPER" "$F"; then
    echo "::error::$F Python 改写失败，保持原样"
    RC=1
    continue
  fi

  AFTER=$(md5sum "$F" | cut -d' ' -f1)
  if [ "$BEFORE" = "$AFTER" ]; then
    echo "::error::$F 未匹配到目标行，保持原样"
    RC=1
  else
    echo "✅ 已打 dns-addr-filter 补丁 $F"
    grep -n "addr-filter-migration\|cn-ip-probe\|geoip-cn" "$F" | sed 's/^/  /'
  fi
done

exit "$RC"
