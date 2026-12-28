#!/usr/bin/env python3
"""在一次性模拟器和一次性服务端上验收 iOS 版，结束后全部销毁。

只编译一次，机器空闲时五台模拟器同时跑，忙或内存紧时两到三台。模拟器从预热过、没装过应用的 fubiao-acceptance-base 克隆，
省去首次启动的系统初始化。编译缓存留在临时目录，下次增量编译。

默认用最新的 iOS 运行时；FUBIAO_IOS=26.0 指定旧版本。

用法（仓库根目录）：
  python3 ios/acceptance.py            # 全部
  python3 ios/acceptance.py unit       # 单测、主路径和其他界面测试
  python3 ios/acceptance.py tour       # 日间与夜间逐页截图
  python3 ios/acceptance.py loop       # 配对回路
  python3 ios/acceptance.py login      # 邮箱登录、退出、注销和账号页截图
  python3 ios/acceptance.py access     # SE3 和 16 Pro 逐页无障碍审计，最大字号日夜截图
  python3 ios/acceptance.py share      # 系统分享面板和通知动作，要等通知到点，约十分钟
  python3 ios/acceptance.py account    # 账号空间：真杀进程、钥匙串、通知和交接归属
  python3 ios/acceptance.py upgrade    # 旧提交的包覆盖安装到当前包，再装回旧包；要有本地开发历史
  python3 ios/acceptance.py nospace    # 注入写失败模拟空间不足：收下、录音封存、分享导入、移入账号
  python3 ios/acceptance.py interop    # 安卓、Mac 客户端代码和 iPhone 三端互通；要有安卓开发环境，不在默认整套里
  python3 ios/acceptance.py store      # 虚构资料出 6.3 和 6.9 英寸两套商店截图，不在默认整套里

服务端是临时 PostgreSQL 加当前代码的 API 与 worker，模型和转写由本机替身代替。
loop 里的「安卓」「Mac」用 API 登记测试身份。interop 则启动安卓模拟器，并在测试进程里运行 Mac 客户端代码。
分享用的网页和照片是现场合成的，网页只开在本机回环上。
邮箱登录用同样的临时服务端开多用户模式，验证码发到本机的假邮件服务，不发真实邮件。
"""
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack, contextmanager
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import fcntl
import hashlib
import json
import os
import plistlib
import re
import select
import socket
import socketserver
import struct
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
import uuid
import zlib

ROOT = Path(__file__).resolve().parent.parent
DEVICE_TYPE = "com.apple.CoreSimulator.SimDeviceType.iPhone-16-Pro"
APP_ID = "app.fubiao.ios.acceptance"
BUILD = Path(tempfile.gettempdir()) / "fubiao-acceptance-build"
PAGE = ('<!doctype html><html lang="zh"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width">'
        '<title>合成测试页：夜班能不能这样排</title></head><body><h1>合成测试页</h1>'
        '<p>这是一段本地合成的正文，只用于分享面板验收。</p></body></html>')


def simctl(*args):
    return subprocess.run(["xcrun", "simctl", *args], check=True, capture_output=True, text=True).stdout.strip()


def boot(device):
    """开机并等它能用。模拟器偶尔会一直停在开机途中，卡住就重启；不设上限会把后面排队的几轮全堵住。"""
    for _ in range(3):
        try:
            subprocess.run(["xcrun", "simctl", "bootstatus", device, "-b"], check=True, capture_output=True, timeout=300)
            return
        except subprocess.TimeoutExpired:
            print(f"模拟器 {device} 五分钟没开起来，重启它", flush=True)
            subprocess.run(["xcrun", "simctl", "shutdown", device], capture_output=True, timeout=120)
    raise RuntimeError(f"模拟器 {device} 三次都没开起来")


def newest_runtime():
    """默认用最新的；设了 FUBIAO_IOS（如 26.0）就用那一版。"""
    wanted = os.environ.get("FUBIAO_IOS")
    runtimes = [r for r in json.loads(simctl("list", "runtimes", "--json"))["runtimes"]
                if r["isAvailable"] and r["platform"] == "iOS" and wanted in (None, r["version"])]
    if not runtimes:
        sys.exit(f"没有可用的 iOS {wanted or ''} 模拟器运行时")
    return max(runtimes, key=lambda r: [int(n) for n in r["version"].split(".")])["identifier"]


def migrated(device, tries):
    """等通知仓库迁移完：日志里的次数隔五秒不再变。回看已有日志，因为 iOS 26 在开机途中就迁完了。

    iOS 27 逐个仓库报 notification repository，26 只报一句 Migration complete.。"""
    major = int(newest_runtime().rsplit("iOS-", 1)[1].split("-")[0])
    sign, seen = "notification repository" if major >= 27 else "Migration complete.", 0
    for _ in range(tries):
        found = subprocess.run(["xcrun", "simctl", "spawn", device, "log", "show", "--style", "compact", "--last", "30m",
                                "--predicate", 'process == "SpringBoard" AND category == "Migration"'],
                               capture_output=True, text=True).stdout.count(sign)
        if found and found == seen:
            return True
        seen = found
        time.sleep(5)
    return False


