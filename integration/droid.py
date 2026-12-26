"""Drive the real Android app on emulator-5572 only (ADB server 5039).

droid.py dump [filter] | tap TEXT [n] | share TEXT | type ASCII | back | swipe up|down
droid.py shot NAME | net off|on | stop | start | db SQL | alarms | wait TEXT [seconds]
"""
import os
import shlex
import subprocess
import sys
import tempfile
import time
import xml.etree.ElementTree as ET
from pathlib import Path

HERE = Path(__file__).resolve().parent
APP = "app.fubiao.mobile"
ADB_PORT = os.environ.get("SHIYE_QA_ADB_PORT", "5039")
SERIAL = os.environ.get("SHIYE_QA_SERIAL", "emulator-5572")
if not (ADB_PORT.isdigit() and SERIAL.startswith("emulator-") and SERIAL[9:].isdigit()):
    raise SystemExit("Only an explicit Android emulator and numeric ADB port are supported")
ADB = [str(HERE.parent / "android/.tooling/sdk/platform-tools/adb"), "-P", ADB_PORT, "-s", SERIAL]


def cmd(*args):
    return subprocess.check_output(ADB + list(args), timeout=60)


def shell(*args):
    return cmd("shell", shlex.join(str(a) for a in args)).decode(errors="replace")


def nodes():
    for _ in range(4):
        shell("rm", "-f", "/sdcard/int.xml")
        shell("uiautomator", "dump", "/sdcard/int.xml")
        try:
            return list(ET.fromstring(cmd("exec-out", "cat", "/sdcard/int.xml")).iter("node"))
        except (ET.ParseError, subprocess.CalledProcessError):
            time.sleep(0.5)
    raise SystemExit("uiautomator dump failed")


def label(node):
    return " / ".join(v for v in (node.get("text"), node.get("content-desc")) if v)


def center(node):
    x1, y1, x2, y2 = map(int, node.get("bounds").replace("][", ",").strip("[]").split(","))
    return (x1 + x2) // 2, (y1 + y2) // 2


def find(text, tree=None):
    tree = tree if tree is not None else nodes()
    exact = [n for n in tree if text in (n.get("text"), n.get("content-desc"))]
    return exact or [n for n in tree if text in label(n)]


def main():
    action, args = sys.argv[1], sys.argv[2:]
    if action == "dump":
        for n in nodes():
            line = label(n)
            flags = "".join(f" [{k}]" for k in ("checked", "focused", "selected") if n.get(k) == "true")
            if n.get("enabled") == "false":
                flags += " [disabled]"
            if n.get("class", "").endswith("EditText"):
                line = "EditText: " + line
            if line and (not args or args[0] in line):
                print(line + flags, center(n))
    elif action == "tap":
        found = find(args[0])
        if not found:
            raise SystemExit("not found: " + args[0])
        shell("input", "tap", *center(found[int(args[1]) if len(args) > 1 else 0]))
    elif action == "wait":
        end = time.monotonic() + float(args[1] if len(args) > 1 else 20)
        while time.monotonic() < end:
            if find(args[0]):
                return
        raise SystemExit("timeout: " + args[0])
    elif action == "share":
        print(shell("am", "start", "-W", "-a", "android.intent.action.SEND", "-t", "text/plain",
                    "--es", "android.intent.extra.TEXT", args[0], "-n", APP + "/.sunset.ShareInActivity").strip())
    elif action == "launch-settings":
        shell("am", "start", "-a", "android.settings.APP_NOTIFICATION_SETTINGS", "--es", "android.provider.extra.APP_PACKAGE", APP)
    elif action == "type":
        shell("input", "text", args[0].replace(" ", "%s"))
    elif action == "back":
        shell("input", "keyevent", "4")
    elif action == "swipe":
        y = (1800, 700) if args[0] == "up" else (700, 1800)
        shell("input", "swipe", 540, y[0], 540, y[1], 250)
    elif action == "shot":
        out = HERE / "evidence" / "screens"
        out.mkdir(parents=True, exist_ok=True)
        (out / f"{args[0]}.png").write_bytes(cmd("exec-out", "screencap", "-p"))
    elif action == "net":
        shell("cmd", "connectivity", "airplane-mode", "enable" if args[0] == "off" else "disable")
        time.sleep(1)
        print("airplane", shell("cmd", "connectivity", "airplane-mode").strip())
    elif action == "stop":
        shell("am", "force-stop", APP)
    elif action == "start":
        print(shell("am", "start", "-W", "-n", APP + "/.Launcher").strip())
    elif action == "db":
        # Copies only this test app's own database out of the emulator and queries it.
        import sqlite3
        with tempfile.TemporaryDirectory() as tmp:
            names = shell("run-as", APP, "ls", "databases").split()
            main_db = next(n for n in names if not n.endswith(("-wal", "-shm", "-journal")))
            for suffix in ("", "-wal", "-journal"):
                if main_db + suffix in names:
                    data = cmd("exec-out", "run-as", APP, "cat", "databases/" + main_db + suffix)
                    (Path(tmp) / (main_db + suffix)).write_bytes(data)
            db = sqlite3.connect(Path(tmp) / main_db)
            for row in db.execute(args[0]):
                print(" | ".join(map(str, row)))
    elif action == "alarms":
        out = shell("dumpsys", "alarm")
        for i, line in enumerate(out.splitlines()):
            if APP in line and ("Alarm{" in line):
                print(line.strip())
                print("  ", " ".join(x.strip() for x in out.splitlines()[i + 1:i + 3]))
    else:
        raise SystemExit(__doc__)


if __name__ == "__main__":
    main()
