#!/bin/sh
# hw-accel 离线自检：把 files/etc/init.d/hw-accel 的绝对路径重定向到一个临时
# root，用 uci/logger/dmesg 桩喂三种真实场景，断言探测结果与 state 快照。
#
# 场景
#   S1 PPE debugfs 在位（ppe/config 带 npu_attached: 1）→ hw 卸载开、steering 开
#   S2 只有 platform/*ethernet 驱动注册、debugfs 不可读 → 必须 hw=0 且 ppe_driver_only=1
#      （这是 2026-11-30 加固的回归护栏：旧判据会在这里误开硬件卸载）
#   S3 PPE 在位 + mt7915e wed_enable=Y + 内核带 mtk_wed → wed=1、steering=0
#
# 用法: selftest-hw-accel.sh <repo-root>
set -u
WS="${1:-${GITHUB_WORKSPACE:-.}}"
SRC="$WS/files/etc/init.d/hw-accel"
[ -f "$SRC" ] || { echo "::error::selftest: missing $SRC"; exit 1; }

T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
R="$T/root"
B="$T/bin"
mkdir -p "$R/sys/kernel/debug" "$R/sys/devices/platform" "$R/sys/module" \
         "$R/sys/class" "$R/proc" "$R/etc/config" "$B"

# --- 桩 ---
cat > "$B/uci" <<'STUB'
#!/bin/sh
st="$UCI_STORE"
while [ $# -gt 0 ]; do case "$1" in -q) shift;; *) break;; esac; done
cmd="$1"; shift
case "$cmd" in
get)    grep -F -m1 -- "$1=" "$st" 2>/dev/null | cut -d= -f2- ;;
set)    k="${1%%=*}"; v="${1#*=}"
        grep -vF -- "$k=" "$st" > "$st.t" 2>/dev/null
        echo "$k=$v" >> "$st.t"; mv "$st.t" "$st" ;;
commit) : ;;
show)   awk -F= '{print $1}' "$st" 2>/dev/null ;;
esac
exit 0
STUB
cat > "$B/logger" <<'STUB'
#!/bin/sh
exit 0
STUB
cat > "$B/nft" <<'STUB'
#!/bin/sh
echo "table inet fw4 { flowtable ft { flags : offload }; }"
STUB
cat > "$B/dmesg" <<'STUB'
#!/bin/sh
echo "[  0.1] airoha-npu 1e900000.npu: NPU fw version: 1456.62"
STUB
chmod +x "$B/uci" "$B/logger" "$B/nft" "$B/dmesg"

# 脚本副本：绝对路径全部挂到 $R 下
sed -e "s#=/tmp/hw-accel.state#=$R/state#" \
    -e "s#/sys/#$R/sys/#g" \
    -e "s#/proc/#$R/proc/#g" \
    -e "s#/etc/config#$R/etc/config#g" \
    -e "s#/lib/modules#$R/lib/modules#g" \
    -e "s#/etc/init.d/packet_steering#$T/bin/absent-ps#g" \
    "$SRC" > "$T/hw-accel.sh"

printf 'processor\t: 0\nprocessor\t: 1\nprocessor\t: 2\nprocessor\t: 3\n' > "$R/proc/cpuinfo"
: > "$R/proc/interrupts"
: > "$R/proc/crypto"

reset_root() {
	rm -rf "$R/sys/kernel/debug/ppe" "$R/sys/module/mt7915e" \
	       "$R/sys/module/mtk_wed" "$R/sys/bus" "$R/sys/devices/platform"/*
	mkdir -p "$R/sys/devices/platform" "$R/sys/module/airoha_npu"
	touch "$R/etc/config/wireless"
	: > "$T/uci.store"
	UCI_STORE="$T/uci.store"
}

run_probe() {
	env -i PATH="$B:$PATH" UCI_STORE="$T/uci.store" \
		sh -c '. "$1"; probe' sh "$T/hw-accel.sh" >"$T/out.log" 2>&1
}

fail() { echo "::error::selftest: $*"; echo "--- out ---"; cat "$T/out.log"; echo "--- state ---"; cat "$R/state" 2>/dev/null; exit 1; }
expect() { grep -qx "$1" "$R/state" || fail "S$2: expected state line '$1'"; }

# ---------------- S1: PPE 在位 ----------------
reset_root
mkdir -p "$R/sys/kernel/debug/ppe"
printf 'npu_attached: 1\nfe_wan_port: 00000002\n' > "$R/sys/kernel/debug/ppe/config"
printf '0000a 1 ppe0 0 BND\n0000b 1 ppe0 1\n' > "$R/sys/kernel/debug/ppe/entries"
run_probe
expect "ppe=1" S1
expect "npu_attached=1" S1
expect "ppe_driver_only=0" S1
expect "flow_offloading_hw=1" S1
expect "wed=0" S1
expect "packet_steering=1" S1
echo "S1 ok"

# ---------------- S2: 只有驱动注册（回归护栏） ----------------
reset_root
mkdir -p "$R/sys/devices/platform/1fb50000.ethernet"
run_probe
expect "ppe=0" S2
expect "ppe_driver_only=1" S2
expect "flow_offloading_hw=0" S2
expect "npu_attached=unknown" S2
grep -q "debugfs 不可读" "$T/out.log" || fail "S2: expected debugfs warning in log"
echo "S2 ok"

# ---------------- S3: WED 真的可用 ----------------
reset_root
mkdir -p "$R/sys/kernel/debug/ppe" "$R/sys/module/mt7915e/parameters" "$R/sys/module/mtk_wed"
printf 'npu_attached: 1\n' > "$R/sys/kernel/debug/ppe/config"
printf '0000a 1 ppe0 0 BND\n' > "$R/sys/kernel/debug/ppe/entries"
printf 'Y\n' > "$R/sys/module/mt7915e/parameters/wed_enable"
run_probe
expect "wed=1" S3
expect "wed_param=Y" S3
expect "wed_driver=1" S3
expect "packet_steering=0" S3
expect "flow_offloading_hw=1" S3
echo "S3 ok"

echo "== hw-accel selftest passed =="
