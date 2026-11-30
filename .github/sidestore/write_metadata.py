#!/usr/bin/env python3
"""Describe a signed .app/.ipa for make_source.py (runs on the macOS build runner).

usage: write_metadata.py APP IPA OUT_DIR
env:   SS_NAME SS_SUBTITLE SS_DESCRIPTION SS_NOTES SS_TINT SS_ICON (optional overrides)
Writes OUT_DIR/sidestore.json and OUT_DIR/icon.png.
"""
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import subprocess
import sys

app, ipa, out = Path(sys.argv[1]), Path(sys.argv[2]), Path(sys.argv[3])
with (app / 'Info.plist').open('rb') as stream:
    info = plistlib.load(stream)

raw = subprocess.run(['codesign', '-d', '--entitlements', '-', '--xml', str(app)],
                     capture_output=True, check=True).stdout
start = raw.find(b'<?xml')
entitlements = sorted(plistlib.loads(raw[start:]).keys()) if start >= 0 else []

privacy = {k: v for k, v in sorted(info.items()) if k.startswith('NS') and k.endswith('UsageDescription')}

meta = {
    'name': os.environ.get('SS_NAME') or info.get('CFBundleDisplayName') or info['CFBundleName'],
    'bundleIdentifier': info['CFBundleIdentifier'],
    'version': info['CFBundleShortVersionString'],
    'buildVersion': info['CFBundleVersion'],
    'minOSVersion': info.get('MinimumOSVersion', '17.0'),
    'date': datetime.datetime.now(datetime.timezone.utc).replace(microsecond=0).isoformat().replace('+00:00', 'Z'),
    'ipa': ipa.name,
    'sha256': hashlib.sha256(ipa.read_bytes()).hexdigest(),
    'subtitle': os.environ.get('SS_SUBTITLE', ''),
    'description': os.environ.get('SS_DESCRIPTION', ''),
    'notes': os.environ.get('SS_NOTES', ''),
    'tintColor': os.environ.get('SS_TINT', '#5E5CE6'),
    'developerName': os.environ.get('SS_DEVELOPER', os.environ.get('GITHUB_REPOSITORY_OWNER', '')),
    'entitlements': entitlements,
    'privacy': privacy,
}
out.mkdir(parents=True, exist_ok=True)
(out / 'sidestore.json').write_text(json.dumps(meta, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
icon = Path(os.environ.get('SS_ICON', 'app/Assets.xcassets/AppIcon.appiconset/AppIcon-1024.png'))
if icon.is_file():
    shutil.copyfile(icon, out / 'icon.png')
print(json.dumps(meta, ensure_ascii=False, indent=2))
