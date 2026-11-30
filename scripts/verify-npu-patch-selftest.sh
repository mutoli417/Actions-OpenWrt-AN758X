#!/bin/sh
# Build-time self-test for scripts/patch-airoha-npu-safety.py,
# scripts/patch-airoha-npu-fwversion.py and
# scripts/verify-airoha-npu-guards.py. Runs entirely offline: it copies the
# cloned rpcd backend, patches the copy, and asserts the result. Failure means
# the anchors moved or the guard logic is broken, so the build must stop here
# rather than ship a silently unpatched firmware.
#
# Usage: verify-npu-patch-selftest.sh <workspace-dir> <rpcd-file>
#   workspace-dir: repo root (contains scripts/)
#   rpcd-file:     package/custom/luci-app-airoha-npu/root/usr/libexec/rpcd/luci.airoha_npu
set -u

WS="${1:-${GITHUB_WORKSPACE:-.}}"
RPCD="${2:-}"
ok()   { echo "  ok: $*"; }
bad()  { echo "::error::$*"; exit 1; }

[ -n "$RPCD" ] || bad "selftest: rpcd path not given"
[ -f "$RPCD" ] || bad "selftest: rpcd not found: $RPCD"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cp "$RPCD" "$tmp/patched.sh" || bad "selftest: cannot copy rpcd"
before="$(cksum "$tmp/patched.sh" | awk '{print $1}')"

echo "== NPU patch selftest =="
python3 "$WS/scripts/patch-airoha-npu-safety.py" "$tmp/patched.sh" \
  || bad "selftest: safety patch exited non-zero (anchor moved?)"
after_safety="$(cksum "$tmp/patched.sh" | awk '{print $1}')"
[ "$before" != "$after_safety" ] || bad "selftest: safety patch changed nothing - anchors are dead"
ok "safety patch modified the file"

python3 "$WS/scripts/patch-airoha-npu-fwversion.py" "$tmp/patched.sh" \
  || bad "selftest: fw version patch exited non-zero (anchor moved?)"
after_fw="$(cksum "$tmp/patched.sh" | awk '{print $1}')"
[ "$after_safety" != "$after_fw" ] || bad "selftest: fw version patch changed nothing - anchor is dead"
ok "fw version patch modified the file"

sh -n "$tmp/patched.sh" || bad "selftest: patched file has shell syntax errors"
ok "sh -n passes"

python3 "$WS/scripts/verify-airoha-npu-guards.py" "$tmp/patched.sh" \
  || bad "selftest: guard verification failed on the patched file"
ok "guards verified"

# Idempotency: a second run must be a no-op on the same file.
cp "$tmp/patched.sh" "$tmp/again.sh"
python3 "$WS/scripts/patch-airoha-npu-safety.py" "$tmp/again.sh" >/dev/null 2>&1 \
  || bad "selftest: safety patch is not idempotent (second run failed)"
python3 "$WS/scripts/patch-airoha-npu-fwversion.py" "$tmp/again.sh" >/dev/null 2>&1 \
  || bad "selftest: fw version patch is not idempotent (second run failed)"
cmp -s "$tmp/patched.sh" "$tmp/again.sh" || bad "selftest: patch is not idempotent (file changed twice)"
ok "idempotent"

# Negative control: an unpatched file must FAIL the verifier. This proves the
# verifier is actually checking something instead of always returning 0.
if python3 "$WS/scripts/verify-airoha-npu-guards.py" "$RPCD" >/dev/null 2>&1; then
  bad "selftest: verifier accepted the UNPATCHED file - checks are ineffective"
fi
ok "verifier rejects unpatched file (negative control)"

echo "== NPU patch selftest passed =="
