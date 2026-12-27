#!/usr/bin/env python3
"""Build comic_sources/ from the live test results.

One script per source: the first pinned candidate with the best verdict. Scripts
are copied byte for byte, and every one is credited to the repository and commit
it came from.

  build_bundle.py --results results.json --cache <dir of <sha256>.js> --out ../../comic_sources
"""
import argparse
import difflib
import json
import os
import shutil

import run_sources

GROUPS = [
    ('ok', '可用（搜索或浏览、详情、页面、图片全部通过）', 'Working (search or browse, details, pages and images)'),
    ('ok_pages_only', '成人图库类：只验证到页面列表，图片未下载', 'Adult galleries: verified up to the page list, no images downloaded'),
    ('ok_without_search', '可阅读，但搜索不可用', 'Readable, search does not work'),
    ('needs_login', '需要账号登录，未验证阅读', 'Needs an account, reading not verified'),
]
RANK = {name: i for i, (name, _, _) in enumerate(GROUPS)}
# Repository licence as reported by GitHub on 2026-12-28; the rest have no licence file.
LICENSES = {
    'BB-CHICKEN/venera-jm': 'Apache-2.0',
    'NONO-ChisaKotegawa/venera-sources': 'MIT',
    'mythic3011/venera-configs': 'Other',
}


def body_of(item, cache):
    return run_sources.fetch(item, cache).decode('utf-8', 'replace')


def patch_base(item, candidates, cache):
    """The pinned upstream script a locally patched file was made from."""
    own = body_of(item, cache).splitlines()
    best = max((c for c in candidates if c['url']),
               key=lambda c: difflib.SequenceMatcher(None, own, body_of(c, cache).splitlines()).ratio(),
               default=None)
    return best


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--results', required=True)
    p.add_argument('--cache', required=True)
    p.add_argument('--out', required=True)
    p.add_argument('--manifest', default=os.path.join(run_sources.HERE, 'manifest.json'))
    args = p.parse_args()
    with open(args.manifest, encoding='utf-8') as f:
        manifest = json.load(f)
    with open(args.results, encoding='utf-8') as f:
        results = json.load(f)

    chosen = {}
    for name, result in results.items():
        verdict = result['verdict']
        if verdict not in RANK or result['key'] not in manifest:
            continue
        key = result['realKey']
        order = (RANK[verdict], result['key'] != key, result['key'], result['index'])
        if key not in chosen or order < chosen[key][0]:
            chosen[key] = (order, result)

    shutil.rmtree(args.out, ignore_errors=True)
    os.makedirs(args.out)
    index, rows, used = [], [], set()
    for key in sorted(chosen, key=str.lower):
        result = chosen[key][1]
        candidates = manifest[result['key']]
        item = candidates[result['index']]
        # Keys can differ only in case; file names must not (macOS, Windows).
        stem = ''.join(c if c.isalnum() or c in '-_' else '_' for c in key)
        file_name, number = stem + '.js', 1
        while file_name.lower() in used:
            number += 1
            file_name = '%s_%d.js' % (stem, number)
        used.add(file_name.lower())
        with open(os.path.join(args.out, file_name), 'wb') as f:
            f.write(run_sources.fetch(item, args.cache))
        note_zh = note_en = ''
        origin = item
        if item['url'] is None:
            origin = patch_base(item, candidates, args.cache)
            note_zh, note_en = '（本项目修补）', ' (patched by this project)'
        repo = origin['repo']
        if 'venera-app' in origin.get('also', []):
            note_zh += '（与上游相同）'
            note_en += ' (same as upstream)'
        # The commit that was downloaded is the one that can be checked.
        link = 'https://github.com/%s/blob/%s/%s' % (origin['repo'], origin['commit'], origin['file'])
        adult = result['key'] in run_sources.NO_IMAGE_KEYS
        index.append({
            'name': result['name'], 'fileName': file_name, 'key': key, 'version': str(result['version']),
            'description': ('18+ | ' if adult else '') + repo + (' (patched)' if item['url'] is None else ''),
        })
        rows.append({'verdict': result['verdict'], 'key': key, 'name': result['name'],
                     'version': result['version'], 'file': file_name, 'repo': repo, 'link': link,
                     'licence': LICENSES.get(origin['repo']), 'zh': note_zh, 'en': note_en})

    licences = os.path.join(run_sources.HERE, 'licenses')
    shutil.copytree(licences, os.path.join(args.out, 'licenses'))
    with open(os.path.join(args.out, 'index.json'), 'w', encoding='utf-8') as f:
        json.dump(index, f, ensure_ascii=False, indent=1)
        f.write('\n')
    counts = {g: sum(r['verdict'] == g for r in rows) for g, _, _ in GROUPS}
    write_readme(os.path.join(args.out, 'README.md'), rows, counts, 'zh')
    write_readme(os.path.join(args.out, 'README.en.md'), rows, counts, 'en')
    print('BUILT', len(rows), json.dumps(counts))


def write_readme(path, rows, counts, lang):
    zh = lang == 'zh'
    out = ['# ' + ('漫画源合集' if zh else 'Comic source collection'), '',
           '**简体中文** | [English](README.en.md)' if zh else '[简体中文](README.md) | **English**', '',
           ('从上游 [venera-app/venera-configs](https://github.com/venera-app/venera-configs) 及各 fork 中挑出实测可用的脚本，原样收录（本项目修补过的另行标明）。'
            '脚本版权归原作者所有，来源见下表。用法见[使用说明](../doc/comic_source_collection.md)。') if zh else
           ('Scripts from upstream [venera-app/venera-configs](https://github.com/venera-app/venera-configs) and its forks that passed a live test, '
            'copied unchanged (the ones patched by this project are marked). Each script belongs to its authors; sources are listed below. '
            'See [usage](../doc/comic_source_collection.en.md).'), '',
           ('共 %d 个。' if zh else '%d sources.') % len(rows)]
    for group, title_zh, title_en in GROUPS:
        if not counts[group]:
            continue
        out += ['', '## %s (%d)' % (title_zh if zh else title_en, counts[group]), '',
                '| 名称 | key | 版本 | 来源 | 许可证 |' if zh else '| Name | key | Version | Source | Licence |',
                '|---|---|---|---|---|']
        for r in rows:
            if r['verdict'] == group:
                out.append('| %s | [%s](%s) | %s | [%s](%s)%s | %s |' % (
                    str(r['name']).replace('|', '/'), r['key'], r['file'], r['version'], r['repo'], r['link'],
                    r['zh'] if zh else r['en'], r['licence'] or ('无许可证文件' if zh else 'no licence file')))
    with open(path, 'w', encoding='utf-8') as f:
        f.write('\n'.join(out) + '\n')


if __name__ == '__main__':
    main()
