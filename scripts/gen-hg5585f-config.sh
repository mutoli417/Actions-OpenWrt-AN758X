#!/bin/bash
set -euo pipefail
WS="${GITHUB_WORKSPACE:-.}"
PROFILE="${PROFILE:-fiberhome_hg5585f-ct}"

case "$PROFILE" in
  fiberhome_hg5382a)
    DEVICE="fiberhome_hg5382a"
    CFG="configs/fiberhome_hg5382a.config"
    ;;
  fiberhome_hg5585f-ct|*)
    DEVICE="fiberhome_hg5585f-ct"
    CFG="configs/fiberhome_hg5585f-ct.config"
    ;;
esac

echo "== 生成配置: $DEVICE =="

# B-M11: subtarget 不再写死 an7581。
# 审计 L3（H3 同根因）：本脚本跑在 defconfig 前，.config 无派生符号
#   CONFIG_TARGET_SUBTARGET，旧读法恒回退 an7581。改读 workflow 的 $SOC，
#   读不到再读选择符号，最后才回退 an7581。
SUBTARGET="${SOC:-}"
[ -n "$SUBTARGET" ] || SUBTARGET="$(sed -n 's/^CONFIG_TARGET_airoha_\(an7581\|an7583\|en7523\)=y$/\1/p' .config 2>/dev/null | head -1)"
SUBTARGET="${SUBTARGET:-an7581}"
echo "  subtarget: $SUBTARGET"

# 先清除所有机型配置，只保留目标机型（避免全机型编译）
sed -i '/CONFIG_TARGET_DEVICE_/d; /^CONFIG_TARGET_MULTI_PROFILE=/d' .config

{
  echo "CONFIG_TARGET_MULTI_PROFILE=y"
  echo "CONFIG_TARGET_DEVICE_airoha_${SUBTARGET}_DEVICE_${DEVICE}=y"
} >> .config
# 不再覆写 CONFIG_TARGET_DEVICE_PACKAGES_...=""：空串会抹掉 image.mk 清单，
# 板级包落 =m 后不装入 rootfs；交由 defconfig 按 targetinfo 回填。

if [ -f "$WS/$CFG" ]; then
  cat "$WS/$CFG" >> .config
  echo "✅ 已追加 $CFG"
else
  echo "::warning::未找到 $WS/$CFG"
fi
