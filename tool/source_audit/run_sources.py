#!/usr/bin/env python3
"""Live test of comic source scripts through the Venera headless CLI.

For every source key: try the candidate scripts in order until one can search
(or browse), open a comic, list the pages of a chapter and fetch three of them.
Each script gets its own empty data directory. Pictures are decoded by the App,
checked for size and deleted without being looked at.

  run_sources.py --app <executable> --work <dir inside the app container>
                 [--jobs 4] [--only key1,key2] [--wrap "xvfb-run -a"]
"""
import argparse
import concurrent.futures
import hashlib
import json
import os
import shlex
import shutil
import subprocess
import sys
import threading
import time
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
LOCK = threading.Lock()
KEYWORDS = ['恋', 'love']
# Adult doujin / gallery sources: the first hit cannot be controlled, so stop at
# the page list, download no pictures and keep no titles.
NO_IMAGE_KEYS = {
    'ehentai', 'nhentai', 'hitomi', 'jm', 'jmx', 'picacg', 'wnacg', 'hcomic', 'hentaiera',
    'hentaifox', 'hanime1', 'hanime1_comics', 'nonhentai', 'nonjm', 'noymanga', 'KomiicH',
    'wmtt5', 'pixiv', 'pixiv_token', 'acg51', 'buondua',
}


class Cli:
    def __init__(self, args, data):
        self.base = shlex.split(args.wrap) + [
            args.app, '--headless', '--json', '--data-dir', data, '--timeout', str(args.timeout)]
        self.limit = args.timeout + 45
        self.calls = 0

    def run(self, *cmd):
        self.calls += 1
        try:
            p = subprocess.run(self.base + list(cmd), capture_output=True, timeout=self.limit)
        except subprocess.TimeoutExpired:
            return False, {'code': 'timeout', 'message': 'killed after %ss' % self.limit}
        last = None
        for line in p.stdout.decode('utf-8', 'replace').splitlines():
            line = line.strip()
            if line.startswith('{'):
                try:
                    last = json.loads(line)
                except ValueError:
                    pass
        if last is None:
            tail = p.stderr.decode('utf-8', 'replace')[-300:]
            return False, {'code': 'no_output', 'message': 'exit %s %s' % (p.returncode, tail)}
        if last.get('status') == 'success':
            return True, last.get('data') or {}
        return False, {'code': last.get('code'), 'message': str(last.get('message'))[:300]}


def err(step, data):
    return {'step': step, 'code': data.get('code'), 'message': data.get('message')}


def fetch(item, cache):
    if item['url'] is None:
        with open(os.path.join(HERE, 'patched', item['file']), 'rb') as f:
            body = f.read()
    else:
        path = os.path.join(cache, item['sha256'] + '.js')
        if os.path.exists(path):
            with open(path, 'rb') as f:
                body = f.read()
        else:
            with urllib.request.urlopen(item['url'], timeout=60) as r:
                body = r.read()
            with open(path, 'wb') as f:
                f.write(body)
    if hashlib.sha256(body).hexdigest() != item['sha256']:
        raise ValueError('checksum mismatch for %s %s' % (item['repo'], item['file']))
    return body


def candidates_from_lists(cli, key, caps, result):
    """Comics for sources whose search does not work: explore, ranking, category."""
    ok, data = cli.run('explore', 'list', key)
    if ok:
        pages = data.get('pages') or data.get('items') or []
        if pages:
            title = pages[0].get('title') if isinstance(pages[0], dict) else pages[0]
            ok2, listing = cli.run('explore', 'get', key, str(title))
            result['explore'] = 'ok' if ok2 and find_comics(listing) else (
                'empty' if ok2 else listing.get('code'))
            if ok2 and find_comics(listing):
                return find_comics(listing)
        else:
            result['explore'] = 'none'
    else:
        result['explore'] = data.get('code')
    return []


