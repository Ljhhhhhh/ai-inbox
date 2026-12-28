"""账号空间在应用里的验收，由 `python3 ios/acceptance.py account` 调用。

真杀进程（指针写入前后、移入到一半、清理到一半），按账号分键的钥匙串，换空间后系统里的待发通知，
App Group 交接件归谁。账号还没有界面，动作由验收包里的 `AccountScenarioView` 按环境变量执行。
服务端是本机临时的多用户实例，邮件收在本机替身里。
"""
from contextlib import contextmanager
from pathlib import Path
import json
import os
import re
import shutil
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parent.parent
APP_ID = "app.fubiao.ios.acceptance"
INVITED = list("abcdefghijklmnopqr")
MAIL = """
import pathlib, re, sys, time
sys.path.insert(0, sys.argv[1])
from smtpstub import Smtp
out = pathlib.Path(sys.argv[2])
server = Smtp(out)
(out / "port.part").write_text(str(server.port))
(out / "port.part").rename(out / "port")
seen = 0
while True:
    while len(server.messages) > seen:
        message = server.messages[seen]
        seen += 1
        code = re.search(r"\\b\\d{6}\\b", message.get_body(preferencelist=("plain",)).get_content()).group()
        (out / "part").write_text(code)
        (out / "part").rename(out / f"code-{message['To']}")
    time.sleep(0.05)
"""


def free_port():
    with socket.socket() as probe:
        probe.bind(("127.0.0.1", 0))
        return probe.getsockname()[1]


@contextmanager
def server():
    folder = Path(tempfile.mkdtemp(prefix="fubiao-account-server."))
    mail = folder / "mail"
    mail.mkdir()
    api = free_port()
    env = {key: value for key, value in os.environ.items() if "proxy" not in key.lower()}
    env.update(SHIYE_RUN_DIR=str(folder), SHIYE_PORT=str(api), SHIYE_PG_PORT=str(free_port()),
               SHIYE_PUBLIC_BASE_URL=f"http://127.0.0.1:{api}")
    dev = str(ROOT / "server/scripts/dev.sh")

    def run(*args):
        return subprocess.run([dev, *args], cwd=ROOT / "server", env=env, check=True, capture_output=True,
                              text=True).stdout

    stub = subprocess.Popen(["uv", "run", "--project", str(ROOT / "server"), "python", "-I", "-c", MAIL,
                             str(ROOT / "server/tests"), str(mail)], env=env)
    try:
        for _ in range(300):
            if (mail / "port").exists():
                break
            time.sleep(0.1)
        env.update(SHIYE_MULTI_USER="true", SHIYE_SMTP_HOST="127.0.0.1", SHIYE_SMTP_PORT=(mail / "port").read_text(),
                   SHIYE_SMTP_SECURITY="tls", SHIYE_SMTP_FROM="login@example.invalid",
                   SHIYE_SMTP_CA_FILE=str(mail / "smtp.pem"), SHIYE_LOGIN_EMAIL_INTERVAL_SECONDS="0",
                   SHIYE_LOGIN_IP_HOURLY="1000")  # 所有场景从同一个来源登录，默认每小时 20 次
        run("up")
        codes = re.findall(r"^[A-Z0-9]{5}(?:-[A-Z0-9]{5}){3}$", run("run", "invite-add", "--count", str(len(INVITED))),
                           re.MULTILINE)
        if len(codes) != len(INVITED):
            raise RuntimeError("邀请码数量不对")
        yield env["SHIYE_PUBLIC_BASE_URL"], mail, dict(zip(INVITED, codes))
    finally:
        subprocess.run([dev, "down"], cwd=ROOT / "server", env=env, capture_output=True)
        stub.terminate()
        stub.wait(timeout=10)
        shutil.rmtree(folder, ignore_errors=True)


