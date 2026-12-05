#!/usr/bin/env bash
# Everything that can run on one Mac without a second Mac or user interaction.
#   scripts/test.sh            unit tests + localization + build + UI render + real-system self tests
#   SKIP_SYSTEM=1 scripts/test.sh   (CI) skip tests that touch the input source / network / window server
set -euo pipefail
cd "$(dirname "$0")/.."
SWIFTPM="${SWIFTPM:-scripts/swiftpm.sh}"
OUT="${OUT:-.build/test-artifacts}"; mkdir -p "$OUT"

echo "▸ Unit + protocol tests (UCFixCore)"
$SWIFTPM test 2>&1 | tee "$OUT/unit.log" | grep -E "✘|BENCH|Test run" || true
grep -q "Test run with .* passed" "$OUT/unit.log" || { grep -E "error:" "$OUT/unit.log" | head -20; tail -20 "$OUT/unit.log"; exit 1; }

echo "▸ Localization coverage"
python3 scripts/l10n-keys.py | tail -1

echo "▸ App build"
$SWIFTPM build --product UCFix 2>&1 | tail -1
BIN="$($SWIFTPM build --show-bin-path)/UCFix"
cp -R Resources/en.lproj Resources/ko.lproj "$(dirname "$BIN")/"

if [[ "${SKIP_SYSTEM:-0}" != "1" ]]; then
  run() { "$BIN" "$@" & local p=$!; ( sleep 60; kill $p 2>/dev/null ) & local w=$!; wait $p; local rc=$?; kill $w 2>/dev/null || true; return $rc; }
  echo "▸ UI render (all settings pages, light + dark)"
  run --render-pages "$OUT/pages/light" | tail -1
  run --render-pages "$OUT/pages/dark" --dark | tail -1
  echo "▸ Real Network.framework loopback test"
  run --selftest-network | tee "$OUT/network.log" | tail -5
  echo "▸ Real input source switching test (restores your current source)"
  run --selftest-tis | tee "$OUT/tis.log" | tail -3
fi
echo "✓ all automated tests passed — artifacts in $OUT"
