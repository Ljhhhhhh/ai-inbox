"""三端互通的实验环境：隔离服务端、自己建的安卓模拟器和代理调用。

只在本机回环上跑，虚构内容，零外网、零真实模型。安卓模拟器和它的目录都建在临时目录里，用完删掉；
不碰已有的 AVD 和别人开着的模拟器，adb 一律用 -s 指定自己那台。
"""
from contextlib import contextmanager
from datetime import datetime, timezone
import base64
import hashlib
import json
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
import uuid

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "integration"))
import isolated_service  # noqa: E402

PACKAGE = "app.fubiao.mobile"
# 安卓开发环境装在主工作区里，各工作区共用。
MAIN = Path(subprocess.check_output(["git", "-C", str(ROOT), "rev-parse", "--path-format=absolute",
                                     "--git-common-dir"], text=True).strip()).parent
TOOLING = Path(os.environ.get("FUBIAO_ANDROID_TOOLING", MAIN / "android/.tooling"))
SDK = TOOLING / "sdk"


def free_port(start=5580):
    """模拟器要一对相邻的空端口。"""
    for port in range(start, 5680, 2):
        try:
            with socket.socket() as a, socket.socket() as b:
                a.bind(("127.0.0.1", port))
                b.bind(("127.0.0.1", port + 1))
            return port
        except OSError:
            continue
    raise SystemExit("找不到空的模拟器端口")


class Server:
    """隔离服务端加一个"电脑"身份，用来灌样例和从服务端一侧核对。"""

    def __init__(self, service):
        self.service = service
        self.url = service.url
        self.token = self.call("POST", "/pairing/claim", dict(
            code=self.pair_code(), device_id=str(uuid.uuid4()), device_name="灌样例的电脑", platform="macos",
            timezone="Asia/Shanghai"))["token"]

    def pair_code(self):
        return self.service.cmd(isolated_service.CLI, "pair-code").splitlines()[0]

    def call(self, method, path, fields=None, data=None, headers=None):
        headers = dict(headers or {})
        if getattr(self, "token", None):
            headers["Authorization"] = "Bearer " + self.token
        if fields is not None:
            data = json.dumps(fields).encode()
            headers["Content-Type"] = "application/json"
        if method != "GET":
            headers["Idempotency-Key"] = str(uuid.uuid4())
        request = urllib.request.Request(self.url + "/v1" + path, data, headers, method=method)
        with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request, timeout=10) as response:
            body = response.read()
        return json.loads(body) if body else {}

    def add(self, text="", files=(), **fields):
        """从服务端收一条，附件一并传上去。返回记录编号。"""
        item = str(uuid.uuid4())
        entries = [dict(id=str(uuid.uuid4()), kind=kind, filename=name, mime_type=mime, byte_size=len(data),
                        sha256=hashlib.sha256(data).hexdigest()) for kind, name, mime, data in files]
        self.call("POST", "/items", dict(id=item, text=text, attachments=entries, timezone="Asia/Shanghai",
                                         processing_policy="storage_only_v1",
                                         captured_at=datetime.now(timezone.utc).isoformat(), **fields))
        for entry, (_, _, _, data) in zip(entries, files):
            self.call("PATCH", f"/attachments/{entry['id']}/content", data=data,
                      headers={"Content-Type": "application/octet-stream", "Upload-Offset": "0"})
        return item

    def items(self):
        return self.call("GET", "/items?limit=100")


@contextmanager
def server():
    with isolated_service.isolated(0, 0) as service:
        yield Server(service)


