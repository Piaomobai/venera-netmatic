#!/usr/bin/env python3
"""Build comic_sources/ from the live test results.

One script per source: the first pinned candidate with the best verdict. Scripts
are copied byte for byte, and every one is credited to the repository and commit
it came from.

  build_bundle.py --results results.json --cache <dir of <sha256>.js> --out ../../comic_sources
"""
import argparse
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
# credits.json adds the licensed parts inside single scripts and where identical
# content appeared first.
LICENSES = {
    'BB-CHICKEN/venera-jm': 'Apache-2.0',
    'NONO-ChisaKotegawa/venera-sources': 'MIT',
    'mythic3011/venera-configs': 'Other',
}
# The author forbids copying this script, so the lists only point at their file.
# LX7kM9/venera-configs, README: original sources may be modified and
# re-published, but not copied as they are.
LINK_ONLY = {
    'zerobyw': ('LX7kM9/venera-configs',
                '9ce1be781d11347e2e6821facd2633f319ce2bc8', 'zero.js'),
}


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

    with open(os.path.join(run_sources.HERE, 'credits.json'), encoding='utf-8') as f:
        credits = json.load(f)
    shutil.rmtree(args.out, ignore_errors=True)
    os.makedirs(args.out)
    index, links, rows, used = [], [], [], set()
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
        note_zh = note_en = ''
        # A script that only differs from upstream in its version or update
        # address is credited to upstream, and upstream's own file is shipped.
        origin = item.get('upstream', item)
        shipped = origin
        if item['url'] is None:
            shipped = item
            note_zh, note_en = '（本项目修补）', ' (patched by this project)'
        repo = origin['repo']
        version = result['version'] if shipped is item else shipped['version']
        link_only = key in LINK_ONLY
        if link_only:
            repo_slug, commit, file = LINK_ONLY[key]
            origin = {'repo': repo_slug, 'commit': commit, 'file': file, 'version': version,
                      'url': 'https://raw.githubusercontent.com/%s/%s/%s' % (repo_slug, commit, file)}
            repo = repo_slug
        if not link_only:
            with open(os.path.join(args.out, file_name), 'wb') as f:
                f.write(run_sources.fetch(shipped, args.cache))
        # The commit that was downloaded is the one that can be checked.
        link = 'https://github.com/%s/blob/%s/%s' % (origin['repo'], origin['commit'], origin['file'])
        adult = result['key'] in run_sources.NO_IMAGE_KEYS
        entry = {
            'name': result['name'], 'fileName': file_name, 'key': key, 'version': str(version),
            'description': ('18+ | ' if adult else '') + repo + (' (patched)' if item['url'] is None else ''),
        }
        if link_only:
            entry['url'] = origin['url']
            del entry['fileName']
        index.append(entry)
        # The list without copies always points at the author's own file, so a
        # script patched here is listed as its unpatched original.
        linked = {'name': result['name'], 'key': key, 'url': origin['url'],
                  'version': str(origin['version'] or version),
                  'description': ('18+ | ' if adult else '') + repo}
        links.append(linked)
        credit = credits.get(file_name, {})
        notes = {'zh': [], 'en': []}
        if 'part' in credit:
            for lang in notes:
                notes[lang].append(credit['part'][lang])
        if 'sameContentFirstSeen' in credit:
            seen = credit['sameContentFirstSeen']
            notes['zh'].append('相同内容更早见于 %s（%s）' % (seen['repo'], seen['date']))
            notes['en'].append('identical content appeared earlier in %s (%s)' % (seen['repo'], seen['date']))
        if link_only:
            notes['zh'].append('作者不允许搬运，列表只指向原文件')
            notes['en'].append('the author does not allow copies; the list points at their file')
        rows.append({'verdict': result['verdict'], 'key': key, 'name': result['name'],
                     'version': version, 'file': origin['url'] if link_only else file_name,
                     'repo': repo, 'link': link, 'licence': LICENSES.get(origin['repo']),
                     'part': 'part' in credit, 'zh': note_zh, 'en': note_en,
                     'notes_zh': '；'.join(notes['zh']), 'notes_en': '; '.join(notes['en'])})

    licences = os.path.join(run_sources.HERE, 'licenses')
    shutil.copytree(licences, os.path.join(args.out, 'licenses'))
    with open(os.path.join(args.out, 'index.json'), 'w', encoding='utf-8') as f:
        json.dump(index, f, ensure_ascii=False, indent=1)
        f.write('\n')
    with open(os.path.join(args.out, 'index_links.json'), 'w', encoding='utf-8') as f:
        json.dump(links, f, ensure_ascii=False, indent=1)
        f.write('\n')
    counts = {g: sum(r['verdict'] == g for r in rows) for g, _, _ in GROUPS}
    write_readme(os.path.join(args.out, 'README.md'), rows, counts, 'zh')
    write_readme(os.path.join(args.out, 'README.en.md'), rows, counts, 'en')
    print('BUILT', len(rows), json.dumps(counts))


