#!/usr/bin/env python3
"""随机操作 App：乱点、打字、翻页、强制重开，找固定情境想不到的问题。

    python3 tool/gui_random_test.py --executable <bundle>/venera_netmatic --keep /tmp/random

每组操作约 3 分钟，用编号当随机种子；画面快慢不同，同一编号每次走的路不会完全一样。
要跑别的编号就设 FIRST 与 COUNT，例如 FIRST=100 COUNT=8。失败时最后的操作写在说明里。
这不是每次必跑的项目；大改界面后，或想找新问题时再跑。选项与 gui_test.py 相同。
"""
import os
import random
import re
import sqlite3
import subprocess
import sys
import time

import gui_test
from gui_test import HOME, NAV, NAV_X, STORAGE_WARNING, check
from gui_world import World

SECONDS = 170
WORDS = ['abc', 'empty', 'error', '測試', 'a\' "b%_', '-1', '0', '99999999', '', 'http://x', '../x', 'c5']
KEYS = ['Left', 'Right', 'Up', 'Down', 'space', 'F11', 'F12', 'Tab', 'Return', 'ctrl+f', 'Page_Down']


def xdotool(*arguments):
    try:
        return subprocess.run(['xdotool', *map(str, arguments)], capture_output=True, text=True, timeout=6).stdout.split()
    except subprocess.TimeoutExpired:
        return []


def tappable(node):
    try:
        return node.get_n_actions() > 0
    except Exception:  # noqa: BLE001 画面刚换掉，节点已经不在
        return False


def signature(error):
    """同一个例外只报一次：第一行加上 App 自己的前三层堆栈。"""
    lines = [line for line in error.split('\n')[1:] if line.strip()]
    frames = [re.sub(r'^#\d+\s+', '', line) for line in lines if 'package:venera_netmatic/' in line]
    return ' | '.join([lines[0][:160] if lines else '', *frames[:3]])


class Monkey:
    def __init__(self, app, seed):
        self.app, self.random, self.actions, self.problems = app, random.Random(seed), [], {}

    def start(self):
        self.app.start()
        self.app.wait_for(*HOME, STORAGE_WARNING, timeout=30)

    def note(self, problem):
        self.problems.setdefault(problem, self.actions[-12:])

    def collect_errors(self):
        for error in self.app.errors():
            # 菜单关闭动画期间再按同一项，只有无障碍接口做得到；鼠标和触摸会被挡下。
            if 'PopupMenuItemState.handleTap' not in error:
                self.note(signature(error))

    def step(self):
        app, pick = self.app, self.random
        if app.process.poll() is not None:
            if app.process.returncode:
                self.note(f'App 自己结束了，结束码 {app.process.returncode}')
            return self.start()
        windows = xdotool('search', '--onlyvisible', '--pid', app.process.pid)
        if not windows:  # 按到最小化
            hidden = xdotool('search', '--pid', app.process.pid, '--name', 'Venera Netmatic')
            return hidden and xdotool('windowmap', hidden[-1], 'windowactivate', hidden[-1])
        if len(windows) > 1:  # 系统的文件窗口
            return xdotool('windowactivate', windows[-1], 'key', 'Escape')
        window, chance = windows[0], pick.random()
        x, y = pick.randint(80, 880), pick.randint(30, 590)
        nodes = app.nodes()
        if chance < 0.62:
            buttons = [entry for entry in nodes if tappable(entry[2])]
            named = [entry for entry in buttons if entry[1].strip()]
            if buttons:
                _, name, node = pick.choice(named if named and pick.random() < 0.85 else buttons)
                self.actions.append(f'按 {name[:40]!r}')
                node.do_action(0)
        elif chance < 0.70:
            self.actions.append('Escape')
            xdotool('windowactivate', window, 'key', 'Escape')
        elif chance < 0.80:
            button = pick.choice([1, 1, 3, 4, 5, 5])
            self.actions.append(f'鼠标键 {button} 在 {x},{y}')
            xdotool('mousemove', '--window', window, x, y, 'click', '--repeat', 6 if button > 3 else 1, button)
        elif chance < 0.83:
            self.actions.append(f'长按 {x},{y}')
            xdotool('mousemove', '--window', window, x, y, 'mousedown', 1, 'sleep', 0.8, 'mouseup', 1)
        elif chance < 0.90:
            word, fields = pick.choice(WORDS), [node for role, _, node in nodes if role in ('text', 'entry')]
            self.actions.append(f'打字 {word!r}')
            if fields:
                pick.choice(fields).do_action(0)
                time.sleep(0.2)
            xdotool('windowactivate', window, 'type', word)
            xdotool('key', 'Return')
        elif chance < 0.955:
            key = pick.choice(KEYS)
            self.actions.append(f'按键 {key}')
            xdotool('windowactivate', window, 'key', key)
        elif chance < 0.985:
            page = pick.choice(list(NAV))
            self.actions.append(f'侧栏 {page}')
            xdotool('mousemove', '--window', window, NAV_X, NAV[page], 'click', 1)
        else:
            self.actions.append('强制重开')
            app.kill()
            self.start()

    def run(self):
        self.start()
        deadline = time.monotonic() + SECONDS
        while time.monotonic() < deadline:
            try:
                self.step()
            except gui_test.GuiError as error:
                self.note(str(error)[:300])
                break
            except Exception:  # noqa: BLE001 操作途中画面换掉了
                pass
            time.sleep(self.random.choice([0.05, 0.2, 0.5, 0.9]))
            self.collect_errors()
        self.app.kill()
        for path in self.app.data.glob('*.db'):
            state = sqlite3.connect(path).execute('PRAGMA quick_check').fetchone()[0]
            if state != 'ok':
                self.note(f'{path.name} 损坏：{state}')
        self.start()
        self.collect_errors()
        self.app.kill()
        check(not self.problems, '\n'.join(f'{problem}\n  之前的操作：{actions}'
                                           for problem, actions in self.problems.items()))


def scenario(seed):
    def run(app, _):
        gui_test.unpack(app)
        World().install(app, auto_sync=seed % 2 == 1)
        Monkey(app, seed).run()
        (app.data / 'logs.txt').unlink(missing_ok=True)  # 例外已在上面报告
    return run


gui_test.SCENARIOS.clear()
first = int(os.environ.get('FIRST', '0'))
for number in range(first, first + int(os.environ.get('COUNT', '6'))):
    gui_test.SCENARIOS[f'随机操作 {number}'] = scenario(number)

if __name__ == '__main__':
    code = gui_test.main()
    sys.stdout.flush()
    os._exit(code or 0)