class Phone:
    """一台模拟器上的验收应用：按步骤启动、在指定位置杀掉、正常启动。"""

    def __init__(self, work, device, url, mail, invites):
        self.device, self.count, self.failed = device, 0, []
        self.folder = work / "account"
        self.folder.mkdir()
        self.env = dict(FUBIAO_SERVER=url, FUBIAO_MAIL=str(mail),
                        **{"FUBIAO_INVITE_" + name: code for name, code in invites.items()})

    def scenario(self, steps, crash=None, **extra):
        self.count += 1
        report, marker = self.folder / f"{self.count}.json", self.folder / f"{self.count}.killed"
        child = dict(self.env, FUBIAO_SCENARIO=",".join(steps), FUBIAO_REPORT=str(report),
                     FUBIAO_CRASH_MARKER=str(marker), **extra)
        if crash:
            child["FUBIAO_CRASH_AT"] = crash
        # `--console` 等到进程结束才返回。
        subprocess.run(["xcrun", "simctl", "launch", "--console", "--terminate-running-process", self.device, APP_ID],
                       env={**os.environ, **{"SIMCTL_CHILD_" + key: value for key, value in child.items()}},
                       capture_output=True, timeout=180)
        if crash:
            self.check(f"进程在 {crash} 被杀", marker.exists() and not report.exists())
            return None
        if not report.exists():
            raise RuntimeError(f"场景没有写出结果：{steps}")
        value = json.loads(report.read_text())
        if value.get("error") or value.get("reportError"):
            raise RuntimeError(f"场景出错：{value.get('error') or value.get('reportError')}")
        return value

    def restart(self):
        """被杀后照常打开应用，让正式的启动流程去收拾，再看它有没有活着。"""
        subprocess.run(["xcrun", "simctl", "launch", self.device, APP_ID], check=True, capture_output=True)
        time.sleep(6)
        running = subprocess.run(["xcrun", "simctl", "spawn", self.device, "launchctl", "list"], capture_output=True,
                                 text=True).stdout
        self.check("重启后应用正常运行", "UIKitApplication:" + APP_ID in running)
        subprocess.run(["xcrun", "simctl", "terminate", self.device, APP_ID], capture_output=True)
        return self.scenario([])

    def check(self, name, passed, detail=None):
        print("通过" if passed else "失败", name, "" if passed or detail is None else detail, flush=True)
        if not passed:
            self.failed.append(name)


def records(report):
    return {one["text"]: one["original"] for one in report["records"]}


def expected(*texts):
    return {text: "原件:" + text for text in texts}


def mine(report, space):
    """待发通知是否全属于这个空间。"""
    identifiers = [value.lower() for value in report["notifications"]]
    if space == "default":
        return all(not re.search(r"\.reminder\.[0-9a-f-]{36}\.[0-9a-f-]{36}", value) for value in identifiers)
    return all(f".reminder.{space}." in value for value in identifiers)


def keys(report, account):
    return [value for value in report["keychain"] if account in value.lower()]


