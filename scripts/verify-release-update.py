#!/usr/bin/env python3
"""Check a shared desktop release against the snapshot taken before updating it."""
import argparse
import hashlib
import json
from pathlib import Path
import re


def other_notes(body, platform):
    """Keep the prefix and suffix verbatim, omitting the selected level-two section."""
    headings = []
    fence = None
    for line in re.finditer(r'^.*$', body, re.MULTILINE):
        text = line[0].rstrip('\r')
        marker = re.match(r'^ {0,3}(`{3,}|~{3,})(.*)$', text)
        if marker:
            if fence is None:
                fence = marker[1]
            elif marker[1].startswith(fence) and not marker[2].strip():
                fence = None
            continue
        heading = re.match(r'^ {0,3}##[ \t]+(.+)', text)
        if fence is None and heading:
            headings.append((line.start(), heading[1]))
    matches = [i for i, (_, title) in enumerate(headings)
               if re.match(re.escape(platform) + r'(?=$|[（( \t])', title)]
    if len(matches) != 1:
        raise ValueError(f'Expected exactly one ## {platform} section')
    index = matches[0]
    end = headings[index + 1][0] if index + 1 < len(headings) else len(body)
    return body[:headings[index][0]], body[end:]


def verify(before, after, platform, installer):
    tag = before['tagName']
    if after['tagName'] != tag or not re.fullmatch(r'v\d+\.\d+\.\d+', tag):
        raise ValueError('Release tags differ or have an unsupported version')
    version = tag[1:]
    name = f'Charkle-{version}-arm64.dmg' if platform == 'macOS' else f'Charkle_{version}_x64-setup.exe'
    if installer.name != name:
        raise ValueError(f'Expected the {platform} installer {name}')
    if other_notes(before['body'], platform) != other_notes(after['body'], platform):
        raise ValueError('Release notes outside the selected platform section changed')

    def assets(snapshot):
        entries = {item['name']: item for item in snapshot['assets']}
        if len(entries) != len(snapshot['assets']):
            raise ValueError('Duplicate asset name')
        return entries

    previous, current = assets(before), assets(after)
    previous.pop(name, None)
    uploaded = current.pop(name, None)
    def fingerprints(entries):
        # Downloads during a release update change downloadCount on otherwise identical assets.
        fields = ('id', 'state', 'size', 'digest', 'updatedAt')
        return {key: tuple(value[field] for field in fields) for key, value in entries.items()}

    if fingerprints(previous) != fingerprints(current):
        raise ValueError('Another release asset changed; inspect the concurrent update')
    if not uploaded or uploaded['state'].lower() != 'uploaded':
        raise ValueError(f'Missing uploaded asset {name}')
    digest = hashlib.sha256()
    with installer.open('rb') as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b''):
            digest.update(chunk)
    if uploaded['size'] != installer.stat().st_size or uploaded['digest'] != 'sha256:' + digest.hexdigest():
        raise ValueError(f'Uploaded bytes or SHA-256 do not match {name}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('platform', choices=['macOS', 'Windows'])
    for arg in ('before', 'after'):
        parser.add_argument(arg, type=Path, help='gh release view TAG --json tagName,body,assets output')
    parser.add_argument('installer', type=Path)
    args = parser.parse_args()
    try:
        verify(json.loads(args.before.read_text()), json.loads(args.after.read_text()), args.platform, args.installer)
    except (ValueError, KeyError, OSError) as exc:
        parser.exit(1, f'Release verification failed: {exc}\n')
    print('Release update verified')