class Android:
    def __init__(self, work, port, log_path):
        self.work, self.port = work, port
        self.log_path = log_path
        self.serial = f"emulator-{port}"
        self.process = None

    def adb(self, *args, check=True, timeout=120, **options):
        result = subprocess.run([str(SDK / "platform-tools/adb"), "-s", self.serial, *args], capture_output=True,
                                timeout=timeout, **options)
        if check and result.returncode:
            output = (result.stdout + result.stderr).decode(errors="replace").strip()
            raise RuntimeError(f"adb {args[0]} 退出码 {result.returncode}：{output[-300:]}")
        return result.stdout

    def shell(self, command, **options):
        return self.adb("shell", command, **options).decode(errors="replace").strip()

    def boot(self):
        avd = self.work / "avd"
        (avd / "fubiao-interop.avd").mkdir(parents=True)
        (avd / "fubiao-interop.ini").write_text(
            f"avd.ini.encoding=UTF-8\npath={avd / 'fubiao-interop.avd'}\ntarget=android-35\n")
        (avd / "fubiao-interop.avd/config.ini").write_text(
            "AvdId=fubiao-interop\nabi.type=arm64-v8a\nhw.cpu.arch=arm64\nhw.cpu.ncore=4\nhw.gpu.enabled=yes\n"
            "hw.keyboard=yes\nhw.lcd.density=560\nhw.lcd.width=1216\nhw.lcd.height=2640\nhw.ramSize=3072\n"
            "image.sysdir.1=system-images/android-35/default/arm64-v8a/\ntag.id=default\ntag.display=Default\n"
            "disk.dataPartition.size=4294967296\n")
        env = dict(os.environ, ANDROID_SDK_ROOT=str(SDK), ANDROID_AVD_HOME=str(avd),
                   ANDROID_USER_HOME=str(self.work / "user"), ANDROID_EMULATOR_HOME=str(self.work / "user"))
        with self.log_path.open("w") as log:
            self.process = subprocess.Popen(
                [str(SDK / "emulator/emulator"), "-avd", "fubiao-interop", "-port", str(self.port), "-no-window",
                 "-no-audio", "-no-boot-anim", "-no-snapshot", "-gpu", "host", "-timezone", "Asia/Shanghai",
                 "-change-locale", "zh-CN"], env=env, stdout=log, stderr=subprocess.STDOUT)
        for _ in range(150):
            if self.process.poll() is not None:
                raise RuntimeError(f"模拟器退出了，见 {self.log_path}")
            if self.shell("getprop sys.boot_completed", check=False, timeout=10) == "1":
                self.settle()
                size = self.shell("wm size").splitlines()[-1]
                density = self.shell("wm density").splitlines()[-1]
                if not (size.endswith(": 1216x2640") and density.endswith(": 560")):
                    raise RuntimeError(f"安卓模拟器参数与验收规格不符：{size}, {density}")
                self.shell("cmd connectivity airplane-mode enable")
                self.shell("svc wifi disable")
                if (self.shell("settings get global airplane_mode_on"),
                    self.shell("settings get global wifi_on")) != ("1", "0"):
                    raise RuntimeError("安卓模拟器未进入飞行模式或 Wi-Fi 未关闭")
                print(f"安卓隔离模拟器 {self.serial}，{size}，{density}，飞行模式，Wi-Fi 关闭", flush=True)
                return
            time.sleep(2)
        raise RuntimeError("安卓模拟器五分钟没开起来")

    def settle(self):
        """换语言会重启框架，机器忙时要等很久：语言已生效、窗口和设置服务连续三次答得上来才算好。"""
        ready = 0
        for _ in range(60):
            time.sleep(2)
            answers = (self.shell("getprop persist.sys.locale", check=False, timeout=30) == "zh-CN"
                       and self.shell("getprop sys.boot_completed", check=False, timeout=30) == "1"
                       and "Physical size" in self.shell("wm size", check=False, timeout=30)
                       and self.shell("settings get global airplane_mode_on", check=False, timeout=30) in ("0", "1"))
            ready = ready + 1 if answers else 0
            if ready == 3:
                return
        raise RuntimeError("安卓模拟器换语言后两分钟没恢复")

    def stop(self):
        if self.process and self.process.poll() is None:
            self.process.terminate()
            try:
                self.process.wait(timeout=60)
            except subprocess.TimeoutExpired:
                self.process.kill()
                self.process.wait()

    def install(self, apks):
        for apk in apks:
            self.adb("install", "-r", "-t", str(apk), timeout=300)
        for permission in ("POST_NOTIFICATIONS", "RECORD_AUDIO"):
            self.shell(f"pm grant {PACKAGE} android.permission.{permission}", check=False)

    def reverse(self, port):
        """设备里的 127.0.0.1:port 就是本机的同一个端口。"""
        self.adb("reverse", f"tcp:{port}", f"tcp:{port}")

    def agent(self, op, **fields):
        """在应用进程里做一步，返回它看到的全部记录。"""
        request = base64.b64encode(json.dumps(dict(op=op, **fields)).encode()).decode()
        self.shell(f"run-as {PACKAGE} rm -f files/interop.json", check=False)
        output = self.shell(f"am instrument -w -e class {PACKAGE}.InteropAgent -e req {request} "
                            f"{PACKAGE}.test/androidx.test.runner.AndroidJUnitRunner", timeout=300)
        report = self.shell(f"run-as {PACKAGE} cat files/interop.json", check=False)
        if not report.startswith("{"):
            raise RuntimeError(f"安卓代理没有结果：{output[-400:]}")
        result = json.loads(report)
        if "error" in result:
            raise RuntimeError(f"安卓代理 {op}：{result['error']}")
        return result


