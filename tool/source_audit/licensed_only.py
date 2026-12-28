#!/usr/bin/env python3
"""Keep only openly licensed scripts in the app's built-in sources.

Run on a packaging checkout before `flutter build`. A script without an
open-source licence is deleted and its entry becomes a link to the author's own
file, which the app downloads when the user adds it. A script this project
patched is replaced by the link to the unpatched original.

  licensed_only.py [--dir comic_sources]
"""
import argparse
import json
import os

import build_bundle

# Licences that allow redistributing the copy ('Other' is not one of them).
OPEN = {'MIT', 'Apache-2.0'}


def main():
    p = argparse.ArgumentParser(description=__doc__.split('\n')[0])
    p.add_argument('--dir', default=os.path.join(
        os.path.dirname(os.path.abspath(__file__)), '..', '..', 'comic_sources'))
    directory = p.parse_args().dir
    with open(os.path.join(directory, 'index.json'), encoding='utf-8') as f:
        index = json.load(f)
    with open(os.path.join(directory, 'index_links.json'), encoding='utf-8') as f:
        links = {entry['key']: entry['url'] for entry in json.load(f)}
    kept = linked = 0
    for entry in index:
        repo = entry['description'].split('| ')[-1].replace(' (patched)', '')
        if 'url' not in entry and build_bundle.LICENSES.get(repo) in OPEN:
            kept += 1
            continue
        linked += 1
        if 'url' in entry:
            continue
        os.remove(os.path.join(directory, entry.pop('fileName')))
        entry['url'] = links[entry['key']]
        entry['description'] = entry['description'].replace(' (patched)', '')
    with open(os.path.join(directory, 'index.json'), 'w', encoding='utf-8') as f:
        json.dump(index, f, ensure_ascii=False, indent=1)
        f.write('\n')
    print('SHIPPED', kept, 'LINKED', linked)


if __name__ == '__main__':
    main()
