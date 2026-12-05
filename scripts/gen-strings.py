#!/usr/bin/env python3
"""Writes Resources/{en,ko}.lproj/Localizable.strings from scripts/strings_ko.py."""
import pathlib, sys
root = pathlib.Path(__file__).resolve().parent.parent
sys.path.insert(0, str(root / "scripts"))
from strings_ko import KO, FINDINGS
def esc(s): return s.replace('"', '\\"')
def write(lang, pairs):
    d = root / f"Resources/{lang}.lproj"; d.mkdir(parents=True, exist_ok=True)
    (d / "Localizable.strings").write_text("".join(f'"{esc(k)}" = "{esc(v)}";\n' for k, v in pairs), encoding="utf-8")
ko = list(KO.items()); en = []
for code, (et, ed, kt, kd) in FINDINGS.items():
    ko += [(f"{code}.title", kt), (f"{code}.detail", kd)]
    en += [(f"{code}.title", et), (f"{code}.detail", ed)]
write("ko", ko); write("en", en)
print(f"ko: {len(ko)}  en: {len(en)}")
