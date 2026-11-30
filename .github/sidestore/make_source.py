#!/usr/bin/env python3
"""Build a SideStore / AltStore source (apps.json) from this repository's releases.

Every IPA release made by the build workflows carries a `sidestore.json` asset that
describes it (bundle id, version, entitlements, ...). This script is stateless: it
rebuilds the whole source from the releases, so builds of different apps (and
branches) can run in any order and the newest run always publishes a complete file.

usage: make_source.py OWNER/REPO OUTPUT_DIR [--keep N]
env:   GITHUB_TOKEN (read access to the repository's releases)
"""
import argparse
import json
import os
from pathlib import Path
import urllib.request

API = 'https://api.github.com'


def request(url, accept='application/vnd.github+json'):
    headers = {'Accept': accept, 'X-GitHub-Api-Version': '2022-11-28', 'User-Agent': 'sidestore-source-builder'}
    token = os.environ.get('GITHUB_TOKEN')
    if token:
        headers['Authorization'] = f'Bearer {token}'
    with urllib.request.urlopen(urllib.request.Request(url, headers=headers), timeout=60) as response:
        return response.read()


def releases(repo):
    page = 1
    while True:
        batch = json.loads(request(f'{API}/repos/{repo}/releases?per_page=100&page={page}'))
        if not batch:
            return
        yield from batch
        page += 1


def collect(repo):
    builds = []
    for release in releases(repo):
        if release.get('draft'):
            continue
        assets = {asset['name']: asset for asset in release.get('assets', [])}
        meta_asset = assets.get('sidestore.json')
        if meta_asset is None:
            continue
        meta = json.loads(request(meta_asset['url'], accept='application/octet-stream'))
        ipa = assets.get(meta['ipa'])
        if ipa is None:
            continue
        meta['downloadURL'] = ipa['browser_download_url']
        meta['size'] = ipa['size']
        meta['releaseURL'] = release['html_url']
        meta['date'] = meta.get('date') or release['published_at']
        icon = assets.get('icon.png')
        meta['iconURL'] = icon['browser_download_url'] if icon else None
        builds.append(meta)
    return builds


def build_source(repo, builds, keep):
    owner, name = repo.split('/')
    source_url = f'https://raw.githubusercontent.com/{repo}/sidestore-source/apps.json'
    by_app = {}
    for build in builds:
        by_app.setdefault(build['bundleIdentifier'], []).append(build)
    apps = []
    for bundle_id, versions in sorted(by_app.items()):
        versions.sort(key=lambda b: (b['date'], int(b.get('buildVersion') or 0)), reverse=True)
        versions = versions[:keep]
        latest = versions[0]
        app = {
            'name': latest['name'],
            'bundleIdentifier': bundle_id,
            'developerName': latest.get('developerName', owner),
            'subtitle': latest.get('subtitle', ''),
            'localizedDescription': latest.get('description', ''),
            'iconURL': latest.get('iconURL') or '',
            'tintColor': latest.get('tintColor', '#5E5CE6'),
            'screenshots': [],
            'versions': [{
                'version': b['version'],
                'buildVersion': str(b.get('buildVersion', '')),
                'date': b['date'],
                'localizedDescription': b.get('notes', '') + f"\n\n{b['releaseURL']}",
                'downloadURL': b['downloadURL'],
                'size': b['size'],
                'minOSVersion': b.get('minOSVersion', '17.0'),
                'sha256': b.get('sha256', ''),
            } for b in versions],
            'appPermissions': {
                'entitlements': latest.get('entitlements', []),
                'privacy': latest.get('privacy', {}),
            },
            # Fields read by older AltStore / SideStore clients.
            'version': latest['version'],
            'versionDate': latest['date'],
            'versionDescription': latest.get('notes', ''),
            'downloadURL': latest['downloadURL'],
            'size': latest['size'],
        }
        apps.append(app)
    return {
        'name': f'{name} builds ({owner})',
        'identifier': f'io.github.{owner.lower()}.{name.lower()}',
        'subtitle': 'Sideload with SideStore; it re-signs and refreshes the apps on the iPad.',
        'description': 'IPA builds from GitHub Actions. Add this source in SideStore to install and update.',
        'sourceURL': source_url,
        'website': f'https://github.com/{repo}',
        'tintColor': '#5E5CE6',
        'apps': apps,
        'news': [],
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('repo')
    parser.add_argument('out', type=Path)
    parser.add_argument('--keep', type=int, default=5)
    args = parser.parse_args()
    source = build_source(args.repo, collect(args.repo), args.keep)
    args.out.mkdir(parents=True, exist_ok=True)
    (args.out / 'apps.json').write_text(json.dumps(source, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    for app in source['apps']:
        print(f"{app['bundleIdentifier']}: {', '.join(v['version'] + ' (' + v['buildVersion'] + ')' for v in app['versions'])}")
    print(source['sourceURL'])


if __name__ == '__main__':
    main()