def kill_scenarios(phone):
    seed = ["reset", "capture:默认一", "capture:默认二", "draft:默认草稿"]
    both = expected("默认一", "默认二")

    def whole(title, value):
        phone.check(title + "：记录和原件都在，各一份", records(value) == both and len(value["records"]) == 2, value["records"])
        phone.check(title + "：草稿和原件都在", (value["draft"], value["draftOriginal"]) == ("默认草稿", "原件:默认草稿"), value)

    print("— 登录时，指针写入前被杀", flush=True)
    phone.scenario(seed)
    phone.scenario(["login:a"], crash="switch.before-pointer")
    value = phone.restart()
    phone.check("仍在默认空间", value["space"] == "default", value["space"])
    whole("写入前", value)
    phone.check("默认空间的提醒仍在系统里", len(value["notifications"]) == 2 and mine(value, "default"), value["notifications"])
    value = phone.scenario(["login:a", "move"])
    account = value["signedIn"]["a"]
    phone.check("重新登录进到账号空间", value["space"] == account)
    whole("重新登录后移入", value)
    phone.check("待发通知换成账号的", len(value["notifications"]) == 2 and mine(value, account), value["notifications"])
    phone.check("待传两条", value["pendingRecords"] == 2, value["pendingRecords"])

    print("— 登录时，指针写入后被杀", flush=True)
    phone.scenario(seed)
    phone.scenario(["login:b"], crash="switch.after-pointer")
    value = phone.restart()
    phone.check("重启在账号空间", value["space"] != "default", value["space"])
    phone.check("账号空间还是空的", value["records"] == [] and value["draft"] == "", value)
    phone.check("默认空间的通知已撤下", value["notifications"] == [], value["notifications"])
    whole("移入", phone.scenario(["move"]))

    for point, title, who in (("move.copied", "原件复制了、归属还没提交", "c"),
                              ("move.adopted", "写进账号、默认空间还没删", "d")):
        print("— 移入到一半被杀：" + title, flush=True)
        phone.scenario(seed)
        account = phone.scenario(["login:" + who])["signedIn"][who]
        phone.scenario(["move"], crash=point)
        value = phone.restart()
        phone.check("重启后仍在账号空间", value["space"] == account)
        whole("续移后", value)
        phone.check("续移已结束，没有无主原件", (value["moving"], value["recoverable"]) == ("", 0), value)
        phone.check("待传两条", value["pendingRecords"] == 2, value["pendingRecords"])
        left = phone.scenario(["logout"])
        phone.check("默认空间已经搬空", left["records"] == [] and left["draft"] == "" and left["recoverable"] == 0, left)

    for point, title, who in (("move.page-draft", "记录和改到一半的内容进了账号、默认空间还没删", "l"),
                              ("move.loose-copied", "散件复制了、归属还没提交", "m"),
                              ("move.loose", "一份散件进了账号、默认空间还没删，另一份没搬", "n"),
                              ("move.draft-copied", "草稿原件复制了、草稿还没写", "o"),
                              ("move.draft", "草稿写进账号、默认空间还没清", "p")):
        print("— 草稿和散件移到一半被杀：" + title, flush=True)
        phone.scenario(seed + ["loose:散件甲", "loose:散件乙", "edit:默认一", "edit:默认二"])
        account = phone.scenario(["login:" + who])["signedIn"][who]
        phone.scenario(["move"], crash=point)
        value = phone.restart()
        phone.check("重启后仍在账号空间，续移已结束", (value["space"], value["moving"]) == (account, ""), value)
        phone.check("记录和原件各一份", records(value) == both and len(value["records"]) == 2, value["records"])
        phone.check("首页草稿和原件都在", (value["draft"], value["draftOriginal"]) == ("默认草稿", "原件:默认草稿"), value)
        phone.check("两份散件都在，各一份", value["loose"] == ["原件:散件乙", "原件:散件甲"], value["loose"])
        phone.check("改到一半的内容跟着记录过来", value["edits"] == {one: "改到一半:" + one for one in ("默认一", "默认二")},
                    value["edits"])
        phone.check("待传两条", value["pendingRecords"] == 2, value["pendingRecords"])
        left = phone.scenario(["logout"])
        phone.check("默认空间已经搬空",
                    (left["records"], left["draft"], left["loose"]) == ([], "", []), left)

    talks = {one: ["没发的话:" + one, "原件:对话:" + one] for one in ("默认一", "默认二")}
    for point, title, who in (("move.copied", "原件复制了、归属还没提交", "q"),
                              ("move.adopted", "一条连对话草稿进了账号、默认空间还没删，另一条没搬", "r")):
        print("— 对话草稿移到一半被杀：" + title, flush=True)
        phone.scenario(seed + ["talk:默认一", "talk:默认二"])
        account = phone.scenario(["login:" + who])["signedIn"][who]
        phone.scenario(["move"], crash=point)
        value = phone.restart()
        phone.check("重启后仍在账号空间，续移已结束", (value["space"], value["moving"]) == (account, ""), value)
        whole("续移后", value)
        phone.check("对话里没发的话和附件都在，各一份", value["talks"] == talks, value["talks"])
        phone.check("没有无主原件", value["recoverable"] == 0, value["recoverable"])
        left = phone.scenario(["logout"])
        phone.check("默认空间已经搬空", (left["records"], left["talks"], left["recoverable"]) == ([], {}, 0), left)

    print("— 退出（有待传）时，指针写入前被杀", flush=True)
    account = phone.scenario(["reset", "login:e", "capture:戊一"])["signedIn"]["e"]
    phone.scenario(["logout"], crash="switch.before-pointer")
    value = phone.restart()
    phone.check("仍在账号空间，要重新登录", value["space"] == account and value["needsSignIn"], value)
    phone.check("待传内容和原件都在", records(value) == expected("戊一") and value["pendingRecords"] == 1, value)
    value = phone.scenario(["login:e"])
    phone.check("重新登录后照旧", records(value) == expected("戊一") and not value["needsSignIn"], value)

    print("— 退出（有待传）时，指针写入后被杀", flush=True)
    account = phone.scenario(["reset", "login:f", "capture:己一"])["signedIn"]["f"]
    phone.scenario(["logout"], crash="switch.after-pointer")
    value = phone.restart()
    phone.check("重启在默认空间，看不到账号内容", value["space"] == "default" and value["records"] == [], value)
    phone.check("账号的通知已撤下", value["notifications"] == [], value["notifications"])
    phone.check("账号目录保留着待传内容", value["accountFolders"] == [account], value["accountFolders"])
    value = phone.scenario(["login:f"])
    phone.check("登录回来内容和原件都在", records(value) == expected("己一") and value["pendingRecords"] == 1, value)
    phone.check("通知重新登记", len(value["notifications"]) == 1 and mine(value, account), value["notifications"])

    for point, title, who in (("cleanup.token", "令牌删了、目录还在", "g"), ("cleanup.trash", "目录进了回收、还没清空", "h")):
        print("— 退出清理到一半被杀：" + title, flush=True)
        phone.scenario(["reset", "login:" + who, "capture:清理" + who, "allow", "sync"])
        phone.scenario(["logoutclean"], crash=point)
        value = phone.restart()
        phone.check("重启在默认空间", value["space"] == "default", value["space"])
        phone.check("账号目录、回收目录和令牌都清掉了",
                    (value["accountFolders"], value["trash"], value["removing"], value["keychain"]) == ([], False, [], []), value)

    print("— 注销：服务器已删、指针写入前被杀", flush=True)
    phone.scenario(["reset", "login:i", "capture:壬一"])
    phone.scenario(["delete:i"], crash="switch.before-pointer")
    value = phone.restart()
    phone.check("重启在默认空间", value["space"] == "default", value["space"])
    phone.check("注销账号的本机数据和令牌清掉了",
                (value["accountFolders"], value["removing"], value["keychain"], value["notifications"]) == ([], [], [], []),
                value)