def base_device():
    """首次使用时建一台并等系统初始化结束，之后只克隆，不在上面装应用。

    系统通知服务在首次开机几十秒后才迁移并重建通知仓库。迁移前拿到的通知授权会对不上，
    登记提醒报 UNErrorDomain 2003，所以要等迁移做完再关机。"""
    runtime = newest_runtime()
    for device in json.loads(simctl("list", "devices", "--json"))["devices"].get(runtime, []):
        if device["name"] == "fubiao-acceptance-base" and device["state"] == "Shutdown":
            return device["udid"]
    device = simctl("create", "fubiao-acceptance-base", DEVICE_TYPE, runtime)
    print("第一次使用，预热模拟器约两分钟", flush=True)
    boot(device)
    ready = migrated(device, 36)
    simctl("shutdown", device)
    if not ready:
        simctl("delete", device)
        sys.exit("模拟器的通知迁移没有在三分钟内完成，请稍后重试")
    return device


def build(work):
    """只编译一次，返回 xctestrun。"""
    products = BUILD / "Build/Products"
    for stale in products.glob("*.xctestrun"):
        stale.unlink()
    with open(work / "build.log", "w") as log:
        code = subprocess.run(["xcodebuild", "-project", str(ROOT / "ios/Fubiao.xcodeproj"), "-scheme", "Fubiao-Acceptance",
                               "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", str(BUILD),
                               "ONLY_ACTIVE_ARCH=YES", "ARCHS=" + os.uname().machine, "build-for-testing"],
                              stdout=log, stderr=subprocess.STDOUT).returncode
    if code:
        sys.exit(f"编译失败，见 {work / 'build.log'}")
    return next(products.glob("*.xctestrun"))


def run_tests(work, target, name, *selection, env=None):
    device, bundle = target
    command = ["xcodebuild", "test-without-building", "-xctestrun", str(bundle),
               "-destination", f"platform=iOS Simulator,id={device}",
               "-resultBundlePath", str(work / f"{name}.xcresult"), "-parallel-testing-enabled", "NO", *selection]
    return subprocess.Popen(command, stdout=open(work / f"{name}.log", "w"), stderr=subprocess.STDOUT,
                            env={**os.environ, **{"TEST_RUNNER_" + key: value for key, value in (env or {}).items()}})


def summary(work, name):
    data = json.loads(subprocess.run(["xcrun", "xcresulttool", "get", "test-results", "summary", "--path",
                                      str(work / f"{name}.xcresult")], check=True, capture_output=True, text=True).stdout)
    return {key: data[key] for key in ("result", "passedTests", "failedTests", "skippedTests")}


HOME = "FubiaoUITests/FubiaoHomeUITests"
SHARE = ["FubiaoUITests/ShareSheetUITests", "FubiaoUITests/ReminderNotificationUITests"]
TOURS = [HOME + "/testVisualTour" + part for part in ("Day", "Night")]
LOOP = "FubiaoUITests/IsolatedLoopUITests"
ACCOUNT = "FubiaoUITests/AccountUITests"
ACCESS = "FubiaoUITests/AccessibilityUITests"
ACCESS_ACCOUNT = ACCOUNT + "/testAccessibilityTour"
ACCESS_EMPTY = [ACCESS + "/" + test for test in (
    "testEmptyHomeAndComposer", "testVoicePermissionPanel", "testVoiceRecordingPanel", "testConnection",
)]
DISK_FULL = ("FubiaoTests/DiskFullTests", "FubiaoUITests/DiskFullUITests")


def check(work, target, name, title, *selection, env=None):
    process = run_tests(work, target, name, *selection, env=env)
    process.wait()
    result = summary(work, name)
    print(title, result, flush=True)
    # 给了环境的部分不许跳过：跳过说明环境没备齐。
    return process.returncode == 0 and not (env and result["skippedTests"])


def unit(work, target):
    return check(work, target, "unit", "单测：", "-only-testing:FubiaoTests", "-skip-testing:" + DISK_FULL[0],
                 "-skip-testing:FubiaoTests/InteropAgentTests")


def ui(work, target):
    return check(work, target, "ui", "其他界面测试：", "-only-testing:FubiaoUITests",
                 *("-skip-testing:" + test for test in
                   (LOOP, HOME, ACCOUNT, ACCESS, DISK_FULL[1], "FubiaoUITests/ReleasePerfUITests",
                    "FubiaoUITests/StoreScreenshotUITests", *SHARE)))


def home(work, target):
    return check(work, target, "home", "首页主路径：", "-only-testing:" + HOME, *("-skip-testing:" + test for test in TOURS))


def tour_day(work, target):
    return check(work, target, "tour-day", "日间巡览：", "-only-testing:" + TOURS[0])


def tour_night(work, target):
    return check(work, target, "tour-night", "夜间巡览：", "-only-testing:" + TOURS[1])


def write_photo(path, color):
    """合成一张带浅色横条的纯色照片。"""
    width, height = 1200, 900
    plain = b"\x00" + bytes(color) * width
    stripe = b"\x00" + bytes((244, 241, 234)) * width
    rows = b"".join(stripe if height // 3 < y < height // 2 else plain for y in range(height))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))

    path.write_bytes(b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0))
                     + chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