def ranking_check(cli, key, caps, result):
    if not caps.get('ranking'):
        result['ranking'] = 'none'
        return []
    ok, data = cli.run('ranking', 'options', key)
    if not ok:
        result['ranking'] = data.get('code')
        return []
    options = data.get('options') or data.get('items') or []
    result['rankingOptions'] = options
    if not options:
        result['ranking'] = 'empty'
        return []
    first = next(iter(options))
    if isinstance(first, dict):
        first = first.get('value') or first.get('key') or first.get('id')
    ok, data = cli.run('ranking', 'get', key, str(first))
    comics = find_comics(data) if ok else []
    result['ranking'] = 'ok' if comics else ('empty' if ok else data.get('code'))
    return comics


def find_comics(node):
    """First list of comic objects anywhere in a list result."""
    if isinstance(node, list):
        if node and isinstance(node[0], dict) and 'id' in node[0] and 'title' in node[0]:
            return node
        for item in node:
            found = find_comics(item)
            if found:
                return found
    elif isinstance(node, dict):
        for value in node.values():
            found = find_comics(value)
            if found:
                return found
    return []


def chapter_ids(chapters):
    if not isinstance(chapters, dict):
        return []
    out = []
    for name, value in chapters.items():
        if isinstance(value, dict):
            out.extend(value.keys())
        else:
            out.append(name)
    return out