def app_checks(phone):
    print("— 钥匙串、系统通知和分享交接", flush=True)
    value = phone.scenario(["reset", "capture:默认丙", "login:j", "capture:账号甲"])
    first = value["signedIn"]["j"]
    phone.check("钥匙串按账号分键", len(keys(value, first)) == 1 and len(value["keychain"]) == 1, value["keychain"])
    phone.check("系统里只有当前账号的待发通知", len(value["notifications"]) == 1 and mine(value, first), value["notifications"])
    own = value["notifications"]

    value = phone.scenario(["login:k"])
    second = value["signedIn"]["k"]
    phone.check("直接换账号后两把钥匙分开", len(keys(value, first)) == 1 and len(keys(value, second)) == 1, value["keychain"])
    phone.check("换账号后上一个账号的通知撤下", value["notifications"] == [], value["notifications"])

    value = phone.scenario(["share:迟到的分享", "import"], FUBIAO_SHARE_FOR=first)
    phone.check("别的账号不收这份分享", "迟到的分享" not in records(value) and value["handoffEntries"] == 1, value)
    value = phone.scenario(["share:给乙的分享", "import"])
    phone.check("扩展按当前空间记归属", "给乙的分享" in records(value) and value["handoffEntries"] == 1, value)

    value = phone.scenario(["logout"])
    phone.check("默认空间的通知重新登记，账号的不在", len(value["notifications"]) == 1 and mine(value, "default"),
                value["notifications"])
    phone.check("默认空间看不到账号的分享", set(records(value)) == {"默认丙"}, value["records"])

    value = phone.scenario(["login:j", "import"])
    phone.check("回到原账号后收下它的那份分享",
                set(records(value)) == {"账号甲", "迟到的分享"} and value["handoffEntries"] == 0, value)
    phone.check("原账号的通知重新登记", value["notifications"] == own, (own, value["notifications"]))


def run(work, device, install):
    with server() as (url, mail, invites):
        install()
        phone = Phone(work, device, url, mail, invites)
        kill_scenarios(phone)
        app_checks(phone)
    print(f"账号场景：{phone.count} 次启动，{len(phone.failed)} 项失败", flush=True)
    return not phone.failed