class Page(BaseHTTPRequestHandler):
    def do_GET(self):
        body = PAGE.encode()
        self.send_response(200)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):
        pass


@contextmanager
def local_page():
    """分享用的合成网页，只开在本机回环上。"""
    server = ThreadingHTTPServer(("127.0.0.1", 0), Page)
    threading.Thread(target=server.serve_forever, daemon=True).start()
    try:
        yield f"http://127.0.0.1:{server.server_port}/page.html"
    finally:
        server.shutdown()
        server.server_close()


def settle_notifications(device):
    """克隆机开机一两分钟后，系统还会迁移一次通知仓库。在这之前给的授权会对不上，之后登记提醒一直失败。"""
    if not migrated(device, 48):
        print("四分钟内没见到通知仓库迁移完，照常往下跑", flush=True)


def share(work, target):
    device, _ = target
    settle_notifications(device)
    # App Group 目录装上应用才有；跑测试时是覆盖安装，目录不变。
    simctl("install", device, str(BUILD / "Build/Products/Acceptance-iphonesimulator/Fubiao.app"))
    group = simctl("get_app_container", device, APP_ID, "groups").split("\t")[1]
    with tempfile.TemporaryDirectory() as folder:
        photos = [Path(folder) / "first.png", Path(folder) / "second.png"]
        for photo, color in zip(photos, ((61, 111, 98), (217, 138, 78))):
            write_photo(photo, color)
        simctl("addmedia", device, *map(str, photos))
    shots = work / "shots"
    shots.mkdir()
    with local_page() as page:
        return check(work, target, "share", "分享面板与通知动作：", *("-only-testing:" + test for test in SHARE),
                     env=dict(FUBIAO_SHARE_PAGE=page, FUBIAO_GROUP_DIR=group, FUBIAO_SHOTS=str(shots),
                              FUBIAO_PHOTOS="1", FUBIAO_NOTIFICATIONS="1"))


def loop(work, target):
    sys.path.insert(0, str(ROOT / "integration"))
    import isolated_service as fixture

    provider_calls = []
    original = fixture.IntegrationFixtures.do_POST

    def counted(handler):
        provider_calls.append(handler.path)
        return original(handler)

    fixture.IntegrationFixtures.do_POST = counted
    mark = uuid.uuid4().hex[:6]
    mine, theirs = f"iPhone 本机 {mark}", f"另一台设备 {mark}"
    with fixture.isolated(0, 0) as service:
        def sql(query):
            return service.cmd("psql", "-h", "127.0.0.1", "-p", str(service.pg_port), "-U", "shiye", "-d", "shiye",
                               "-Atc", query).strip()

        def post(path, fields, token=None):
            headers = {"Content-Type": "application/json", "Idempotency-Key": str(uuid.uuid4())}
            if token:
                headers["Authorization"] = "Bearer " + token
            request = urllib.request.Request(service.url + "/v1/" + path, json.dumps(fields).encode(), headers)
            opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
            return json.load(opener.open(request, timeout=5))

        def code():
            return service.cmd(fixture.CLI, "pair-code").splitlines()[0]

        android = post("pairing/claim", dict(code=code(), device_id=str(uuid.uuid4()), device_name="测试安卓身份",
                                             platform="android", timezone="Asia/Taipei"))
        post("items", dict(id=str(uuid.uuid4()), type="idea", text=theirs, capture_mode="save_only", timezone="Asia/Taipei",
                           captured_at="2026-12-26T04:00:00Z"), android["token"])
        provider_calls.clear()

        process = run_tests(work, target, "loop", "-only-testing:" + LOOP + "/testDeclineThenAllowThenReadOtherDevice",
                            env=dict(FUBIAO_LOOP_URL=service.url, FUBIAO_LOOP_CODE=code(), FUBIAO_LOOP_TEXT=mine,
                                     FUBIAO_LOOP_REMOTE=theirs))
        # 已配对、尚未允许的这段时间里，服务端应当只有另一台设备那一条。
        held_back = 0
        while process.poll() is None:
            if sql("select (select count(*) from devices where platform='ios') || '/' || count(*) from items") == "1/1":
                held_back += 1
            time.sleep(.5)
        time.sleep(3)  # 给 worker 机会去做它不该做的事
        mine_rows = sql(f"select storage_only from items where body_text = '{mine}'")
        checks = {
            "界面流程": process.returncode == 0,
            "允许前没有上传": held_back >= 6,
            "本机记录只到一份且受保护": mine_rows == "t",
            "受保护记录没有外发任务": sql("select count(*) from jobs join items on items.id = jobs.item_id "
                                    "where storage_only") == "0",
            "替身模型没有收到请求": not provider_calls,
        }

        # 别处删掉记录：保留本机版本和按删除处理各走一遍。换一台干净的手机身份。
        process.wait()
        subprocess.run(["xcrun", "simctl", "uninstall", target[0], APP_ID], capture_output=True)
        with tempfile.TemporaryDirectory() as folder:
            photo = Path(folder) / "loop.png"
            write_photo(photo, (61, 111, 98))
            simctl("addmedia", target[0], str(photo))
            picture = photo.read_bytes()
        # 另一台设备传一条带两个附件的记录：手机只点开图片，文本留在服务器上，冲突页要说它带不过去。
        pair = f"两个附件 {mark}"
        files = [("image", "图一.png", "image/png", picture), ("file", "说明.txt", "text/plain", "只在服务器上".encode())]
        entries = [dict(id=str(uuid.uuid4()), kind=kind, filename=name, mime_type=mime, byte_size=len(data),
                        sha256=hashlib.sha256(data).hexdigest()) for kind, name, mime, data in files]
        post("items", dict(id=str(uuid.uuid4()), type="idea", text=pair, processing_policy="storage_only_v1",
                           capture_mode="save_only", timezone="Asia/Taipei", captured_at="2026-12-26T05:00:00Z",
                           attachments=entries), android["token"])
        for entry, (_, _, _, data) in zip(entries, files):
            request = urllib.request.Request(service.url + "/v1/attachments/" + entry["id"] + "/content", data, {
                "Authorization": "Bearer " + android["token"], "Content-Type": "application/octet-stream",
                "Upload-Offset": "0", "Idempotency-Key": str(uuid.uuid4())}, method="PATCH")
            urllib.request.build_opener(urllib.request.ProxyHandler({})).open(request, timeout=5).close()
        shots = work / "loop-shots"
        shots.mkdir()
        deletion = check(work, target, "loop-delete", "别处删掉记录：",
                         "-only-testing:" + LOOP + "/testDeletedElsewhereWhileStoppedKeepThenDelete",
                         env=dict(FUBIAO_LOOP_URL=service.url, FUBIAO_LOOP_CODE=code(), FUBIAO_LOOP_TOKEN=android["token"],
                                  FUBIAO_LOOP_PAIR=pair, FUBIAO_SHOTS=str(shots)))
        checks["别处删掉后的保留与删除"] = deletion
        checks["半句话没有到服务端"] = sql("select count(*) from messages where text like 'half sentence%'") == "0"
    for name, passed in checks.items():
        print("通过" if passed else "失败", name, flush=True)
    return all(checks.values())


