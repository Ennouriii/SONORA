#!/usr/bin/env python3
"""Builds SawTone/Resources/Headphones.txt from a checkout of https://github.com/jaakkopasanen/AutoEq.

Usage: scripts/make-headphones.py <AutoEq folder>

Takes AutoEq's own list of recommended results: one profile per model, from the most accurate measurement. One line each:
name, who measured it and what type it is, preamp, filters (type, frequency, gain, Q), and an ID where one is already in
use. Other profiles are identified by their name (see HeadphoneDatabase).
"""
import pathlib, re, sys, unicodedata, urllib.parse
# Measurement sources excluded from the distributed database (see docs/audit/):
# RTINGS prohibits database creation and derivative works from its site material
# without prior written consent; oratory1990 prohibits unlicensed commercial use
# and no explicit permission for AutoEq-derived profiles was verified.
EXCLUDED_SOURCES = {"Rtings", "oratory1990"}
root = pathlib.Path(sys.argv[1]) / "results"
target = pathlib.Path(__file__).parent.parent / "SawTone/Resources/Headphones.txt"
ids = {l.split("\t")[0]: l.split("\t")[4] for l in target.read_text().split("\n")[1:] if l.count("\t") == 4 and l.split("\t")[1].rsplit(", ", 1)[0] not in EXCLUDED_SOURCES} if target.exists() else {}
kinds, lines, sources = {"PK": "P", "LSC": "L", "HSC": "H"}, [], {}
files = {str(f.relative_to(root)).lower(): f for f in root.rglob("* ParametricEQ.txt")}      # the list and the folders differ in case now and then
short = lambda v: f"{float(v):g}"
for name, link in re.findall(r"^- \[(.+?)\]\(\./(.+)\)\s*$", (root / "README.md").read_text(), re.M):
    folder = urllib.parse.unquote(link); by, kind = folder.split("/")[:2]
    if by in EXCLUDED_SOURCES: continue
    text = files[f"{folder}/{folder.split('/')[-1]} ParametricEQ.txt".lower()].read_text()
    name = "".join(c for c in name if unicodedata.category(c) != "Cf").strip()
    preamp = re.search(r"^Preamp: (-?[\d.]+) dB", text, re.M)[1]
    filters = re.findall(r"^Filter \d+: ON (PK|LSC|HSC) Fc ([\d.]+) Hz Gain (-?[\d.]+) dB Q ([\d.]+)", text, re.M)
    assert filters and len(filters) == len(re.findall(r"^Filter", text, re.M)), folder
    fields = [name, f"{by}, {kind.split()[-1]}", short(preamp), " ".join(kinds[k] + ",".join(map(short, v)) for k, *v in filters)]
    if name in ids: fields.append(ids[name])
    assert not any("\t" in f for f in fields); lines.append("\t".join(fields)); sources[by] = sources.get(by, 0) + 1
lines.sort(key=lambda l: l.split("\t")[0].casefold())
assert len({l.split("\t")[0] for l in lines}) == len(lines) and set(ids) <= {l.split("\t")[0] for l in lines}
people = sorted(sources, key=lambda s: -sources[s])
target.write_text(f"Correction profiles ({len(lines):,}) from the AutoEQ project (https://github.com/jaakkopasanen/AutoEq, MIT License, Copyright (c) 2018-2022 Jaakko Pasanen), "
                  f"computed from measurements by {', '.join(people[:-1])} and {people[-1]}. "
                  "AutoEq's MIT license covers its code only and does not by itself license the underlying measurements; see Licenses.txt.\n" + "\n".join(lines) + "\n")
print(len(lines), "profiles,", target.stat().st_size, "bytes")
