#!/usr/bin/env python3
"""Lists every localizable key used in Sources/UCFix and checks ko.lproj covers them (exit 1 if not)."""
import re, sys, pathlib
root = pathlib.Path(__file__).resolve().parent.parent
src = "\n".join(p.read_text() for p in (root / "Sources/UCFix").rglob("*.swift"))
pat = re.compile(r'\b(?:L|Text|Button|Toggle|Picker|Label|Section|DisclosureGroup|Menu|TextField|speed|title:|why:|label:|footer:)\s*\(?\s*"((?:[^"\\]|\\.)+)"')
keys = set(m.group(1) for m in pat.finditer(src))
keys |= set(re.findall(r'case \.\w+: return (?:L\()?"([^"]+)"', (root / "Sources/UCFix/UI/Settings.swift").read_text()))
codes = re.findall(r'Finding\("(UCF-\d+)"', (root / "Sources/UCFixCore/Diagnostics.swift").read_text())
keys |= {f"{c}.{k}" for c in codes for k in ("title", "detail")}
SYMBOLS = {"network", "keyboard", "globe", "scroll", "folder", "gauge", "speedometer", "stethoscope", "gearshape", "desktopcomputer", "waveform.path.ecg", "ellipsis.circle", "xmark.octagon.fill", "info.circle"}
keys = {k for k in keys if "\\(" not in k and k not in ("UC Fix", "OK", "RTT", "Jitter", "macOS", "host:port", "AWDL", "VPN", ": ", "• ")
        and k not in SYMBOLS and not re.fullmatch(r"[a-z0-9]+(\.[a-z0-9]+)+", k)}
def load(lang):
    f = root / f"Resources/{lang}.lproj/Localizable.strings"
    return dict(re.findall(r'^"((?:[^"\\]|\\.)+)"\s*=\s*"((?:[^"\\]|\\.)*)";', f.read_text(), re.M)) if f.exists() else {}
ko, en = load("ko"), load("en")
if "--list" in sys.argv:
    print("\n".join(sorted(keys))); sys.exit(0)
missing = sorted(k for k in keys if k not in ko)
missing_en = sorted(k for k in keys if k.startswith("UCF-") and k not in en)
for k in missing: print("missing ko:", k)
for k in missing_en: print("missing en:", k)
print(f"{len(keys)} keys, {len(missing)} missing ko, {len(missing_en)} missing en")
sys.exit(1 if missing or missing_en else 0)