@contextmanager
def multi_user_service(codes):
    """临时的多用户服务端。验证码邮件进本机假邮件服务，按收件邮箱写进 codes 目录。"""
    sys.path[:0] = [str(ROOT / "integration"), str(ROOT / "server/tests")]
    import isolated_service as fixture
    from smtpstub import Smtp

    provider = ThreadingHTTPServer(("127.0.0.1", 0), fixture.IntegrationFixtures)
    threading.Thread(target=provider.serve_forever, daemon=True).start()
    with tempfile.TemporaryDirectory(prefix="shiye-account-") as directory:
        service = fixture.Instance(directory, False, None, False)
        smtp = Smtp(service.path)
        for key in [key for key in service.env if "proxy" in key.lower()]:
            service.env.pop(key)
        model = f"http://127.0.0.1:{provider.server_port}/v1"
        service.env.update(
            SHIYE_MULTI_USER="true", SHIYE_SMTP_HOST="127.0.0.1", SHIYE_SMTP_PORT=str(smtp.port),
            SHIYE_SMTP_SECURITY="tls", SHIYE_SMTP_FROM="noreply@fubiao.test", SHIYE_SMTP_CA_FILE=str(smtp.pem),
            SHIYE_LOGIN_IP_HOURLY="200", SHIYE_AI_PROVIDER="openai_compatible", SHIYE_AI_BASE_URL=model,
            SHIYE_AI_MODEL="integration-synthetic", SHIYE_AI_API_KEY="loopback-only",
            SHIYE_STT_PROVIDER="openai_compatible", SHIYE_STT_BASE_URL=model,
            SHIYE_STT_MODEL="integration-synthetic", SHIYE_STT_API_KEY="loopback-only",
            # 多用户模式要求付费服务配单价，这里给个任意小数。
            SHIYE_AI_PRICE_INPUT="0.001", SHIYE_AI_PRICE_OUTPUT="0.001", SHIYE_STT_PRICE_PER_MINUTE="0.001")

        def deliver():
            seen = 0
            while not stopped.wait(0.1):
                for message in smtp.messages[seen:]:
                    found = re.search(r"验证码是 (\d{6})", message.get_content())
                    if found:
                        (codes / f"code-{message['To']}").write_text(found[1])
                    seen += 1

        stopped = threading.Event()
        try:
            service.cmd("initdb", "-D", service.pg, "-U", "shiye", "-A", "trust", "-E", "UTF8", "--locale=C")
            service.cmd("pg_ctl", "-D", service.pg, "-l", service.path / "pg.log", "-w", "-o",
                        f"-p {service.pg_port} -c listen_addresses=127.0.0.1 -c unix_socket_directories=''", "start")
            service.cmd("createdb", "-h", "127.0.0.1", "-p", str(service.pg_port), "-U", "shiye", "shiye")
            service.cmd(fixture.CLI, "migrate")
            service.start("api")
            for _ in range(80):
                if service.listener_verified():
                    break
                time.sleep(.1)
            else:
                raise RuntimeError("隔离的多用户服务端没起来")
            service.start("worker")
            threading.Thread(target=deliver, daemon=True).start()
            yield service, fixture.CLI
        finally:
            stopped.set()
            service.stop()
            if (service.pg / "postmaster.pid").exists():
                service.cmd("pg_ctl", "-D", service.pg, "-w", "-m", "fast", "stop")
            smtp.shutdown()
            smtp.server_close()
            provider.shutdown()
            provider.server_close()


