#!/usr/bin/env bash
# =============================================================
# bundle-kmod-repo.sh —— 全量内核模块（=m）内置离线仓库
#
# 背景：
#   OpenWrt / ImmortalWrt 包三态：
#     =y  编译并装入 rootfs（固件里实际安装，占常驻体积）
#     =m  只编出 .apk 进 feed，不装入 rootfs（平时不安装、不影响运行）
#     未选 不编译
#   本脚本把 feeds 里所有 kmod-* 置为 =m；编译后再把这批 .apk 收拢进固件
#   内的本地 apk 仓库。刷机后可离线 `apk add kmod-xxx`；rootfs 平时不装这些
#   模块，常驻体积与运行无关。
#
#   边界（刻意不做）：用户态大包（dockerd / LuCI 应用 / 代理本体等）不
#   全量内置——NAND 体积装不下，仍走在线 distfeeds。本地仓库默认**只收
#   kmod**，不塞库子包；缺库依赖回在线源补。需要闭环未安装库子包时，置
#   BUNDLE_KMOD_DEPS=true 打开依赖闭环（可选）。docker 等软件的内核侧依赖
#   （veth/bridge/overlay/nft-* 等 kmod）由本仓库覆盖。
#
# 用法：
#   bash bundle-kmod-repo.sh select   [openwrt_dir]
#       阶段一：defconfig 之后调用。枚举 tmp/.packageinfo 里的 kmod-*，
#       未在 .config 中 =y 的一律置 =m，写清单 tmp/kmod-bundle.list，
#       再跑一次 defconfig 让依赖落位。
#   bash bundle-kmod-repo.sh collect [openwrt_dir]
#       阶段二：make package/compile 之后、target/linux install 之前调用。
#       按清单把 kmod .apk 与未安装依赖收拢进 files/opt/kmod-repo，签本地
#       索引 packages.adb，并写 /etc/apk/repositories.d/99-kmod-local.list。
#
# 环境变量：
#   BUNDLE_KMOD_REPO   on/off，默认 off；工作流门控，脚本内复读兜底。
#   BUNDLE_KMOD_DEPS   on/off，默认 off；on 时把未随 rootfs 安装的库子包
#                      一并收拢进本地仓库；off（默认）仓库只收清单内 kmod。
# =============================================================

set -uo pipefail

BUNDLE_KMOD_DEPS="${BUNDLE_KMOD_DEPS:-false}"

OW="${2:-$PWD}"
STAGE="${1:-}"
cd "$OW" || { echo "::error::bundle-kmod-repo: 无法进入 $OW"; exit 1; }

REPO_DIR="opt/kmod-repo"                 # 相对 rootfs（files/ 覆盖层内）
REPO_LIST="etc/apk/repositories.d/99-kmod-local.list"
MANIFEST="tmp/kmod-bundle.list"
APK_BIN="staging_dir/host/bin/apk"

log()  { echo "[bundle-kmod] $*"; }
warn() { echo "::warning::[bundle-kmod] $*"; }
err()  { echo "::error::[bundle-kmod] $*"; }

# ---------------------------------------------------------------
# 阶段一：枚举 kmod 置 =m
# ---------------------------------------------------------------
stage_select() {
  [ -f tmp/.packageinfo ] || { err "缺 tmp/.packageinfo（defconfig 未跑成功）"; exit 1; }

  # 全部候选 kmod（packageinfo 块首行 `Package: <name>`）
  mapfile -t ALL_KMODS < <(awk '/^Package: /{print $2}' tmp/.packageinfo | grep '^kmod-' | sort -u)
  log "packageinfo 内共 ${#ALL_KMODS[@]} 个 kmod 候选"

  KEEP_Y=0; SET_M=0; ALREADY_M=0
  : > "$MANIFEST"

  for p in "${ALL_KMODS[@]}"; do
    if grep -q "^CONFIG_PACKAGE_${p}=y" .config; then
      KEEP_Y=$((KEEP_Y+1))
      continue                            # 板级/基线已强制安装的，保持 =y
    fi
    if grep -q "^CONFIG_PACKAGE_${p}=m" .config; then
      ALREADY_M=$((ALREADY_M+1))
      echo "$p" >> "$MANIFEST"
      continue
    fi
    echo "CONFIG_PACKAGE_${p}=m" >> .config
    echo "$p" >> "$MANIFEST"
    SET_M=$((SET_M+1))
  done

  log "保持 =y（已安装）: $KEEP_Y；原有 =m: $ALREADY_M；新置 =m: $SET_M"

  # 依赖落位：第二次 defconfig 只做展开，不回删已写死的 =m。
  log "二次 defconfig 展开 kmod 依赖…"
  make defconfig >tmp/kmod-defconfig.log 2>&1 || {
    err "二次 defconfig 失败，尾部日志："
    tail -40 tmp/kmod-defconfig.log
    exit 1
  }

  # defconfig 后被剔除（依赖不满足/架构不符）的不再进清单
  SURV=0; PRUNED=0
  : > "$MANIFEST.final"
  while IFS= read -r p; do
    if grep -q "^CONFIG_PACKAGE_${p}=m" .config; then
      echo "$p" >> "$MANIFEST.final"; SURV=$((SURV+1))
    else
      PRUNED=$((PRUNED+1))
    fi
  done < "$MANIFEST"
  mv "$MANIFEST.final" "$MANIFEST"

  log "defconfig 后存活 =m kmod: $SURV；被剔除: $PRUNED"
  if [ -n "${GITHUB_ENV:-}" ]; then
    echo "KMOD_BUNDLE_COUNT=$SURV" >> "$GITHUB_ENV"
  fi
}

