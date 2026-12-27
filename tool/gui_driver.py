"""在 Linux 上启动打包好的 App，通过无障碍接口读画面文本、点按钮。

读到的是真正的发布档画出来的内容，不是测试环境里的替身，所以白屏、数据消失、
页面打不开都看得出来。需要 xvfb、dbus、openbox、xdotool、ImageMagick 和
python3-pyatspi；gui_test.py 会检查并代为启动 xvfb 与 dbus。
"""
import ctypes
import os
import pathlib
import re
import signal
import struct
import subprocess
import time

APP_ID = 'com.piaomobai.veneranetmatic'
# WindowPlacement 的缺省位置与大小。
WINDOW = ['10', '10', '900', '600']


class GuiError(AssertionError):
    pass


def request_close(window):
    """请窗口管理器关闭这个窗口，等于按任务栏上的“关闭”。"""
    x11 = ctypes.CDLL('libX11.so.6')
    x11.XOpenDisplay.restype = ctypes.c_void_p
    x11.XDefaultRootWindow.restype = x11.XInternAtom.restype = ctypes.c_ulong
    display = ctypes.c_void_p(x11.XOpenDisplay(None))
    # XClientMessageEvent：type、serial、send_event、display、window、message_type、format、data[5]
    event = struct.pack('@iLiPLLi5l24l', 33, 0, 1, display.value, window,
                        x11.XInternAtom(display, b'_NET_CLOSE_WINDOW', 0), 32, 0, 2, *[0] * 27)
    x11.XSendEvent(display, ctypes.c_ulong(x11.XDefaultRootWindow(display)), 0,
                   ctypes.c_long(0x180000), event)
    x11.XCloseDisplay(display)


