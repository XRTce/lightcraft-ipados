#!/usr/bin/env python3
"""Print the SideStore / AltStore source for one release: sidestore-source.py IPA VERSION BUILD OWNER/REPO TAG"""

import datetime
import json
import os
import plistlib
import re
import sys
import zipfile

ipa, version, build, repo, tag = sys.argv[1:]
with zipfile.ZipFile(ipa) as z:
    info = plistlib.loads(z.read(next(n for n in z.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n))))
# (AltStore compares what the source says the app may ask for with what the app holds)
privacy = {key: text for key, text in info.items() if re.fullmatch(r"NS\w+UsageDescription", key)}
print(json.dumps({
    "name": "LightCraft for iPad and iPhone",
    "identifier": "io.github.xrtce.LightCraftPad.source",
    "apps": [{
        "name": "LightCraft",
        "bundleIdentifier": "io.github.xrtce.LightCraftPad",
        "developerName": repo.split("/")[0],
        "localizedDescription": "Photo library and raw developer. Community app for iPad and iPhone on the open-source LightCraft engine.",
        "iconURL": f"https://raw.githubusercontent.com/{repo}/{tag}/App/Resources/Assets.xcassets/AppIcon.appiconset/icon.png",
        "versions": [{
            "version": version,
            "buildVersion": build,
            "date": datetime.date.today().isoformat(),
            "downloadURL": f"https://github.com/{repo}/releases/download/{tag}/{os.path.basename(ipa)}",
            "size": os.path.getsize(ipa),
            "minOSVersion": "26.0",
        }],
        "appPermissions": {"entitlements": ["com.apple.security.application-groups"], "privacy": privacy},
    }],
}, indent=2))