def read_comic(cli, key, comic, data_dir, result, pages_only=False):
    cid = str(comic['id'])
    ok, detail = cli.run('comic', 'get', key, cid)
    if not ok:
        return err('detail', detail)
    result['comic'] = {'id': cid, 'title': '' if pages_only else str(detail.get('title'))[:80],
                       'updateTime': str(detail.get('updateTime'))[:60]}
    ids = chapter_ids(detail.get('chapters'))
    result['chapterCount'] = len(ids)
    # The first chapter, then the last one: some sites lock one end.
    tries = [None] if not ids else [ids[0]] + ([ids[-1]] if len(ids) > 1 else [])
    failure = None
    for chapter in tries:
        extra = [] if chapter is None else ['--chapter', str(chapter)]
        ok, pages = cli.run('comic', 'pages', key, cid, *extra)
        if not ok:
            failure = err('pages', pages)
            continue
        total = pages.get('totalPages') or 0
        result['totalPages'] = total
        if not total:
            failure = {'step': 'pages', 'code': 'empty', 'message': 'no pages'}
            continue
        if pages_only:
            result['images'] = 'not_downloaded'
            return None
        images, bad = [], None
        for number in sorted({1, (total + 1) // 2, total}):
            target = os.path.join(data_dir, 'page-%d.bin' % number)
            ok, info = cli.run('comic', 'image', key, cid, *(extra + ['--page', str(number), '--output', target]))
            if os.path.exists(target):
                os.remove(target)
            if not ok:
                bad = err('image %d/%d' % (number, total), info)
                break
            images.append({k: info.get(k) for k in ('page', 'width', 'height', 'originalBytes', 'mimeType')})
        result['images'] = images
        if bad is None:
            return None
        failure = bad
    return failure


def test_script(args, key, index, item):
    name = '%s__%d' % (''.join(c if c.isalnum() or c in '-_' else '_' for c in key), index)
    data = os.path.join(args.work, 'data', name)
    shutil.rmtree(data, ignore_errors=True)
    os.makedirs(os.path.join(data, 'comic_source'))
    result = {'key': key, 'index': index, 'repo': item['repo'], 'commit': item['commit'],
              'file': item['file'], 'version': item['version']}
    start = time.time()
    cli = Cli(args, data)
    try:
        body = fetch(item, args.cache)
        with open(os.path.join(data, 'comic_source', os.path.basename(item['file'])), 'wb') as f:
            f.write(body)
        ok, listing = cli.run('sources', 'list')
        if not ok:
            result['failure'] = err('load', listing)
            return result
        sources = [s for s in listing.get('sources', [])]
        if not sources:
            result['failure'] = {'step': 'load', 'code': 'not_loaded',
                                 'message': json.dumps(listing.get('loadErrors'), ensure_ascii=False)[:300]}
            return result
        source = sources[0]
        real_key = source['key']
        result.update(realKey=real_key, name=source.get('name'), version=source.get('version'))
        caps = source.get('capabilities') or {}
        result['capabilities'] = sorted(k for k, v in caps.items() if v is True)

        comics, search_failure = [], None
        if caps.get('search'):
            for keyword in KEYWORDS:
                ok, found = cli.run('search', real_key, keyword)
                if not ok:
                    search_failure = err('search', found)
                    break
                comics = find_comics(found)
                if comics:
                    result['search'] = 'ok'
                    result['keyword'] = keyword
                    break
            if not comics:
                result['search'] = search_failure['code'] if search_failure else 'empty'
                result['searchMessage'] = (search_failure or {}).get('message')
        else:
            result['search'] = 'none'
        ranked = ranking_check(cli, real_key, caps, result)
        if not comics:
            comics = candidates_from_lists(cli, real_key, caps, result) or ranked
        else:
            candidates_from_lists(cli, real_key, caps, result)
        if not comics:
            result['failure'] = search_failure or {'step': 'list', 'code': 'empty', 'message': 'no comics from search, ranking or explore'}
            return result
        failure = None
        for comic in comics[:2]:
            failure = read_comic(cli, real_key, comic, data, result, key in NO_IMAGE_KEYS)
            if failure is None or failure.get('code') == 'authentication_required':
                break
        if failure:
            result['failure'] = failure
        return result
    except Exception as e:  # keep the batch going and keep the reason
        result['failure'] = {'step': 'runner', 'code': type(e).__name__, 'message': str(e)[:300]}
        return result
    finally:
        result['calls'] = cli.calls
        result['seconds'] = round(time.time() - start)
        result['verdict'] = verdict(result)
        shutil.rmtree(data, ignore_errors=True)


def verdict(r):
    failure = r.get('failure')
    if failure is None:
        if r.get('images') == 'not_downloaded':
            return 'ok_pages_only'
        return 'ok' if r.get('search') in ('ok', 'none') else 'ok_without_search'
    if failure.get('code') == 'authentication_required':
        return 'needs_login'
    return 'fail'


def test_key(args, key, items, results):
    for index, item in enumerate(items):
        if '%s#%d' % (key, index) in results:
            r = results['%s#%d' % (key, index)]
        else:
            r = test_script(args, key, index, item)
            with LOCK:
                results['%s#%d' % (key, index)] = r
                tmp = args.results + '.tmp'
                with open(tmp, 'w', encoding='utf-8') as f:
                    json.dump(results, f, ensure_ascii=False, indent=1)
                os.replace(tmp, args.results)
                print('%-28s #%d %-18s %-4ss %s' % (key, index, r['verdict'], r['seconds'],
                      json.dumps(r.get('failure'), ensure_ascii=False)[:150] if r.get('failure') else ''), flush=True)
        if r['verdict'] in ('ok', 'ok_pages_only', 'needs_login'):
            break


def main():
    p = argparse.ArgumentParser()
    p.add_argument('--app', required=True)
    p.add_argument('--work', required=True)
    p.add_argument('--jobs', type=int, default=4)
    p.add_argument('--timeout', type=int, default=40)
    p.add_argument('--only')
    p.add_argument('--wrap', default='')
    p.add_argument('--manifest', default=os.path.join(HERE, 'manifest.json'))
    args = p.parse_args()
    args.work = os.path.abspath(args.work)
    args.cache = os.path.join(args.work, 'scripts')
    args.results = os.path.join(args.work, 'results.json')
    os.makedirs(args.cache, exist_ok=True)
    with open(args.manifest, encoding='utf-8') as f:
        manifest = json.load(f)
    if args.only:
        manifest = {k: manifest[k] for k in args.only.split(',')}
    results = {}
    if os.path.exists(args.results):
        with open(args.results, encoding='utf-8') as f:
            results = json.load(f)
    with concurrent.futures.ThreadPoolExecutor(args.jobs) as pool:
        futures = [pool.submit(test_key, args, k, v, results) for k, v in manifest.items()]
        for done in concurrent.futures.as_completed(futures):
            done.result()
    counts = {}
    for k in manifest:
        best = [results[x]['verdict'] for x in results if x.rsplit('#', 1)[0] == k]
        top = next((v for v in ('ok', 'ok_pages_only', 'ok_without_search', 'needs_login') if v in best), 'fail')
        counts[top] = counts.get(top, 0) + 1
    print('DONE', json.dumps(counts))


if __name__ == '__main__':
    sys.exit(main())