class App:
    def __init__(self, executable, home, env=None):
        self.executable = str(executable)
        self.extra_env = env or {}
        self.process = None
        self.move_to(home)
        self.data.mkdir(parents=True, exist_ok=True)

    def move_to(self, home):
        self.home = pathlib.Path(home)
        self.data = self.home / 'data' / APP_ID
        self.cache = self.home / 'cache' / APP_ID

    def start(self):
        env = os.environ | dict(
            HOME=str(self.home),
            XDG_DATA_HOME=str(self.home / 'data'),
            XDG_CACHE_HOME=str(self.home / 'cache'),
            XDG_CONFIG_HOME=str(self.home / 'config'),
            LIBGL_ALWAYS_SOFTWARE='1',
            LANG='C.UTF-8',
            # 容器里通常没有系统总线；读电量等功能改连测试自己的总线。
            DBUS_SYSTEM_BUS_ADDRESS=os.environ.get('DBUS_SESSION_BUS_ADDRESS', ''),
        ) | self.extra_env
        with open(self.home / 'stdout.log', 'ab') as output:
            self.process = subprocess.Popen(
                [self.executable], env=env, cwd=self.home, stdout=output, stderr=output
            )
        self.started = time.monotonic()

    def ended(self):
        """App 自己结束时要写进报告的现场。

        GTK 与显示服务器断线时会以 1 结束，什么都不输出（KNOWN_BUGS 的 F2），所以另外记下显示服务器还在不在、
        当时有哪些程序在跑。
        """
        screen = subprocess.run(['xdotool', 'getdisplaygeometry'], capture_output=True).returncode == 0
        running = subprocess.run(['ps', '-eo', 'pid,ppid,etimes,args', '--sort', 'etimes'],
                                 capture_output=True, text=True).stdout
        (self.home / 'processes.txt').write_text(running)
        tail = (self.home / 'stdout.log').read_text(errors='replace').splitlines()[-15:]
        return GuiError(f'App 自己结束了，结束码 {self.process.returncode}；'
                        f'显示服务器{"还在" if screen else "不在了"}；最后的输出：\n' + '\n'.join(tail))

    # --- 读画面 -----------------------------------------------------------

    def nodes(self):
        """画面上所有 (角色, 文本, 节点)。"""
        import gi

        gi.require_version('Atspi', '2.0')
        from gi.repository import Atspi, GLib

        found = []

        def walk(node):
            role, name = node.get_role_name(), node.get_name() or ''
            if role == 'text' and not name and node.get_text_iface():
                # 可以选取的文本不在名称里，要从文本接口读。
                name = Atspi.Text.get_text(node, 0, -1) or ''
            found.append((role, name, node))
            for index in range(node.get_child_count()):
                child = node.get_child_at_index(index)
                if child is not None:
                    walk(child)

        desktop = Atspi.get_desktop(0)
        for index in range(desktop.get_child_count()):
            app = desktop.get_child_at_index(index)
            try:
                if app is not None and app.get_process_id() == self.process.pid:
                    walk(app)
            except (GLib.Error, RuntimeError):
                # 画面正在重建，节点在读的途中消失；下一轮再读。
                continue
        return found

    def texts(self):
        return [name for _, name, _ in self.nodes() if name.strip()]

    def find(self, *wanted):
        """找到第一个文本以 wanted 之一开头（逐行比对整行）的节点。"""
        nodes = self.nodes()
        for text in wanted:
            for _, name, node in nodes:
                if text in name.split('\n'):
                    return name, node
        return None

    def wait_for(self, *wanted, timeout=20):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            if self.process.poll() is not None:
                raise self.ended()
            found = self.find(*wanted)
            if found:
                return found
            time.sleep(0.25)
        raise GuiError(f'{timeout} 秒内画面上没有出现 {" / ".join(wanted)}；'
                       f'目前文本：{self.texts()[1:30]}')

    def wait_until(self, condition, what, timeout=10, detail=lambda: ''):
        deadline = time.monotonic() + timeout
        while not condition():
            if self.process.poll() is not None:
                raise self.ended()
            if time.monotonic() > deadline:
                raise GuiError(f'{timeout} 秒内没有等到{what}；{detail()}')
            time.sleep(0.25)

    def screenshot(self, path):
        subprocess.run(['import', '-window', 'root', str(path)], check=False)

    @staticmethod
    def pixels():
        return subprocess.run(['import', '-window', 'root', '-depth', '8', 'rgb:-'], capture_output=True).stdout

    def wait_for_change(self, before):
        """等到画面和 before 不同。无障碍文字会比画面早更新，机器忙时可以早一秒多，这时按座标会按到上一页。"""
        deadline = time.monotonic() + 3
        while self.pixels() == before and time.monotonic() < deadline:  # 按了不一定会变，例如组件在画面外
            time.sleep(0.1)

    def settle(self):
        """等到画面不再变动。换页动画期间按座标点击会没有反应或按到别的按钮，机器忙时动画更慢，只等固定时间不够。"""
        time.sleep(0.4)  # 动画可能还没开始
        last = None
        for _ in range(7):  # 一直在动的画面（例如转圈）不再等
            shot = self.pixels()
            if shot == last:
                return
            last = shot
            time.sleep(0.3)

    # --- 操作 -------------------------------------------------------------

    def tap(self, *wanted, timeout=10):
        """按下有文本的组件。用无障碍动作而不是座标：在 Linux 上查座标会让 App 卡住。"""
        from gi.repository import GLib

        deadline = time.monotonic() + timeout
        self.wait_for(*wanted, timeout=timeout)
        self.settle()  # 画面还在重排时，动作会送到已经换掉的组件，没有反应也不报错
        before = self.pixels()
        while True:
            _, node = self.wait_for(*wanted, timeout=timeout)
            try:
                if node.do_action(0):
                    break
            except GLib.Error:
                pass
            if time.monotonic() > deadline:
                raise GuiError(f'按不到 {" / ".join(wanted)}')
        self.wait_for_change(before)

    def long_press(self, text):
        self.wait_for(text)
        self.settle()
        _, node = self.wait_for(text)
        actions = [node.get_action_name(index) for index in range(node.get_n_actions())]
        node.do_action(actions.index('LongPress'))
        time.sleep(0.8)

    def window(self):
        """主窗口的编号。App 显示窗口后才把它移到定位，移完之前座标不能用。"""
        deadline = time.monotonic() + 20
        fields = {}
        while time.monotonic() < deadline:
            result = subprocess.run(
                ['xdotool', 'search', '--onlyvisible', '--pid', str(self.process.pid),
                 '--name', 'Venera Netmatic', 'getwindowgeometry', '--shell'],
                capture_output=True, text=True)
            fields = dict(line.split('=') for line in result.stdout.splitlines() if '=' in line)
            if [fields.get(key) for key in ('X', 'Y', 'WIDTH', 'HEIGHT')] == WINDOW:
                return fields['WINDOW']
            time.sleep(0.1)
        raise GuiError(f'主窗口没有移到缺省位置：{fields}')

    def dialogs(self):
        """系统的文件窗口。按标题找，因为提示文字和菜单也是窗口。"""
        return subprocess.run(
            ['xdotool', 'search', '--onlyvisible', '--all', '--pid', str(self.process.pid),
             '--name', '^(Open File|Save File|Choose Directory)$'], capture_output=True, text=True).stdout.split()

    def click_at(self, x, y, button='1'):
        """按窗口内的座标，先等画面停下来。"""
        self.settle()
        window = self.window()  # 窗口不在前台时，第一下点击只会切到前台
        subprocess.run(['xdotool', 'windowactivate', '--sync', window,
                        'mousemove', '--window', window, str(x), str(y)], check=True, timeout=10)
        time.sleep(0.3)
        before = self.pixels()
        subprocess.run(['xdotool', 'click', button], check=True, timeout=10)
        self.wait_for_change(before)

    def right_click(self, x, y):
        self.click_at(x, y, '3')

    def click_screen(self, x, y):
        """按整个屏幕的座标，给系统的文件窗口用，先等画面停下来。"""
        self.settle()
        subprocess.run(['xdotool', 'mousemove', str(x), str(y), 'sleep', '0.3', 'click', '1'], check=True, timeout=10)
        time.sleep(0.4)

    def key(self, name):
        window = self.window()
        subprocess.run(['xdotool', 'windowactivate', '--sync', window,
                        'key', name], check=True, timeout=10)
        time.sleep(0.6)

    def type(self, text):
        subprocess.run(['xdotool', 'windowactivate', '--sync', self.window(), 'type', text], check=True, timeout=20)
        time.sleep(0.4)

    # --- 结束 -------------------------------------------------------------

    def close(self, timeout=20):
        """像用户一样关窗口，会走保存进度的流程。

        直接向窗口送出关闭请求；模拟 Alt+F4 按键偶尔会送不到 App。
        """
        request_close(int(self.window()))
        try:
            self.process.wait(timeout)
        except subprocess.TimeoutExpired:
            raise GuiError(f'关闭窗口后 {timeout} 秒 App 还没结束；{self._why_open()}') from None

    def _why_open(self):
        """分辨是请求没送到、App 还在画面上等什么，还是结束到一半卡住。"""
        threads = []
        for task in pathlib.Path(f'/proc/{self.process.pid}/task').iterdir():
            try:
                state = (task / 'stat').read_text().rsplit(')', 1)[1].split()[0]
                threads.append(f"{(task / 'comm').read_text().strip()}:{state}")
            except OSError:
                pass  # 线程刚好结束
        found = subprocess.run(['xdotool', 'search', '--onlyvisible', '--pid', str(self.process.pid)],
                               capture_output=True, text=True).stdout.split()
        again = '没有窗口了'
        if found:
            request_close(int(found[-1]))
            try:
                self.process.wait(8)
                again = '窗口还在，再关一次就结束了'
            except subprocess.TimeoutExpired:
                again = '窗口还在，再关一次也没有结束'
        return f'{again}；线程 {threads}'

    def kill(self):
        if self.process and self.process.poll() is None:
            self.process.send_signal(signal.SIGKILL)
            self.process.wait()

    def errors(self):
        """logs.txt 里没有人处理的例外。"""
        log = self.data / 'logs.txt'
        if not log.exists():
            return []
        # 每条纪录以“级别 标题 时间”开头；堆栈后面的空行数目不固定，不能按空行切。
        entries = re.split(r'^(?=(?:info|warning|error) .* \d{4}-\d\d-\d\d \d\d:)', log.read_text(errors='replace'),
                           flags=re.MULTILINE)
        return [entry for entry in entries if entry.startswith('error Unhandled Exception')]