# ---------------------------------------------------------------
# 工具：feed 内全部 .apk 目录
# ---------------------------------------------------------------
feed_apk_dirs() {
  ls -d bin/packages/*/* 2>/dev/null
  ls -d bin/targets/*/*/packages 2>/dev/null
}

# 名字 → .apk 文件映射（文件名 `<name>-<ver>-<rel>.apk`，锚定 name 后接 `-`）
build_apk_map() {
  APK_MAP_FILE="tmp/kmod-apkmap.txt"
  : > "$APK_MAP_FILE"
  while IFS= read -r d; do
    for f in "$d"/*.apk; do
      [ -e "$f" ] || continue
      b=$(basename "$f" .apk)
      # 去掉最后两段（版本、release）得到包名；release 是末段数字
      n=$(echo "$b" | sed -E 's/-[^-]+-[^-]+$//')
      echo "$n $f" >> "$APK_MAP_FILE"
    done
  done < <(feed_apk_dirs)
}

apk_file_of() {
  local p="$1" f
  f=$(grep -m1 "^$p " "$APK_MAP_FILE" 2>/dev/null | awk '{print $2}')
  [ -n "$f" ] && { echo "$f"; return; }
  # 回退：文件名前缀 `<name>-` 锚定，避免版本段含 `-` 时映射落空
  f=$(awk -v p="$p" '$2 ~ "/" p "-" {print $2; exit}' "$APK_MAP_FILE" 2>/dev/null)
  echo "$f"
}

# rootfs 已安装世界：.config =y + targetinfo 设备包
build_world_set() {
  WORLD_FILE="tmp/kmod-world.txt"
  : > "$WORLD_FILE"
  grep -E '^CONFIG_PACKAGE_.*=y$' .config | sed -E 's/^CONFIG_PACKAGE_(.*)=y$/\1/' >> "$WORLD_FILE"
  if [ -f tmp/.targetinfo ] && [ -n "${PROFILE:-}" ] && [ "$PROFILE" != "all" ]; then
    awk -v p="DEVICE_${PROFILE}" '
      $0 == "Target-Profile: " p { f = 1; next }
      f && /^Target-Profile:/ { f = 0 }
      f && /^Target-Profile-Packages:/ { sub(/^Target-Profile-Packages:[ \t]*/, ""); print; exit }
    ' tmp/.targetinfo | tr ' ' '\n' | grep -v '^-' >> "$WORLD_FILE"
  fi
  sort -u -o "$WORLD_FILE" "$WORLD_FILE"
}

in_world() { grep -qx "$1" "$WORLD_FILE"; }

# rootfs 基座/虚拟依赖：随系统装好，不进离线仓库，也不记 missing 告警
BASE_DEP_RE='^(libc|libpthread|librt|libdl|ldd|kernel|base-files|libubox|libuci|libblobmsg-json|libjson-c|zlib|libmbedtls|libopenssl|libatomic|libubus|libucode|ucode)$'

