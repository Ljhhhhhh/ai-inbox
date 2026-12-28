"""覆盖安装升级与降级，由 `python3 ios/acceptance.py upgrade` 调用。

对库版本 1、2、3 各取一个旧提交：用 `git archive` 解到临时目录（不动工作区和分支），让旧代码在旧应用里造数据
（`ios/Tests/Upgrade`），再覆盖安装当前包核对，最后装回旧包确认它拒绝打开新库且什么都不改。
旧提交只在本地开发历史里，没有这些提交的克隆跑不了这一部分。
分享交接件由旧代码写到临时目录，旧应用退出后挪进 App Group，相当于扩展在应用没开时写下的。
通知用临时授权，不点系统弹框。
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import hashlib
import json
import os
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import time
import uuid

from acceptance_account import Phone, records

ROOT = Path(__file__).resolve().parent.parent
APP_ID = "app.fubiao.ios.acceptance"
VERSIONS = {1: "502cbf1", 2: "83c1f5b", 3: "1a3275c"}
SEED_TEST = "-only-testing:FubiaoTests/UpgradeSeedTests/"


def build_old(cache, version):
    """编译旧提交，返回 (xctestrun, 应用包)。编译缓存留着，下次增量。"""
    folder = cache / f"v{version}"
    source = folder / "src"
    shutil.rmtree(source, ignore_errors=True)
    source.mkdir(parents=True)
    archive = folder / "src.tar"
    subprocess.run(["git", "-C", str(ROOT), "archive", "-o", str(archive), VERSIONS[version], "ios"], check=True)
    subprocess.run(["tar", "-xf", str(archive), "-C", str(source)], check=True)
    tests = source / "ios/Tests"
    for path in [*tests.rglob("*.swift"), *tests.rglob("*.sh")]:
        path.unlink()
    for name in ("SeedCommon.swift", f"SeedV{version}.swift"):
        shutil.copy(ROOT / "ios/Tests/Upgrade" / name, tests / "Store" / name)
    products = folder / "dd/Build/Products"
    for stale in products.glob("*.xctestrun"):
        stale.unlink()
    with open(folder / "build.log", "w") as log:
        code = subprocess.run(["xcodebuild", "-project", str(source / "ios/Fubiao.xcodeproj"), "-scheme", "Fubiao-Acceptance",
                               "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", str(folder / "dd"),
                               "ONLY_ACTIVE_ARCH=YES", "ARCHS=" + os.uname().machine, "build-for-testing"],
                              cwd=source, stdout=log, stderr=subprocess.STDOUT).returncode
    if code:
        raise RuntimeError(f"旧提交 {VERSIONS[version]} 编译失败，见 {folder / 'build.log'}")
    return next(products.glob("*.xctestrun")), products / "Acceptance-iphonesimulator/Fubiao.app"


def database(data):
    """拷一份再读，不碰原库。返回 (库版本, 全部内容, 待传队列条数)。"""
    with tempfile.TemporaryDirectory() as folder:
        for source in (data / "Library/Application Support/Fubiao/acceptance").glob("inbox.sqlite3*"):
            shutil.copy(source, folder)
        db = sqlite3.connect(Path(folder) / "inbox.sqlite3")
        try:
            return (db.execute("PRAGMA user_version").fetchone()[0], list(db.iterdump()),
                    db.execute("SELECT count(*) FROM outbox").fetchone()[0])
        finally:
            db.close()


def files(data, group):
    """库以外的原件和交接件，按内容摘要。"""
    found = {}
    for label, root in (("data", data / "Library/Application Support/Fubiao"), ("group", group / "ShareInbox-v1")):
        for path in sorted(root.rglob("*")):
            if path.is_file() and not path.name.startswith("inbox.sqlite3"):
                found[f"{label}/{path.relative_to(root)}"] = hashlib.sha256(path.read_bytes()).hexdigest()
    return found


class Upgrade:
    def __init__(self, work, device, simctl, run_tests, summary, app, service, cli):
        self.work, self.device, self.simctl = work, device, simctl
        self.run_tests, self.summary, self.app, self.service, self.cli = run_tests, summary, app, service, cli
        self.failed = []

    def containers(self):
        data = Path(self.simctl("get_app_container", self.device, APP_ID, "data"))
        group = Path(self.simctl("get_app_container", self.device, APP_ID, "groups").split("\t")[1])
        return data, group

    def code(self):
        return self.service.cmd(self.cli, "pair-code").splitlines()[0]

    def server(self, mark):
        """服务端收到的本轮记录：正文 -> [(记录, 附件摘要, 附件是否传完)]。"""
        found = self.service.cmd(
            "psql", "-h", "127.0.0.1", "-p", str(self.service.pg_port), "-U", "shiye", "-d", "shiye", "-At", "-F", "\t", "-c",
            "select i.body_text, i.id, coalesce(a.sha256, ''), coalesce((a.uploaded_bytes = a.byte_size)::text, '') "
            f"from items i left join attachments a on a.item_id = i.id where i.body_text like '{mark} %'")
        held = {}
        for line in found.splitlines():
            text, *rest = line.split("\t")
            held.setdefault(text, []).append(tuple(rest))
        return held

    def uploaded(self, held, wanted):
        """每条正文只有一条记录，有原件的带一个传完且摘要一致的附件。"""
        def one(text, original):
            rows = held.get(text, [])
            expected = (hashlib.sha256(original.encode()).hexdigest(), "true") if original else ("", "")
            return len(rows) == 1 and rows[0][1:] == expected

        return set(held) == set(wanted) and all(one(*pair) for pair in wanted.items())

    def old_test(self, bundle, name, test, env):
        process = self.run_tests(self.work, (self.device, bundle), name, SEED_TEST + test, env=env)
        process.wait()
        result = self.summary(self.work, name)
        return process.returncode == 0 and result["passedTests"] == 1 and not result["failedTests"]

    def open_app(self, phone):
        """照常打开应用，走正式的启动流程。"""
        subprocess.run(["xcrun", "simctl", "launch", self.device, APP_ID], check=True, capture_output=True)
        time.sleep(8)
        running = self.simctl("spawn", self.device, "launchctl", "list")
        phone.check("应用打开后正常运行", "UIKitApplication:" + APP_ID in running)
        subprocess.run(["xcrun", "simctl", "terminate", self.device, APP_ID], capture_output=True)

    def version(self, version, old):
        bundle, old_app = old
        mark = f"v{version}"
        folder = self.work / f"upgrade-{mark}"
        folder.mkdir()
        phone = Phone(folder, self.device, "", "", {})
        check = lambda name, passed, detail=None: phone.check(f"{mark} {name}", passed, detail)
        try:
            self.steps(version, mark, folder, phone, check, bundle, old_app)
        finally:
            self.failed += phone.failed

    def steps(self, version, mark, folder, phone, check, bundle, old_app):
        print(f"— 库版本 {version}（{VERSIONS[version]}）覆盖安装到当前包", flush=True)
        self.simctl("uninstall", self.device, APP_ID)  # 连同数据和 App Group 一起清掉
        env = dict(FUBIAO_SEED_DIR=str(folder), FUBIAO_SEED_MARK=mark, FUBIAO_SEED_SERVER=self.service.url,
                   FUBIAO_SEED_CODE=self.code())
        if not self.old_test(bundle, f"upgrade-{mark}-seed", "testSeed", env):
            return check("旧包造数据", False, f"见 upgrade-{mark}-seed.log")
        seed = json.loads((folder / "seed.json").read_text())
        data, group = self.containers()
        committed = group / "ShareInbox-v1/committed"
        committed.mkdir(parents=True, exist_ok=True)
        for entry in (folder / "handoff/committed").iterdir():
            shutil.move(str(entry), str(committed / entry.name))
        wanted = {**seed["records"], **seed["share"]}
        before, _, queued = database(data)
        check(f"旧包造出版本 {version} 的库", before == version, before)
        check("升级前有待传", queued >= 2, queued)
        check("升级前服务端只有旧包传过的", set(self.server(mark)) == set(seed["synced"]), self.server(mark))
        check("升级前有一件没收的分享交接件", len(list(committed.iterdir())) == 1)
        check("升级前有一条待发通知", len(seed["notifications"]) == 1, seed["notifications"])

        def whole(title, value, same_notice=True):
            check(title + "记录和原件都在，各一份", records(value) == wanted and len(value["records"]) == len(wanted),
                  value["records"])
            check(title + "草稿和原件都在", (value["draft"], value["draftOriginal"]) == (seed["draft"], seed["draftOriginal"]),
                  (value["draft"], value["draftOriginal"]))
            check(title + "分享交接件已收进库", value["handoffEntries"] == 0, value["handoffEntries"])
            passed = value["notifications"] == seed["notifications"] if same_notice else len(value["notifications"]) == 1
            check(title + "待发通知不丢不重", passed, value["notifications"])

        self.simctl("install", self.device, str(self.app))
        self.open_app(phone)
        data, group = self.containers()
        after = database(data)[0]
        check("升级后库版本为 4", after == 4, after)
        whole("升级后：", phone.scenario([]))

        if version == 1:  # 版本 1 还没有配对，升级后连服务器，原来的待传应当照样送到
            phone.scenario(["pair", "allow", "sync"], FUBIAO_SERVER=self.service.url, FUBIAO_PAIR_CODE=self.code())
        else:  # 不重新配对：旧包存的凭据和授权继续用
            phone.scenario(["sync"])
        self.open_app(phone)
        value = phone.scenario(["sync"])
        whole("同步并重开后：", value, same_notice=False)
        check("待传清零", value["pendingRecords"] == 0, value["pendingRecords"])
        held = self.server(mark)
        check("服务端每条只有一份，原件传完且一致，草稿没有上传", self.uploaded(held, wanted), held)

        print(f"— 库版本 {version} 的旧包装回去（降级）", flush=True)
        notices = phone.scenario([])["notifications"]
        data, group = self.containers()
        # 当前包每次打开都会收交接件，所以等它退出后由宿主直接放一件第一版信封，新旧包都认。
        entry = group / "ShareInbox-v1/committed" / str(uuid.uuid4()).upper()
        entry.mkdir(parents=True)
        (entry / "manifest.json").write_text(json.dumps(
            {"version": 1, "id": entry.name, "library": "acceptance", "capturedAt": time.time() - 978_307_200,
             "text": f"{mark} 降级分享"}, ensure_ascii=False))
        kept = database(data)[:2], files(data, group)
        self.simctl("install", self.device, str(old_app))
        self.open_app(phone)
        refused = self.old_test(bundle, f"upgrade-{mark}-refuse", "testRefusesNewer", env)
        check("旧包拒绝打开更新的库", refused, f"见 upgrade-{mark}-refuse.log")
        data, group = self.containers()
        now = database(data)[:2], files(data, group)
        check("库内容和版本原样", now[0] == kept[0], (kept[0][0], now[0][0]))
        check("原件和交接件原样", now[1] == kept[1], set(kept[1].items()) ^ set(now[1].items()))
        left = json.loads((folder / "seed.json").read_text())["notifications"]
        check("待发通知原样", left == notices, left)

        self.simctl("install", self.device, str(self.app))
        self.open_app(phone)
        value = phone.scenario(["sync"])
        wanted[f"{mark} 降级分享"] = ""
        whole("装回当前包后：", value, same_notice=False)


def run(work, device, simctl, run_tests, summary, app, cache):
    sys.path.insert(0, str(ROOT / "integration"))
    import isolated_service as fixture

    with ThreadPoolExecutor() as pool:
        old = dict(zip(VERSIONS, pool.map(lambda version: build_old(cache, version), VERSIONS)))
    failed = []
    for version, built in old.items():
        # 单用户服务器上的记录会同步给每一台配对设备，所以一个版本一台，互不混。
        with fixture.isolated(0, 0) as service:
            upgrade = Upgrade(work, device, simctl, run_tests, summary, app, service, fixture.CLI)
            try:
                upgrade.version(version, built)
            except Exception as error:  # 一个版本出错不挡住其他版本
                print("失败", f"v{version}", type(error).__name__, error, flush=True)
                upgrade.failed.append(f"v{version}")
            failed += upgrade.failed
    return not failed