def write_readme(path, rows, counts, lang):
    zh = lang == 'zh'
    out = ['# ' + ('漫画源合集' if zh else 'Comic source collection'), '',
           '**简体中文** | [English](README.en.md)' if zh else '[简体中文](README.md) | **English**', '',
           ('这些漫画源内置于 Venera Netmatic：打开「漫画源」页，点「内置漫画源」，按需逐个添加。'
            '脚本来自上游 [venera-app/venera-configs](https://github.com/venera-app/venera-configs) 及各 fork，挑选实测可用的原样收录（本项目修补过的另行标明）。'
            '用法见[使用说明](../doc/comic_source_collection.md)。') if zh else
           ('These comic sources are built into Venera Netmatic: open Comic Source, choose Built-in sources and add the ones you want. '
            'The scripts come from upstream [venera-app/venera-configs](https://github.com/venera-app/venera-configs) and its forks; '
            'those that passed a live test are copied unchanged (the ones patched by this project are marked). '
            'See [usage](../doc/comic_source_collection.en.md).'), '',
           '## ' + ('版权与删除' if zh else 'Rights and removal'), '',
           ('脚本版权归原作者所有，每个脚本的来源仓库与提交见下表。本项目不主张这些脚本的任何权利。'
            '若侵权请联系删除：在 [GitHub Issues](https://github.com/Piaomobai/venera-netmatic/issues) 提出脚本名称即可，我们会移除。') if zh else
           ('Each script belongs to its authors; the repository and commit it came from are listed below. This project claims no rights in them. '
            'If a script infringes your rights, ask for its removal in [GitHub Issues](https://github.com/Piaomobai/venera-netmatic/issues), '
            'naming the script, and it will be taken out.'), '',
           ('共 %d 个。' if zh else '%d sources.') % len(rows)]
    licensed = [r for r in rows if r['licence']]
    part = [r for r in rows if r['part'] and not r['licence']]
    none = len(rows) - len(licensed) - len(part)
    names = lambda group: ('、' if zh else ', ').join(r['key'] for r in group)
    out += ['', '## ' + ('许可证情况' if zh else 'Licences'), '',
            ('- **有开源许可证（%d）**：%s。可按许可证使用和再发布，须保留版权与许可声明，见 [licenses/](licenses/)。' if zh else
             '- **Open-source licence (%d)**: %s. May be used and redistributed under it, keeping the copyright and licence notice; see [licenses/](licenses/).')
            % (len(licensed), names(licensed)),
            ('- **只有部分内容有许可证（%d）**：%s。移植来源或内含的库按各自许可证署名，脚本其余部分没有许可证。' if zh else
             '- **Licensed parts only (%d)**: %s. The ported or bundled code is credited under its licence; the rest of each script has none.')
            % (len(part), names(part)),
            ('- **没有开源许可证（%d）**：其余全部，含上游 venera-configs，版权归原作者。' if zh else
             '- **No open-source licence (%d)**: all the others, including upstream venera-configs. Their authors keep all rights.')
            % none,
            '',
            ('只指向原作者文件、不含脚本副本的列表：[index_links.json](index_links.json)。' if zh else
             'A list that only points at the authors\' own files, with no copies: [index_links.json](index_links.json).')]
    for group, title_zh, title_en in GROUPS:
        if not counts[group]:
            continue
        out += ['', '## %s (%d)' % (title_zh if zh else title_en, counts[group]), '',
                '| 名称 | key | 版本 | 来源 | 许可证 | 备注 |' if zh else '| Name | key | Version | Source | Licence | Notes |',
                '|---|---|---|---|---|---|']
        for r in rows:
            if r['verdict'] == group:
                out.append('| %s | [%s](%s) | %s | [%s](%s)%s | %s | %s |' % (
                    str(r['name']).replace('|', '/'), r['key'], r['file'], r['version'], r['repo'], r['link'],
                    r['zh'] if zh else r['en'], r['licence'] or ('无' if zh else 'none'),
                    r['notes_zh'] if zh else r['notes_en']))
    with open(path, 'w', encoding='utf-8') as f:
        f.write('\n'.join(out) + '\n')


if __name__ == '__main__':
    main()
