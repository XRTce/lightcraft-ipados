#!/usr/bin/env python3
"""Write build/Licenses.json: every Rust crate linked into the app, with its licence texts, for Settings > Licences.
Reads what cargo has already downloaded; run by generate.sh."""

import json
import pathlib
import subprocess

root = pathlib.Path(__file__).resolve().parent.parent
meta = json.loads(subprocess.run(
    ["cargo", "metadata", "--locked", "--format-version", "1", "--filter-platform", "aarch64-apple-ios",
     "--manifest-path", root / "bridge/Cargo.toml"], check=True, capture_output=True).stdout)
packages = {p["id"]: p for p in meta["packages"]}
nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}

# What is linked: normal dependencies only, no build scripts, no macros, no tests.
todo, linked = [next(i for i, p in packages.items() if p["name"] == "lightcraft-ipad")], set()
while todo:
    at = todo.pop()
    if at in linked or any("proc-macro" in t["kind"] for t in packages[at]["targets"]):
        continue
    linked.add(at)
    todo += [d["pkg"] for d in nodes[at]["deps"] if any(k["kind"] is None for k in d["dep_kinds"])]

texts, crates = [], []
for p in sorted((packages[i] for i in linked), key=lambda p: (p["name"], p["version"])):
    if p["source"] is None:  # LightCraft itself
        continue
    folder = pathlib.Path(p["manifest_path"]).parent
    # (a workspace in one repository keeps its licence at the top, and git checkouts have it there)
    places = [folder] if p["source"].startswith("registry") else [folder, *list(folder.parents)[:3]]
    files = next((found for place in places if (found := sorted(
        f for f in place.iterdir() if f.is_file() and f.name.upper().startswith(("LICENSE", "LICENCE", "COPYING", "NOTICE", "UNLICENSE"))))), [])
    own = []
    for f in files:
        text = f.read_text(errors="replace").strip()
        if text not in texts:
            texts.append(text)
        own.append(texts.index(text))
    crates.append({"name": p["name"], "version": p["version"], "license": p["license"] or "see text", "url": p["repository"], "texts": own})

notice = (root / "engine/NOTICE").read_text()
out = root / "build/Licenses.json"
out.parent.mkdir(exist_ok=True)
out.write_text(json.dumps({"notice": notice, "crates": crates, "texts": texts}, ensure_ascii=False))
bare = [c["name"] for c in crates if not c["texts"]]
print(f"{len(crates)} crates, {len(texts)} licence texts, {out.stat().st_size // 1024} KB; without a text file: {', '.join(bare) or 'none'}")