def build_android(work, log_path):
    """把当前工作树的安卓源码（含未提交的改动）复制到临时目录构建，工作区里不落任何产物。

    签名用本机现有的配置。返回应用和代理两个包。"""
    config = Path.home() / ".config/shiye"
    if not all((config / name).is_file() for name in ("android-signing.properties", "android-release.jks")):
        raise RuntimeError("没有已登记的安卓签名配置，不能构建验收包")
    source = work / "src"
    source.mkdir()
    git = ["git", "-C", str(ROOT)]
    revision = subprocess.check_output(git + ["rev-parse", "HEAD"], text=True).strip()
    dirty = subprocess.check_output(git + ["status", "--porcelain", "--", "android", "contracts"], text=True).strip()
    print(f"安卓离线构建来自当前工作树 {revision[:12]}" + ("，含未提交改动" if dirty else ""), flush=True)
    # 只复制仓库认得的文件（已跟踪的和没被忽略的新文件），旧的构建产物不带进去。
    listed = subprocess.check_output(git + ["ls-files", "-z", "-co", "--exclude-standard", "--", "android", "contracts"])
    for name in filter(None, listed.decode().split("\0")):
        if (ROOT / name).is_file():  # 删了还没提交的文件不复制
            (source / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / name, source / name)
    tests = source / "android/app/src/androidTest"
    shutil.rmtree(tests, ignore_errors=True)  # 只编代理；现有插桩用例另有归属
    (tests / "java/app/fubiao/mobile").mkdir(parents=True)
    shutil.copy(Path(__file__).parent / "android/InteropAgent.kt", tests / "java/app/fubiao/mobile")
    # 离线缓存复制一份来用，不在主工作区里写东西。-c 在 APFS 上几乎不占空间。
    subprocess.run(["cp", "-Rc", str(TOOLING / "gradle-home"), str(work / "gradle-home")], check=True)
    shutil.rmtree(work / "gradle-home/daemon", ignore_errors=True)
    java = subprocess.check_output(["/usr/libexec/java_home", "-v", "17"], text=True).strip()
    env = dict(os.environ, ANDROID_HOME=str(SDK), ANDROID_USER_HOME=str(work / "user"), JAVA_HOME=java,
               GRADLE_USER_HOME=str(work / "gradle-home"))
    with log_path.open("w") as log:
        code = subprocess.run([str(TOOLING / "gradle-8.11.1/bin/gradle"), "--offline", "--no-daemon", "-q",
                               ":app:assembleDebug", ":app:assembleDebugAndroidTest"], cwd=source / "android",
                              env=env, stdout=log, stderr=subprocess.STDOUT).returncode
    if code:
        raise RuntimeError(f"安卓构建失败，见 {log_path}")
    outputs = source / "android/app/build/outputs/apk"
    apks = [outputs / "debug/app-debug.apk", outputs / "androidTest/debug/app-debug-androidTest.apk"]
    expected = next(line.split("=", 1)[1].strip().lower() for line in
                    (source / "android/version.properties").read_text().splitlines()
                    if line.startswith("EXPECTED_CERT_SHA256="))
    apksigner = SDK / "build-tools/35.0.0/apksigner"
    for apk in apks:
        verified = subprocess.check_output([str(apksigner), "verify", "--print-certs", str(apk)], text=True, env=env)
        digests = [line.split(": ", 1)[1].strip().lower() for line in verified.splitlines()
                   if "certificate SHA-256 digest:" in line]
        if digests != [expected]:
            raise RuntimeError(f"{apk.name} 的签名指纹与 version.properties 锁定的不一致")
    return apks


@contextmanager
def android(evidence):
    with tempfile.TemporaryDirectory(prefix="fubiao-interop-android.", dir="/tmp") as directory:
        work = Path(directory)
        apks = build_android(work, evidence / "android-build.log")
        phone = Android(work, free_port(), evidence / "android-emulator.log")
        try:
            phone.boot()
            phone.install(apks)
            yield phone
        finally:
            phone.stop()


