#!/usr/bin/env python3
"""一个命令跑完所有能自动化的测试，并写出报告。在 Ubuntu 24.04 x86_64 上运行：

    python3 tool/test_all.py

它会检查版本号与文档、静态分析、跑全部 Flutter 与网关测试、编译 Linux 版，
再启动编译出来的程序跑 Headless 与界面测试。报告写到 build/test-report.md。

选项：
    --executable 文件           测这个已编译的 bundle/venera_netmatic，不重新编译
    --previous-executable 文件  上一个公开版的程序，用来测“先用旧版打开，再换新版”
    --skip 名称                 跳过某一步，可重复；报告会写明跳过了
"""
import argparse
import concurrent.futures
import datetime
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import time

from coverage_check import check_coverage

ROOT = pathlib.Path(__file__).resolve().parent.parent
LOGS = ROOT / 'build' / 'test-logs'
BUNDLE = ROOT / 'build/linux/x64/release/bundle/venera_netmatic'


def check_versions():
    """版本号散落在几个文件里，漏改一处会让更新提示或漫画源兼容判断出错。"""
    def find(name, pattern):
        match = re.search(pattern, (ROOT / name).read_text(encoding='utf-8'), re.M)
        return match.group(1) if match else None

    full = find('pubspec.yaml', r'^version: *(\S+)')
    version = full.split('+')[0]
    found = {
        'lib/foundation/app.dart': find('lib/foundation/app.dart', r'version = "([^"]+)"'),
        'windows/runner/Runner.rc': find('windows/runner/Runner.rc', r'VERSION_AS_STRING "([^"]+)"'),
        'docker/mcp_tools.py': find('docker/mcp_tools.py', r'SERVER_INFO.*?[\'"]version[\'"]: *[\'"]([^\'"]+)'),
        'CHANGELOG.md': find('CHANGELOG.md', r'^## (?!未发布)(\S+)'),
        'CHANGELOG.en.md': find('CHANGELOG.en.md', r'^## (?!Unreleased)(\S+)'),
    }
    problems = [f'{name}：{value}，应为 {version}' for name, value in found.items()
                if value is None or value.split('+')[0] != version]
    return problems


def check_docs():
    """每份说明都要有中文和英文两版。"""
    problems = []
    for path in [*ROOT.glob('*.md'), *ROOT.glob('doc/*.md')]:
        other = (path.with_name(path.name.replace('.en.md', '.md')) if path.name.endswith('.en.md')
                 else path.with_suffix('.en.md'))
        if not other.exists():
            problems.append(f'{path.relative_to(ROOT)} 缺少 {other.name}')
    return problems


# 每个平台的安装包都要带上同样的 Headless 程序和说明，清单分别写在这几个文件里
PACKAGE_LISTS = ('tool/cloud_linux_env.sh', 'tool/cloud_mac_build.sh', 'tool/cloud_win_build.ps1',
                 '.github/workflows/test-release.yml')


def check_package_lists():
    """各平台打包时复制的 Headless 文件要一致，说明也不能漏。"""
    problems = []
    copied = {'docker': [], 'doc': []}
    for name in PACKAGE_LISTS:
        # 反斜杠续行的命令并成一行，一条复制命令就是一份清单
        text = (ROOT / name).read_text(encoding='utf-8-sig').replace('\\\n', ' ')
        for folder, marker in (('docker', 'docker/api_server.py'), ('doc', 'doc/headless_doc.md')):
            lists = [set(re.findall(rf'(?<![\w/]){folder}/[\w.-]+', line))
                     for line in text.splitlines() if marker in line and re.search(r'\bcp\b|Copy-Item', line)]
            if not lists:
                problems.append(f'{name} 里找不到复制 {marker} 的命令')
            copied[folder] += [(name, files) for files in lists]
    needed = {'docker': set(), 'doc': {f'doc/{path.name}' for path in ROOT.glob('doc/headless_*.md')}}
    for folder, lists in copied.items():
        everything = needed[folder].union(*(files for _, files in lists))
        for name, files in lists:
            if missing := sorted(everything - files):
                problems.append(f'{name} 漏了 {"、".join(missing)}')
    # 两个 Docker 映像各自只带要用的程序，但带了哪个，就要连它 import 的一起带上
    for name in ('docker/Dockerfile.api', 'docker/Dockerfile.worker'):
        for line in (ROOT / name).read_text(encoding='utf-8').splitlines():
            files = set(re.findall(r'docker/\w+\.py', line))
            imported = {f'docker/{module}.py' for file in files for module in re.findall(
                r'^(?:import|from) (\w+)', (ROOT / file).read_text(encoding='utf-8'), re.M)}
            if missing := sorted(file for file in imported - files if (ROOT / file).exists()):
                problems.append(f'{name} 漏了 {"、".join(missing)}')
    return problems