# 阶段二：收拢 .apk 进本地仓库
stage_collect() {
  [ -f "$MANIFEST" ] || { err "缺 $MANIFEST（select 阶段未跑）"; exit 1; }
  [ -x "$APK_BIN" ] || warn "host apk 不在 $APK_BIN，依赖闭环将退化为仅收 kmod"

  STAGE_FILES="files"
  STAGE="$STAGE_FILES/$REPO_DIR"
  LIST_PATH="$STAGE_FILES/$REPO_LIST"

  # 幂等：清掉上一轮残留
  rm -rf "$STAGE" "$LIST_PATH"
  mkdir -p "$STAGE" "$(dirname "$LIST_PATH")"

  build_apk_map
  build_world_set

  STAGED="tmp/kmod-staged.txt"
  : > "$STAGED"
  MISSING_DEP=""

  stage_pkg() {
    local p="$1" f
    f=$(apk_file_of "$p")
    if [ -z "$f" ]; then MISSING_DEP="$MISSING_DEP $p"; return 1; fi
    cp -f "$f" "$STAGE/"
    echo "$p" >> "$STAGED"
    return 0
  }

  # 1) 清单内 kmod 全部收拢
  while IFS= read -r p; do
    [ -z "$p" ] && continue
    stage_pkg "$p" || warn "kmod $p 没有对应 .apk（可能编译被跳过）"
  done < "$MANIFEST"

  # 2) 依赖闭环（可选，BUNDLE_KMOD_DEPS=true 才开）：未随 rootfs 安装的
  #    库子包一并收拢。默认关：仓库只收清单内 kmod，缺库回在线源补。
  #    依赖关系直接读 tmp/.packageinfo 的 Depends 字段（不依赖 host apk 的
  #    info 输出格式）；feed 里找不到的记 warning，回退在线源。
  if [ "$BUNDLE_KMOD_DEPS" = "true" ]; then
    DEPMAP="tmp/kmod-depmap.txt"
    awk '
      /^Package: /{cur=$2}
      /^Depends: /{
        line=substr($0, index($0,":")+2)
        gsub(/\([^)]*\)/,"",line)          # 去掉 (>= x.y) 版本约束
        gsub(/[+,]/," ",line)
        gsub(/^[ \t]+|[ \t]+$/,"",line)
        if (cur!="") print cur "\t" line
      }
    ' tmp/.packageinfo > "$DEPMAP"

    deps_of() { grep "^$1	" "$DEPMAP" | cut -f2; }

    ROUNDS=3
    for round in $(seq 1 "$ROUNDS"); do
      NEW=0
      while IFS= read -r p; do
        for d in $(deps_of "$p"); do
          d="${d#+}"; d="${d#-}"
          case "$d" in @*) continue ;; esac   # @KERNEL_* 条件符号不是包
          [ -z "$d" ] && continue
          in_world "$d" && continue
          echo "$d" | grep -Eq "$BASE_DEP_RE" && continue
          grep -qx "$d" "$STAGED" && continue
          if apk_file_of "$d" >/dev/null; then
            stage_pkg "$d" && { NEW=$((NEW+1)); log "  闭环补依赖: $d"; }
          fi
        done
      done < "$STAGED"
      [ "$NEW" -eq 0 ] && break
    done
  else
    log "依赖闭环未启用（BUNDLE_KMOD_DEPS!=true）：仓库只收 kmod，库子包回在线源"
  fi

  # 3) 签本地索引（与系统同源构建密钥；公钥已在 /etc/apk/keys）
  #    密钥必须用绝对路径：mkndx 在子 shell 内 cd 进 STAGE，相对路径会落到
  #    STAGE 下找不到（报错 Failed to load signing key: private-key.pem）。
  SIGN_ARG=""
  KEY_FILE="$OW/private-key.pem"
  if grep -q '^CONFIG_SIGNED_PACKAGES=y' .config; then
    if [ -f "$KEY_FILE" ]; then
      SIGN_ARG="--sign $KEY_FILE"
    else
      warn "CONFIG_SIGNED_PACKAGES=y 但 $KEY_FILE 缺失，本地索引改未签名（混装时以在线源签名为准）"
    fi
  fi
  (cd "$STAGE" && "$OW/$APK_BIN" mkndx --root "$OW" --keys-dir "$OW" \
      --allow-untrusted $SIGN_ARG --output packages.adb *.apk) || {
    err "本地索引生成失败"; exit 1; }

  # 4) 写本地源清单（file:// 绝对路径；本地源在前，在线 distfeeds 兜底）
  cat > "$LIST_PATH" <<EOF
# 内置离线 kmod 仓库（构建期自动生成，随固件升级保留）。
# 仅含内核模块及其未安装依赖；用户态应用仍走 distfeeds 在线源。
file:///$REPO_DIR
EOF

  N=$(ls -1 "$STAGE"/*.apk 2>/dev/null | wc -l)
  SZ=$(du -sh "$STAGE" 2>/dev/null | awk '{print $1}')
  log "本地仓库: $N 个 .apk，体积 $SZ"
  MISSING_DEP=$(echo "$MISSING_DEP" | tr ' ' '\n' | grep -v '^$' | sort -u | tr '\n' ' ')
  [ -n "$MISSING_DEP" ] && warn "以下包未在 feed 找到 .apk，离线可能需在线补依赖:$MISSING_DEP"

  if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
    {
      echo "### 内置离线 kmod 仓库"
      echo ""
      echo "- .apk 数量: $N"
      echo "- 体积: $SZ"
      echo "- 路径: \`/$REPO_DIR\`（本地源 \`$REPO_LIST\`）"
      echo "- 说明: kmod 全部 =m 内置、默认不安装；仓库默认只收 kmod，库子包与用户态应用走在线源"
    } >> "$GITHUB_STEP_SUMMARY"
  fi
}

case "$STAGE" in
  select)   stage_select ;;
  collect)  stage_collect ;;
  *) err "未知阶段: '$STAGE'（应为 select|collect）"; exit 1 ;;
esac

exit 0
