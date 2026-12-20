"""Drive actual clients of launch-candidate.sh, never the default profiles."""
import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import subprocess
import time

os.environ.update(SHIYE_QA_ADB_PORT="5053", SHIYE_QA_SERIAL="emulator-5582")
import droid

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
TITLE = "orchid V1 offline idea 812"


class Clients:
    def __init__(self, directory):
        self.run = directory.resolve()
        assert self.run.parent == Path("/private/tmp") and self.run.name.startswith("shiye-candidate.")
        self.mac_pid = int((self.run / "mac.pid").read_text())
        invocation = subprocess.check_output(["ps", "-ww", "-p", str(self.mac_pid), "-o", "command="], text=True)
        assert str(self.run / "mac-package") in invocation or str(directory / "mac-package") in invocation
        self.evidence = HERE / "evidence" / "candidate"
        self.evidence.mkdir(parents=True, exist_ok=True)

    def mac(self, *args, content=None, check=True):
        result = subprocess.run([self.run / "mac-ui", str(self.mac_pid), *args], input=content,
                                text=True, capture_output=True, timeout=15, check=check)
        return result.stdout if check else result.returncode

    def code(self):
        env = dict(PATH=os.environ["PATH"], HOME=str(self.run), SHIYE_RUN_DIR=str(self.run),
                   SHIYE_DATA_DIR=str(self.run / "cli-data"), PYTHONDONTWRITEBYTECODE="1",
                   SHIYE_DATABASE_URL="postgresql://shiye@127.0.0.1:18942/shiye")
        return subprocess.check_output([ROOT / "server/.venv/bin/shiye", "pair-code"],
                                       cwd=ROOT / "server", env=env, text=True).splitlines()[0]

    @staticmethod
    def tap(text, order=0):
        found = droid.find(text)
        if len(found) <= order:
            raise AssertionError(f"Android missing {text!r}")
        droid.shell("input", "tap", *droid.center(found[order]))

    @staticmethod
    def enter(text):
        droid.shell("input", "text", text.replace(" ", "%s"))

    @staticmethod
    def wait(check, description, seconds=28):
        end = time.monotonic() + seconds
        while time.monotonic() < end:
            if check():
                return
            time.sleep(0.5)
        raise AssertionError(description)

    def wait_mac(self, label):
        self.wait(lambda: label in self.mac("dump"), f"Mac missing {label!r}")

    def wait_phone(self, label):
        self.wait(lambda: droid.find(label), f"Android missing {label!r}")

    def android_shot(self, name):
        (self.evidence / f"{name}.png").write_bytes(droid.cmd("exec-out", "screencap", "-p"))

    def mac_shot(self, name):
        visible = self.mac("windows").splitlines()
        if visible:
            subprocess.run(["screencapture", "-x", "-l", visible[0], self.evidence / f"{name}.png"], check=True)
        (self.evidence / f"{name}.txt").write_text(self.mac("dump"), encoding="utf-8")

    def log(self, name, **facts):
        line = {"time": datetime.now(timezone.utc).isoformat(), "check": name, **facts}
        with (self.evidence / "checks.jsonl").open("a", encoding="utf-8") as file:
            print(json.dumps(line, ensure_ascii=False), file=file)

    def fault(self, **rules):
        control = self.run / "net.json"
        next_file = control.with_suffix(".new")
        next_file.write_text(json.dumps({"mac": {}, "android": rules}))
        next_file.replace(control)

    def pair_phone(self):
        if not droid.find("一次性配对码"):
            self.tap("同步与缓存")
        self.tap("http://10.0.2.2:18741")
        droid.shell("input", "keyevent", "123")
        for _ in range(5):
            droid.shell("input", "keyevent", "67")
        self.enter("18944")
        self.tap("一次性配对码")
        self.enter(self.code())
        droid.shell("input", "keyevent", "4")
        self.tap("配对并同步")
        self.wait_phone("已配对")
        self.android_shot("01-android-paired")
        self.log("pair_phone", transport="real Android app through isolated HTTP proxy")

    def capture_cold(self):
        droid.shell("cmd", "connectivity", "airplane-mode", "enable")
        droid.shell("svc", "wifi", "disable")
        droid.shell("svc", "data", "disable")
        self.fault(cut=True)
        droid.shell("am", "start", "-W", "-a", "android.intent.action.SEND", "-t", "text/plain",
                    "--es", "android.intent.extra.TEXT", TITLE, "-n", droid.APP + "/.MainActivity")
        self.wait_phone(TITLE)
        self.wait_phone("已存本机")
        self.android_shot("02-android-before-cold-boot")
        self.log("offline_receipt", title=TITLE, airplane=droid.shell("cmd", "connectivity", "airplane-mode").strip())

    def verify_cold(self):
        self.wait_phone(TITLE)
        self.android_shot("03-android-after-cold-boot-offline")
        settings = droid.shell("cmd", "connectivity", "airplane-mode").strip()
        assert settings == "enabled", settings
        self.log("cold_restart_offline_recovery", title=TITLE, airplane=settings,
                 boot_id=droid.shell("cat", "/proc/sys/kernel/random/boot_id").strip())
    def manual_sync(self):
        if not droid.find("重试同步"):
            self.tap("同步与缓存")
        self.tap("重试同步")

    def reconnect(self):
        droid.shell("cmd", "connectivity", "airplane-mode", "disable")
        droid.shell("svc", "wifi", "enable")
        droid.shell("svc", "data", "enable")
        self.fault(drop_once=[["POST", "^/v1/items$"]])
        self.manual_sync()
        self.manual_sync()
        self.mac("click", "收件箱")
        self.wait_mac(TITLE)
        self.mac_shot("04-mac-synced-after-lost-response")
        self.log("same_capture_on_mac", title=TITLE)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("run", type=Path)
    parser.add_argument("step", choices=("pair_phone", "capture_cold", "verify_cold", "reconnect"))
    args = parser.parse_args()
    getattr(Clients(args.run), args.step)()
