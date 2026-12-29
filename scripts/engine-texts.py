#!/usr/bin/env python3
"""Write build/Engine.xcstrings: what the engine says in English (sliders, undo steps, tasks, rules), in the app's other
languages. The desktop app's translations, and App/Engine.json for what they lack. Run by generate.sh."""

import json
import pathlib

root = pathlib.Path(__file__).resolve().parent.parent
strings = {}
for language, own in json.loads((root / "App/Engine.json").read_text()).items():
    texts = json.loads((root / f"engine/crates/ui-egui/locales/{language}.json").read_text()) | own
    for english, text in texts.items():
        if english:
            strings.setdefault(english, {"extractionState": "manual", "localizations": {}})["localizations"][language] = {
                "stringUnit": {"state": "translated", "value": text}}
(root / "build").mkdir(exist_ok=True)
(root / "build/Engine.xcstrings").write_text(
    json.dumps({"sourceLanguage": "en", "strings": strings, "version": "1.0"}, ensure_ascii=False, indent=1))
print(len(strings), "engine texts")
