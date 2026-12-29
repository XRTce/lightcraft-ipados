#!/usr/bin/env bash
# Bring App/Resources/Localizable.xcstrings up to date with the texts in the code, after a build. macOS only.
# English is the key and the text; translations are added to the catalog, a missing one shows in English.
set -euo pipefail
cd "$(dirname "$0")/.."
data=()
while IFS= read -r f; do data+=(--stringsdata "$f"); done < <(find build/DerivedData/Build/Intermediates.noindex/LightCraftPad.build -path '*LightCraftPad.build/Objects-normal/arm64/*' -name '*.stringsdata')
[ ${#data[@]} -gt 0 ] || { echo "build the app first" >&2; exit 1; }
xcrun xcstringstool sync App/Resources/Localizable.xcstrings "${data[@]}"
python3 -c 'import json; print(len(json.load(open("App/Resources/Localizable.xcstrings"))["strings"]), "texts")'