class Link:
    """客户端和服务端之间的一段本机转发，用来断网和丢回执。"""

    def __init__(self, url):
        self.target = ("127.0.0.1", int(url.rsplit(":", 1)[1]))
        self.listener = socket.create_server(("127.0.0.1", 0))
        self.port = self.listener.getsockname()[1]
        self.url = f"http://127.0.0.1:{self.port}"
        self.down, self.drop, self.dropped = False, None, 0
        self.watched, self.watched_count = None, 0
        self.open = set()
        threading.Thread(target=self._accept, daemon=True).start()

    def offline(self):
        self.down = True
        for end in list(self.open):
            self._close(end)

    def online(self):
        self.down = False

    def watch(self, request):
        """从现在起数一数有几个以 request 开头的请求经过。"""
        self.watched, self.watched_count = request.encode(), 0

    def drop_reply(self, request):
        """下一个以 request 开头的请求照样送到服务端，回执丢掉。"""
        self.watch(request)
        self.drop = self.watched

    def close(self):
        self.listener.close()
        self.offline()

    def _close(self, end):
        self.open.discard(end)
        try:
            end.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass
        end.close()

    def _accept(self):
        while True:
            try:
                client = self.listener.accept()[0]
            except OSError:
                return
            if self.down:
                client.close()
                continue
            try:
                server = socket.create_connection(self.target, timeout=10)
            except OSError:
                client.close()
                continue
            server.settimeout(None)
            self.open |= {client, server}
            lose = threading.Event()
            for source, sink, upward in ((client, server, True), (server, client, False)):
                threading.Thread(target=self._pump, args=(source, sink, upward, lose), daemon=True).start()

    def _pump(self, source, sink, upward, lose):
        try:
            while data := source.recv(65536):
                if upward and self.watched and data.startswith(self.watched):
                    self.watched_count += 1
                if upward and self.drop and data.startswith(self.drop):
                    self.drop = None
                    lose.set()
                elif not upward and lose.is_set():
                    self.dropped += 1
                    # URLSession may retry a disconnected request on a new connection.
                    # Leave the link down until the test has inspected the client's pending queue.
                    self.offline()
                    break
                sink.sendall(data)
        except OSError:
            pass
        self._close(source)
        self._close(sink)


class Mailbox:
    """给长时间跑着的 iPhone、Mac 代理递指令：写 n.json，等 n.out。"""

    def __init__(self, name, folder, process):
        self.name, self.folder, self.process, self.step = name, folder, process, 0

    def agent(self, op, **fields):
        self.step += 1
        pending = self.folder / f"{self.step}.tmp"
        pending.write_text(json.dumps(dict(op=op, **fields)))
        pending.rename(self.folder / f"{self.step}.json")
        answer = self.folder / f"{self.step}.out"
        deadline = time.monotonic() + 600  # 第一条指令要等测试进程起来
        while not answer.exists():
            if self.process.poll() is not None or time.monotonic() > deadline:
                raise RuntimeError(f"{self.name} 代理没有回应 {op}")
            time.sleep(0.1)
        result = json.loads(answer.read_text())
        if "error" in result:
            raise RuntimeError(f"{self.name} 代理 {result['error']}")
        return result


@contextmanager
def mac(evidence):
    """把 macos/ 复制到临时目录里只带代理编译，客户端代码原样。"""
    with tempfile.TemporaryDirectory(prefix="fubiao-interop-mac.") as directory:
        work = Path(directory)
        source = work / "macos"
        shutil.copytree(ROOT / "macos", source, ignore=shutil.ignore_patterns(".build", "Tests"))
        tests = source / "Tests/ShiyeTests"
        tests.mkdir(parents=True)
        shutil.copy(Path(__file__).parent / "mac/InteropAgentTests.swift", tests)
        folder = work / "mac-mail"
        folder.mkdir()
        options = ["--package-path", str(source), "--scratch-path", str(work / "mac-build")]
        log_path = evidence / "mac.log"
        with open(log_path, "w") as log:
            if subprocess.run(["swift", "build", "--build-tests", *options], stdout=log,
                              stderr=subprocess.STDOUT).returncode:
                raise RuntimeError(f"Mac 代理编译失败，见 {log_path}")
            process = subprocess.Popen(["swift", "test", *options, "--skip-build", "--filter", "InteropAgentTests"],
                                       env=dict(os.environ, FUBIAO_AGENT_DIR=str(folder)), stdout=log,
                                       stderr=subprocess.STDOUT)
        mailbox = Mailbox("Mac", folder, process)
        finished = False
        try:
            yield mailbox
            finished = True
        finally:
            if process.poll() is None:
                try:
                    mailbox.agent("quit")
                    process.wait(timeout=60)
                except (RuntimeError, subprocess.TimeoutExpired):
                    process.kill()
                    process.wait()
            if finished and process.returncode:
                raise RuntimeError(f"Mac 互通测试没有正常结束，见 {log_path}")