class Runner:
    def __init__(self, options):
        self.options = options
        self.results = []

    def add(self, name, state, detail='', seconds=0.0):
        self.results.append({'name': name, 'state': state, 'detail': detail, 'seconds': seconds})
        mark = {'passed': '通过', 'failed': '失败', 'skipped': '跳过'}[state]
        print(f'[{mark}] {name}（{seconds:.0f} 秒）{detail}', flush=True)

    def check(self, name, function):
        problems = function()
        self.add(name, 'failed' if problems else 'passed', '；'.join(problems))

    def command(self, name, command, forbid=None, env=None):
        """执行一步，完整输出存到日志。forbid 是出现就算失败的文字。"""
        if any(text in name for text in self.options.skip):
            self.add(name, 'skipped', '用 --skip 跳过')
            return False
        log = LOGS / f'{re.sub(r"[^0-9A-Za-z一-鿿]+", "-", name)}.log'
        began = time.monotonic()
        with open(log, 'w', encoding='utf-8') as output:
            code = subprocess.run(command, cwd=ROOT, stdout=output, stderr=subprocess.STDOUT,
                                  env={**os.environ, **(env or {})}).returncode
        text = log.read_text(encoding='utf-8', errors='replace')
        seconds = time.monotonic() - began
        if code or (forbid and forbid in text):
            reason = f'出现 {forbid}' if forbid and forbid in text else f'结束码 {code}'
            self.add(name, 'failed', f'{reason}，见 {log.relative_to(ROOT)}', seconds)
            return False
        summary = re.findall(r'(\+\d+(?: ~\d+)?: All tests passed!|共 \d+ 项：.*|共 \d+ 項：.*)', text)
        self.add(name, 'passed', summary[-1] if summary else '', seconds)
        return True


def git(*arguments):
    return subprocess.run(['git', *arguments], cwd=ROOT, capture_output=True, text=True).stdout.strip()