@contextmanager
def cuttable(url, flag):
    """账号服务前面的一层转发。`flag` 文件存在时模拟网络出事：`offline` 掐掉一切连接，`half` 让导出传到一半就断。"""
    target_url = urllib.parse.urlsplit(url)
    upstream_address = target_url.hostname, target_url.port

    class Relay(socketserver.BaseRequestHandler):
        def handle(self):
            mode = lambda: flag.read_text() if flag.exists() else ""
            if mode() == "offline":
                return
            with socket.create_connection(upstream_address) as upstream:
                export = headed = False
                while True:
                    ready = select.select([self.request, upstream], [], [], 120)[0]
                    if not ready:
                        return
                    for source in ready:
                        data = source.recv(65536)
                        if not data or mode() == "offline":
                            return
                        if source is self.request:
                            export, headed = data.startswith(b"GET /v1/export"), False
                            upstream.sendall(data)
                        elif export and mode() == "half":
                            # 头照发，正文只给一半。
                            head, blank, body = (b"", b"", data) if headed else data.partition(b"\r\n\r\n")
                            headed = True
                            self.request.sendall(head + blank + body[:len(body) // 2])
                            if body:
                                return
                        else:
                            self.request.sendall(data)

    class Server(socketserver.ThreadingTCPServer):
        daemon_threads = True

    with Server(("127.0.0.1", 0), Relay) as server:
        threading.Thread(target=server.serve_forever, daemon=True).start()
        try:
            yield f"http://127.0.0.1:{server.server_address[1]}"
        finally:
            server.shutdown()


@contextmanager
def server_states(service, request):
    """界面测试往 `request` 写「状态 邮箱」，这里直接改隔离库造出来，改完删掉文件。不经产品接口。"""
    def sql(query):
        return service.cmd("psql", "-h", "127.0.0.1", "-p", str(service.pg_port), "-U", "shiye", "-d", "shiye",
                           "-v", "ON_ERROR_STOP=1", "-Atqc", query).strip()

    calls, storage = sql("SELECT daily_model_calls || ' ' || storage_bytes FROM control.plans WHERE name = 'trial'").split()

    def apply(state, email):
        if state not in {"normal", "models", "storage", "paused", "counts"} or not re.fullmatch(
            r"(ui|share)-[a-f0-9]{6}@fubiao\.test", email
        ):
            raise ValueError("未知的额度状态或验收邮箱")
        user = sql(f"SELECT id FROM control.users WHERE email = '{email}'")
        own = "u_" + uuid.UUID(user).hex
        if state == "counts":  # 只读：记录、只存着的记录、处理任务、模型调用
            (request.parent / "counts").write_text(sql(
                f"SELECT concat_ws(' ', (SELECT count(*) FROM {own}.items), (SELECT count(*) FROM {own}.items "
                f"WHERE storage_only), (SELECT count(*) FROM {own}.jobs), "
                f"(SELECT count(*) FROM control.usage WHERE user_id = '{user}'))"))
            return
        queries = [
            f"UPDATE control.plans SET daily_model_calls = {calls}, storage_bytes = {storage} WHERE name = 'trial'",
            "DELETE FROM control.usage WHERE model = 'acceptance'",
            f"DELETE FROM {own}.attachments WHERE sha256 = 'acceptance'",
        ]
        # 用量大于零且达到上限才算用完。
        if state == "models":
            queries += [
                "UPDATE control.plans SET daily_model_calls = 1 WHERE name = 'trial'",
                f"INSERT INTO control.usage (user_id, at, purpose, model, cost) VALUES ('{user}', now(), 'chat', 'acceptance', 0)",
            ]
        elif state == "storage":
            for _ in range(200):  # 占位附件挂在一条已经传上来的记录上
                if sql(f"SELECT 1 FROM {own}.items LIMIT 1"):
                    break
                time.sleep(.1)
            else:
                raise RuntimeError("附件空间用例的记录还没有同步")
            queries += [
                "UPDATE control.plans SET storage_bytes = 1 WHERE name = 'trial'",
                f"INSERT INTO {own}.attachments (id, item_id, kind, filename, mime_type, byte_size, sha256, uploaded_bytes, state) "
                f"SELECT gen_random_uuid(), id, 'file', 'a06.bin', 'application/octet-stream', 2, 'acceptance', 2, 'ready' "
                f"FROM {own}.items LIMIT 1",
            ]
        elif state == "paused":
            queries.append(
                "INSERT INTO control.usage (user_id, at, purpose, model, cost) VALUES (NULL, now(), 'check', 'acceptance', 1000)"
            )
        sql(";".join(queries))

    stopped = threading.Event()

    def watch():
        while not stopped.wait(.1):
            if request.exists():
                try:
                    apply(*request.read_text().split())
                    request.unlink()
                except Exception as error:  # 留着文件，测试那边超时报出来
                    print("造服务端状态失败：", type(error).__name__, error, flush=True)
                    return

    watcher = threading.Thread(target=watch, daemon=True)
    watcher.start()
    try:
        yield
    finally:
        stopped.set()
        watcher.join()


def login(work, target):
    codes, shots = work / "codes", work / "login-shots"
    codes.mkdir()
    shots.mkdir()
    settle_notifications(target[0])  # 换账号那条要核对系统里登记的提醒
    with multi_user_service(codes) as (service, cli), cuttable(service.url, codes / "network") as url:
        invites = service.cmd(cli, "invite-add", "--count", "20").split()
        with server_states(service, codes / "state"), local_page() as page:
            return check(work, target, "login", "邮箱登录与账号：", "-only-testing:" + ACCOUNT,
                         "-skip-testing:" + ACCESS_ACCOUNT,
                         env=dict(FUBIAO_ACCOUNT_URL=url, FUBIAO_MAIL_DIR=str(codes), FUBIAO_SHARE_PAGE=page,
                                  FUBIAO_INVITES=",".join(invites), FUBIAO_SHOTS=str(shots)))


def access(work, target):
    import acceptance_account
    sys.path.insert(0, str(ROOT / "integration"))
    import isolated_service as fixture

    pro, bundle = target
    se = None
    results = [check(work, target, "access-motion", "浮标减少动态与停帧：",
                     "-only-testing:FubiaoTests/BuoyTests", "-only-testing:FubiaoTests/SeaCollapseTests")]
    try:
        for model in ("16pro", "se3"):
            device = pro
            if model == "se3":
                simctl("shutdown", pro)
                se = simctl("create", f"fubiao-access-se-{uuid.uuid4().hex[:6]}",
                            "com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation", newest_runtime())
                boot(se)
                device = se
            simctl("ui", device, "content_size", "accessibility-extra-extra-extra-large")
            for appearance, system in (("day", "light"), ("night", "dark")):
                name = f"access-{model}-{appearance}"
                folder = work / name
                folder.mkdir()
                shots = folder / "shots"
                shots.mkdir()
                simctl("ui", device, "appearance", system)
                subprocess.run(["xcrun", "simctl", "uninstall", device, APP_ID], capture_output=True)
                simctl("install", device, str(BUILD / "Build/Products/Acceptance-iphonesimulator/Fubiao.app"))
                phone = acceptance_account.Phone(folder, device, "", folder, {})
                phone.scenario(["reset"])
                simctl("privacy", device, "revoke", "microphone", APP_ID)
                env = dict(FUBIAO_ACCESS_APPEARANCE=appearance, FUBIAO_SHOTS=str(shots))
                results.append(check(work, (device, bundle), name + "-empty", name + " 空白与面板",
                                     *("-only-testing:" + test for test in ACCESS_EMPTY), env=env))
                with fixture.isolated(0, 0) as service:
                    code = service.cmd(fixture.CLI, "pair-code").splitlines()[0]
                    phone.env["FUBIAO_SERVER"] = service.url
                    phone.scenario(["pair", "accessibility"], FUBIAO_PAIR_CODE=code)
                results.append(check(work, (device, bundle), name, name + " 资料页面",
                                     "-only-testing:" + ACCESS, *("-skip-testing:" + test for test in ACCESS_EMPTY), env=env))
                # 账号流程从未配对的本机开始，邮箱由本机假邮件服务接收。
                phone.scenario(["reset"])
                codes = folder / "codes"
                codes.mkdir()
                with multi_user_service(codes) as (service, cli):
                    invites = service.cmd(cli, "invite-add", "--count", "1").split()
                    results.append(check(work, (device, bundle), name + "-account", name + " 账号页面",
                                         "-only-testing:" + ACCESS_ACCOUNT, env=dict(
                                             env, FUBIAO_ACCOUNT_URL=service.url, FUBIAO_MAIL_DIR=str(codes),
                                             FUBIAO_INVITES=",".join(invites))))
    finally:
        if se is not None:
            subprocess.run(["xcrun", "simctl", "shutdown", se], capture_output=True)
            simctl("delete", se)
    return all(results)


def account(work, target):
    import acceptance_account
    device, _ = target
    settle_notifications(device)
    install = lambda: simctl("install", device, str(BUILD / "Build/Products/Acceptance-iphonesimulator/Fubiao.app"))
    if not check(work, target, "permission", "通知授权：", "-only-testing:FubiaoUITests/AccountPermissionUITests",
                 env=dict(FUBIAO_PERMISSION="1")):
        return False
    return acceptance_account.run(work, device, install)


def upgrade(work, target):
    import acceptance_upgrade
    device, _ = target
    settle_notifications(device)
    return acceptance_upgrade.run(work, device, simctl, run_tests, summary,
                                  BUILD / "Build/Products/Acceptance-iphonesimulator/Fubiao.app", BUILD / "old")


def nospace(work, target):
    """把 `Tests/NoSpace` 的库注入应用进程，它写自己容器时按开关报空间不足。只影响这个测试进程，不占本机磁盘。"""
    device, bundle = target
    library = work / "nospace.dylib"
    subprocess.run(["xcrun", "-sdk", "iphonesimulator", "clang", "-dynamiclib", "-Wall", "-target",
                    f"{os.uname().machine}-apple-ios17.0-simulator", "-o", str(library), str(ROOT / "ios/Tests/NoSpace/nospace.c")],
                   check=True)
    # 单测跑在应用进程里。XCTest 自己也靠插入库注入，所以接在它后面。`__TESTROOT__` 相对描述文件所在目录。
    plan = plistlib.loads(bundle.read_bytes())
    plan["FubiaoTests"]["TestingEnvironmentVariables"]["DYLD_INSERT_LIBRARIES"] += f":{library}"
    injected = bundle.with_name("nospace.xctestrun")
    injected.write_bytes(plistlib.dumps(plan))
    try:
        data = check(work, (device, injected), "nospace", "空间不足（应用进程内）：", "-only-testing:" + DISK_FULL[0],
                     env=dict(FUBIAO_NOSPACE=str(work / "nospace.flag")))
    finally:
        injected.unlink()
    screen = check(work, target, "nospace-ui", "空间不足（界面收下）：", "-only-testing:" + DISK_FULL[1],
                   env=dict(FUBIAO_NOSPACE_LIB=str(library), FUBIAO_NOSPACE_UI=str(work / "nospace-ui.flag")))
    for line in (work / "nospace.log").read_text(errors="replace").splitlines():
        if line.startswith("空间不足 "):
            print(line, flush=True)
    return data and screen


def store(work, target):
    """商店截图：配对隔离服务端后写一套虚构资料，6.3 和 6.9 英寸各拍一遍，存成不带透明通道的 JPEG。"""
    import acceptance_account
    sys.path.insert(0, str(ROOT / "integration"))
    import isolated_service as fixture

    pro, bundle = target
    large = None
    results = []
    # 让应用的本地时间落在上午九点多，「今天傍晚」总还没到。Etc/GMT 的正负号是反的：UTC+8 写作 Etc/GMT-8。
    offset = (9 - time.gmtime().tm_hour + 12) % 24 - 12
    zone = f"Etc/GMT{-offset:+d}"
    try:
        for size in ("6.3", "6.9"):
            device = pro
            if size == "6.9":
                simctl("shutdown", pro)
                large = simctl("create", f"fubiao-store-{uuid.uuid4().hex[:6]}",
                               "com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro-Max", newest_runtime())
                boot(large)
                device = large
            settle_notifications(device)
            simctl("install", device, str(BUILD / "Build/Products/Acceptance-iphonesimulator/Fubiao.app"))
            folder = work / f"store-{size}"
            raw = folder / "png"
            raw.mkdir(parents=True)
            # 通知授权要在换语言重启之前拿：重启后的弹窗时有时无。
            if not check(work, (device, bundle), f"store-{size}-permission", f"{size} 通知授权：",
                         "-only-testing:FubiaoUITests/AccountPermissionUITests", env=dict(FUBIAO_PERMISSION="1")):
                return False
            # 键盘、系统控件和状态栏用中文。
            for key, value in (("AppleLanguages", ["-array", "zh-Hans"]), ("AppleLocale", ["-string", "zh_CN"]),
                               ("AppleKeyboards", ["-array", "zh_Hans-Pinyin@sw=Pinyin-Simplified;hw=Automatic"])):
                simctl("spawn", device, "defaults", "write", "-g", key, *value)
            simctl("shutdown", device)
            boot(device)
            simctl("status_bar", device, "override", "--time", "9:41", "--dataNetwork", "wifi", "--wifiBars", "3",
                   "--cellularMode", "active", "--cellularBars", "4", "--batteryState", "charged", "--batteryLevel", "100")
            phone = acceptance_account.Phone(folder, device, "", folder, {})
            with fixture.isolated(0, 0) as service:
                phone.env.update(FUBIAO_SERVER=service.url, TZ=zone)
                phone.scenario(["reset", "pair", "allow", "sync", "consent", "store"],
                               FUBIAO_PAIR_CODE=service.cmd(fixture.CLI, "pair-code").splitlines()[0])
                results.append(check(work, (device, bundle), f"store-{size}", f"{size} 英寸商店截图：",
                                     "-only-testing:FubiaoUITests/StoreScreenshotUITests",
                                     env=dict(FUBIAO_STORE_SHOTS=str(raw), FUBIAO_STORE_TZ=zone)))
            for picture in sorted(raw.glob("*.png")):
                subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "90", str(picture),
                                "--out", str(folder / (picture.stem + ".jpg"))], check=True, capture_output=True)
    finally:
        if large is not None:
            subprocess.run(["xcrun", "simctl", "shutdown", large], capture_output=True)
            simctl("delete", large)
    return all(results)