def write_report(runner, scenarios, executable):
    lines = [
        '# 自动测试报告', '',
        f'- 提交：`{git("rev-parse", "HEAD")}`' + ('（有未提交的改动）' if git('status', '--porcelain') else ''),
        f'- 版本：{re.search(r"^version: *(.*)", (ROOT / "pubspec.yaml").read_text(), re.M).group(1)}',
        f'- 时间：{datetime.datetime.now().astimezone():%Y-%m-%d %H:%M %Z}',
        f'- 测试的程序：`{executable}`', '',
        '| 步骤 | 结果 | 说明 |', '|---|---|---|',
    ]
    marks = {'passed': '通过', 'failed': '**失败**', 'skipped': '跳过'}
    for result in runner.results:
        lines.append(f"| {result['name']} | {marks[result['state']]} | {result['detail'].replace('|', '/')} |")
    if scenarios:
        lines += ['', '## 界面情境', '', '| 情境 | 结果 | 说明 |', '|---|---|---|']
        for result in scenarios:
            detail = result.get('detail', '').replace('\n', ' ').replace('|', '/')[:200]
            lines.append(f"| {result['name']} | {marks[result['state']]} | {detail} |")
    lines += [
        '', '## 这份报告没有测到的', '',
        '- Android、iOS、macOS、Windows 的安装包。它们与 Linux 版共用 Dart 代码，但原生代码、'
        '打包、签名、权限和文件夹选择完全没有测到。',
        '- 真实的漫画网站、账号登录、Cloudflare 验证，以及真实的 NAS 设备。',
        '- 画面是否美观、动画是否流畅、显卡与特定机型的问题。',
    ]
    path = ROOT / 'build' / 'test-report.md'
    path.write_text('\n'.join(lines) + '\n', encoding='utf-8')
    return path


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--executable')
    parser.add_argument('--previous-executable')
    parser.add_argument('--skip', action='append', default=[])
    options = parser.parse_args()
    if not shutil.which('flutter'):
        sys.exit('找不到 flutter。先把 Flutter 3.47.3 的 bin 加入 PATH。')
    LOGS.mkdir(parents=True, exist_ok=True)
    runner = Runner(options)
    runner.check('版本号一致', check_versions)
    runner.check('文档中英双版', check_docs)
    runner.check('各平台打包清单一致', check_package_lists)
    runner.check('功能与测试的对照表没有遗漏', check_coverage)
    runner.command('依赖', ['flutter', 'pub', 'get', '--enforce-lockfile'])

    built = bool(options.executable)
    executable = pathlib.Path(options.executable).resolve() if built else BUNDLE
    if not built:
        built = runner.command('编译 Linux 版', ['flutter', 'build', 'linux', '--release', '--no-pub'])
    # 编译出来的 QuickJS 库让漫画源脚本相关的测试不再被跳过。
    library = {'LD_LIBRARY_PATH': str(executable.parent / 'lib')} if built else {}
    runner.command('静态分析', ['flutter', 'analyze', '--no-pub'])
    runner.command('Flutter 测试', ['flutter', 'test', '--no-pub', '-r', 'expanded', '-j', '4'],
                   forbid='LateInitializationError:', env=library)
    for name in ('gateway', 'client', 'gateway_ai'):
        runner.command(f'Headless {name}', [sys.executable, '-B', f'tool/headless_{name}_test.py'])

    scenarios = []
    if built:
        with tempfile.TemporaryDirectory(prefix='vt-') as scratch:
            report = pathlib.Path(scratch) / 'gui.json'
            gui = [sys.executable, 'tool/gui_test.py', '--executable', str(executable),
                   '--report', str(report), '--keep', str(LOGS / 'gui-failures')]
            if options.previous_executable:
                gui += ['--previous-executable', options.previous_executable]

            def smoke(name):
                runner.command(f'Headless {name} 冒烟', [
                    'xvfb-run', '-a', sys.executable, '-B', f'tool/headless_{name}.py',
                    '--executable', str(executable), '--profile-root', f'{scratch}/{name[:3]}'],
                    # 没有会话总线时 GTK 会自己启动一个，桌面 portal 跟着留在后台并挂载文件系统。
                    env={'DBUS_SESSION_BUS_ADDRESS': 'unix:path=/nonexistent/bus'})

            with concurrent.futures.ThreadPoolExecutor(1) as pool:
                smokes = [pool.submit(smoke, name)
                          for name in ('smoke_test', 'service_smoke', 'auth_smoke', 'data_smoke',
                                      'account_smoke', 'library_smoke')]
                runner.command('界面情境', gui)
                for item in smokes:
                    item.result()
            if report.exists():
                scenarios = json.loads(report.read_text())
    else:
        runner.add('启动编译好的程序', 'failed', '没有编译出程序，Headless 与界面情境都没有跑')
    path = write_report(runner, scenarios, executable)
    failed = [result for result in runner.results if result['state'] == 'failed']
    print(f'\n{"有 %d 步失败" % len(failed) if failed else "全部通过"}。报告：{path}')
    return 1 if failed else 0


if __name__ == '__main__':
    sys.exit(main())