def interop(work, target):
    """安卓模拟器、Mac 客户端代码和这台 iOS 模拟器连同一个隔离服务端。场景见 Tests/Interop/scenarios.py。"""
    sys.path.insert(0, str(ROOT / "ios/Tests/Interop"))
    import lab
    import scenarios

    mail = work / "iphone-mail"
    mail.mkdir()
    print("三端互通记录在", work, flush=True)
    with lab.server() as server, ExitStack() as mac_stack, ExitStack() as android_stack:
        with ThreadPoolExecutor(max_workers=2) as pool:
            android_ready = pool.submit(android_stack.enter_context, lab.android(work))
            mac_ready = pool.submit(mac_stack.enter_context, lab.mac(work))
        phone, mac = android_ready.result(), mac_ready.result()
        process = run_tests(work, target, "interop", "-only-testing:FubiaoTests/InteropAgentTests",
                            env=dict(FUBIAO_AGENT_DIR=str(mail)))
        iphone = lab.Mailbox("iPhone", mail, process)
        links = {name: lab.Link(server.url) for name in ("iPhone", "Mac", "安卓")}
        try:
            passed = scenarios.Trio(server, links, {"iPhone": iphone, "Mac": mac, "安卓": phone}).run(work)
        finally:
            try:
                iphone.agent("quit")
                process.wait(timeout=60)
            except (RuntimeError, subprocess.TimeoutExpired):
                process.kill()
                process.wait()
            for link in links.values():
                link.close()
    result = summary(work, "interop")
    print("三端互通（iPhone 代理）：", result, flush=True)
    return passed and result["passedTests"] == 1 and result["result"] == "Passed"


# 慢的排前面，模拟器不够时总时长最短。
PARTS = {"access": [access], "tour": [tour_day, tour_night], "login": [login], "share": [share], "account": [account], "upgrade": [upgrade],
         "nospace": [nospace], "unit": [home, ui, unit], "loop": [loop], "interop": [interop], "store": [store]}
# 三端互通依赖安卓开发环境，商店截图只为出图，都只在点名时跑。
ON_REQUEST = {"interop", "store"}


def main():
    wanted = sys.argv[1:] or [name for name in PARTS if name not in ON_REQUEST]
    if set(wanted) - set(PARTS):
        sys.exit(__doc__)
    # 几个工作区同时验收会把机器压垮，结果也不可信，所以整台机器一次只跑一轮。退出时系统自动放开。
    turn = open("/tmp/fubiao-acceptance.lock", "w")
    try:
        fcntl.flock(turn, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("另一轮验收正在进行，等它结束", flush=True)
        fcntl.flock(turn, fcntl.LOCK_EX)
    # 几组都要用服务端，新工作区里得先装好；放到各组里各自装会抢跑。
    dependencies = ["uv", "sync", "--frozen", "--quiet"]
    if "interop" in wanted:
        dependencies.append("--offline")
    subprocess.run(dependencies, cwd=ROOT / "server", check=True)
    work = Path(tempfile.mkdtemp(prefix="fubiao-acceptance."))
    base = base_device()
    # 相册、通知、字号和外观会改到系统设置，这两组各占一台，其余的从队列里领活。
    alone = [job for name, job in (("access", access), ("share", share), ("store", store)) if name in wanted]
    queue = [job for name in wanted for job in PARTS[name] if job not in alone][::-1]
    # 机器忙或内存紧时少开。内存不够会整机换页，应用来不及响应，测试就会误报失败。
    spare = int(subprocess.run(["sysctl", "-n", "kern.memorystatus_level"], capture_output=True, text=True).stdout or 0)
    most = 5 if os.getloadavg()[0] < os.cpu_count() and spare >= 50 else 3 if spare >= 30 else 2
    queues = [[job] for job in alone] + [queue] * min(max(1, most - len(alone)), len(queue))
    print("系统", newest_runtime().rsplit(".", 1)[1], end="，")
    print(f"用 {len(queues)} 台模拟器，可用内存 {spare}%", flush=True)

    def lane(device, bundle, queue):
        results = []
        while queue:
            job = queue.pop()
            subprocess.run(["xcrun", "simctl", "uninstall", device, APP_ID], capture_output=True)
            results.append(job(work, (device, bundle)))
        return results

    bundle = None
    results = []
    for first in range(0, len(queues), most):
        batch = queues[first:first + most]
        devices = []
        try:
            for _ in batch:
                devices.append(simctl("clone", base, f"fubiao-acceptance-{uuid.uuid4().hex[:6]}"))
            with ThreadPoolExecutor() as pool:
                booting = [pool.submit(boot, device) for device in devices]
                if bundle is None:
                    bundle = build(work)
                for started in booting:
                    started.result()
                running = [pool.submit(lane, device, bundle, part) for device, part in zip(devices, batch)]
                for part in running:
                    results.extend(part.result())
        finally:
            for device in devices:
                subprocess.run(["xcrun", "simctl", "shutdown", device], capture_output=True)
                simctl("delete", device)
    print("记录在", work, "，回路日志含一次性配对码，不要转发", flush=True)
    sys.exit(0 if all(results) else 1)


if __name__ == "__main__":
    main()
