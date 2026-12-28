#!/usr/bin/env python3
"""大资料库下应用在模拟器上的耗时，和一百条对照。

  python3 ios/perf.py              # 100 条和一万条
  python3 ios/perf.py 1000         # 指定条数
  python3 ios/perf.py --sample     # 另存一份大资料库冷启动时的调用栈
  python3 ios/perf.py --release /tmp/…/seed-10000  # 用上述造好的库，在 Release 包上重复操作五次
  python3 ios/perf.py --rss /tmp/…/seed-10000      # 同一个库和包，不挂 XCTest，只量五次启动后稳定时的内存（RSS 和 phys_footprint）

用优化编译的 acceptance 包。冷启动按真实启动量，到首页拿到记录、主线程空下来为止（含 simctl 拉起应用的固定开销）；
其余在应用进程里由 `Tests/App/PerfTests.swift` 量。和验收共用同一把锁。数字是模拟器上的，不代表真机。
"""
from contextlib import closing
import fcntl
import os
from pathlib import Path
import plistlib
import re
import shutil
import sqlite3
import statistics
import subprocess
import sys
import tempfile
import time
import uuid

import acceptance

APP = acceptance.APP_ID
RELEASE_APP = "app.fubiao.ios"
ROOT = acceptance.ROOT
simctl = acceptance.simctl
BUILD = acceptance.BUILD.parent / "fubiao-perf-build"
SAMPLES = 5


def build(work):
    products = BUILD / "Build/Products"
    for stale in products.glob("*.xctestrun"):
        stale.unlink()
    with open(work / "build.log", "w") as log:
        code = subprocess.run(["xcodebuild", "-project", str(ROOT / "ios/Fubiao.xcodeproj"), "-scheme", "Fubiao-Acceptance",
                               "-destination", "generic/platform=iOS Simulator", "-derivedDataPath", str(BUILD),
                               "ONLY_ACTIVE_ARCH=YES", "ARCHS=" + os.uname().machine, "SWIFT_OPTIMIZATION_LEVEL=-O",
                               "SWIFT_COMPILATION_MODE=wholemodule", "ENABLE_TESTABILITY=YES", "build-for-testing"],
                              stdout=log, stderr=subprocess.STDOUT).returncode
    if code:
        sys.exit(f"编译失败，见 {work / 'build.log'}")
    app = next(one for one in products.glob("*-iphonesimulator/Fubiao.app"))
    return next(products.glob("*.xctestrun")), app


def measure(work, device, bundle, count, seeded):
    """进程内那一组。返回 名称 -> 各次数值。"""
    name = f"perf-{count}"
    process = acceptance.run_tests(work, (device, bundle), name, "-only-testing:FubiaoTests/PerfTests",
                                   env=dict(FUBIAO_PERF_COUNT=str(count), FUBIAO_PERF_SAMPLES=str(SAMPLES),
                                            FUBIAO_PERF_SEED_OUT=str(seeded)))
    process.wait()
    samples = {}
    for key, value in re.findall(r"^PERF (\S+) ([\d.]+)$", (work / f"{name}.log").read_text(errors="replace"), re.M):
        samples.setdefault(key, []).append(float(value))
    if process.returncode:
        print(f"{count} 条的进程内测量有失败，见 {work / (name + '.log')}", flush=True)
    return samples, process.returncode == 0


def cold_start(work, device, app, count, seeded, sample):
    subprocess.run(["xcrun", "simctl", "uninstall", device, APP], capture_output=True)
    simctl("install", device, str(app))
    simctl("launch", device, APP)
    time.sleep(5)  # 让应用自己建好目录
    simctl("terminate", device, APP)
    folder = Path(simctl("get_app_container", device, APP, "data")) / "Library/Application Support/Fubiao/acceptance"
    for stale in folder.glob("inbox.sqlite3*"):
        stale.unlink()
    shutil.copytree(seeded, folder, dirs_exist_ok=True)
    values, peaks = [], []
    for index in range(SAMPLES + 1):  # 头一次要登记提醒，不计
        mark = work / f"ready-{count}-{index}"
        start = time.time()
        subprocess.run(["xcrun", "simctl", "launch", device, APP], check=True, capture_output=True,
                       env={**os.environ, "SIMCTL_CHILD_FUBIAO_PERF_READY": str(mark)})
        while not (mark.exists() and mark.stat().st_size) and time.time() - start < 120:
            time.sleep(0.02)
        if not (mark.exists() and mark.stat().st_size):
            sys.exit(f"{count} 条：两分钟内首页没出来")
        if index:
            ready, peak = map(float, mark.read_text().split())
            values.append((ready - start) * 1000)
            if peak <= 0:
                sys.exit(f"{count} 条：未取得应用内存峰值")
            peaks.append(peak / 1_048_576)
        simctl("terminate", device, APP)
    if sample:
        pid = simctl("launch", device, APP).split()[-1]
        subprocess.run(["sample", pid, "10", "-mayDie", "-file", str(work / f"sample-{count}.txt")], capture_output=True)
        subprocess.run(["xcrun", "simctl", "terminate", device, APP], capture_output=True)
    return {"冷启动到首页出来-ms": values, "冷启动内存峰值-MiB": peaks}


def check_seed(seeded):
    with closing(sqlite3.connect((seeded / "inbox.sqlite3").as_uri() + "?mode=ro", uri=True)) as db:
        if db.execute("SELECT count(*) FROM items").fetchone()[0] != 10_000:
            sys.exit("Release 测量需要一万条合成记录")


def release_app(work):
    """编译正式配置的包，返回包路径和 Info.plist。"""
    release_build = BUILD.parent / "fubiao-perf-release-build"
    with open(work / "release-build.log", "w") as log:
        subprocess.run(["xcodebuild", "-project", str(ROOT / "ios/Fubiao.xcodeproj"), "-scheme", "Fubiao",
                        "-configuration", "Release", "-destination", "generic/platform=iOS Simulator",
                        "-derivedDataPath", str(release_build), "ONLY_ACTIVE_ARCH=YES",
                        "ARCHS=" + os.uname().machine, "build"], stdout=log, stderr=subprocess.STDOUT, check=True)
    app = release_build / "Build/Products/Release-iphonesimulator/Fubiao.app"
    info = plistlib.loads((app / "Info.plist").read_bytes())
    if (info["CFBundleIdentifier"], info["FubiaoLibrary"]) != (RELEASE_APP, "personal"):
        sys.exit("测量包不是正式应用配置")
    return app, info


def release_memory(work, seeded):
    """正式包直接启动，进程外每半秒读一次 RSS。没有 XCTest，也就没人遍历界面树。

    RSS 含系统框架的共享页；另用 footprint 读 phys_footprint，和冷启动那组应用自报的数同一口径。
    """
    check_seed(seeded)
    app, _ = release_app(work)
    device = simctl("clone", acceptance.base_device(), f"fubiao-release-rss-{uuid.uuid4().hex[:6]}")
    settled, peaks, owned, owned_peaks = [], [], [], []
    try:
        acceptance.boot(device)
        simctl("install", device, str(app))
        simctl("launch", device, RELEASE_APP)
        time.sleep(5)  # 让应用自己建好目录
        simctl("terminate", device, RELEASE_APP)
        library = Path(simctl("get_app_container", device, RELEASE_APP, "data")) / "Library/Application Support/Fubiao/personal"
        if library.exists():
            shutil.rmtree(library)
        shutil.copytree(seeded, library)
        with open(work / "rss.tsv", "w") as trace:
            for index in range(SAMPLES):
                pid = simctl("launch", device, RELEASE_APP).split()[-1]
                launched = time.monotonic()
                trail = []
                while time.monotonic() - launched < 10:
                    time.sleep(0.5)
                    trail.append(int(subprocess.check_output(["ps", "-o", "rss=", "-p", pid], text=True)) / 1024)
                    print(index + 1, f"{time.monotonic() - launched:.1f}", f"{trail[-1]:.1f}", sep="\t", file=trace)
                simctl("io", device, "screenshot", str(work / f"rss-{index + 1}.png"))
                report = subprocess.check_output(["footprint", "-f", "bytes", "-p", pid], text=True)
                (work / f"footprint-{index + 1}.txt").write_text(report)
                for values, key in ((owned, "phys_footprint"), (owned_peaks, "phys_footprint_peak")):
                    values.append(int(re.search(rf"\b{key}: (\d+) B", report)[1]) / 1_048_576)
                simctl("terminate", device, RELEASE_APP)
                # 最后三秒还在大幅变动就不算稳定，数字不能用。
                last = trail[-6:]
                if max(last) - min(last) > max(last) * 0.1:
                    sys.exit(f"第 {index + 1} 次启动十秒后内存仍在变动：{[round(v) for v in last]} MiB，见 {work}")
                settled.append(last[-1])
                peaks.append(max(trail))
    finally:
        subprocess.run(["xcrun", "simctl", "shutdown", device], capture_output=True)
        simctl("delete", device)
    print("Release 包，一万条合成记录，模拟器，simctl 直接启动，不挂 XCTest。中位数 / 最差（次数）")
    for name, values in (("启动后稳定 RSS-MiB", settled), ("启动中峰值 RSS-MiB", peaks),
                         ("启动后 phys_footprint-MiB", owned), ("phys_footprint 峰值-MiB", owned_peaks)):
        print(f"{name}  {statistics.median(values):.0f} / {max(values):.0f} ({len(values)})")
    print("首页是否真的列出记录，看", work / "rss-1.png")


def release_performance(work, seeded):
    check_seed(seeded)
    bundle = acceptance.build(work)
    app, info = release_app(work)
    device = simctl("clone", acceptance.base_device(), f"fubiao-release-perf-{uuid.uuid4().hex[:6]}")
    peaks = {}
    try:
        acceptance.boot(device)
        simctl("install", device, str(app))
        test_env = {"FUBIAO_RELEASE_PERF": "1"}
        test_suite = "-only-testing:FubiaoUITests/ReleasePerfUITests/"
        prepare = acceptance.run_tests(work, (device, bundle), "release-prepare", test_suite + "testPrepareSimulator",
                                       env=test_env)
        if prepare.wait() or acceptance.summary(work, "release-prepare")["passedTests"] != 1:
            sys.exit(f"Release 模拟器未完成键盘准备，见 {work / 'release-prepare.log'}")
        data = Path(simctl("get_app_container", device, RELEASE_APP, "data"))
        library = data / "Library/Application Support/Fubiao/personal"
        if library.exists():
            shutil.rmtree(library)
        shutil.copytree(seeded, library)
        installed = Path(simctl("get_app_container", device, RELEASE_APP, "app"))
        # CoreSimulator 的应用目录 UUID 区分正式包和测试宿主，以及同时运行的其他模拟器。
        executable = str(Path(installed.parent.name) / installed.name / info["CFBundleExecutable"])
        test = acceptance.run_tests(work, (device, bundle), "release-ui", test_suite + "testTenThousandThroughReleaseUI",
                                    env=test_env)
        deadline = time.monotonic() + 1800
        with open(work / "release-rss.tsv", "w") as trace:
            while test.poll() is None and time.monotonic() < deadline:
                processes = subprocess.check_output(["ps", "-axww", "-o", "pid=,rss=,command="], text=True)
                for pid, rss, command in (line.split(maxsplit=2) for line in processes.splitlines() if line.strip()):
                    if executable in command.split(" ", 1)[0]:
                        memory = int(rss)
                        peaks[pid] = max(peaks.get(pid, 0), memory)
                        print(time.monotonic(), pid, memory, sep="\t", file=trace)
                time.sleep(0.25)
        if test.poll() is None:
            test.terminate()
            try:
                test.wait(timeout=20)
            except subprocess.TimeoutExpired:
                test.kill()
                test.wait()
        if test.returncode:
            sys.exit(f"Release 界面测量失败，见 {work / 'release-ui.log'}")
    finally:
        subprocess.run(["xcrun", "simctl", "shutdown", device], capture_output=True)
        simctl("delete", device)
    samples = {}
    for key, value in re.findall(r"^RELEASE_PERF (\S+) ([\d.]+)$", (work / "release-ui.log").read_text(), re.M):
        samples.setdefault(key, []).append(float(value))
    if len(peaks) != SAMPLES:
        sys.exit(f"应观察到 {SAMPLES} 次测量的 Release 进程，实际 {len(peaks)}，见 {work}")
    samples["进程峰值 RSS-MiB"] = [value / 1024 for value in peaks.values()]
    if len(samples) != 5 or any(len(values) != SAMPLES for values in samples.values()):
        sys.exit(f"Release 测量次数不足：{dict((k, len(v)) for k, v in samples.items())}，见 {work}")
    print("Release 包，一万条合成记录，模拟器。中位数 / 最差（次数）。耗时含界面自动化开销")
    for name, values in samples.items():
        print(f"{name}  {statistics.median(values):.0f} / {max(values):.0f} ({len(values)})")
    print("回执单独看图确认。用 release-ui.xcresult 的 release-receipt-批次-帧号 与"
          " release-ui.log 的 RELEASE_RECEIPT_FRAME 对照，只统计画面中实际出现「撤销」的帧。")


def main():
    release = sys.argv[1:2] == ["--release"]
    memory = sys.argv[1:2] == ["--rss"]
    if (release or memory) and len(sys.argv) != 3:
        sys.exit(__doc__)
    sample = "--sample" in sys.argv
    turn = open("/tmp/fubiao-acceptance.lock", "w")
    try:
        fcntl.flock(turn, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        print("另一轮验收正在进行，等它结束", flush=True)
        fcntl.flock(turn, fcntl.LOCK_EX)
    started = time.time()
    work = Path(tempfile.mkdtemp(prefix="fubiao-perf."))
    print("记录在", work, flush=True)
    if release or memory:
        (release_performance if release else release_memory)(work, Path(sys.argv[2]).resolve())
        return
    counts = [int(one) for one in sys.argv[1:] if one != "--sample"] or [100, 10_000]
    bundle, app = build(work)
    built = time.time() - started
    device = simctl("clone", acceptance.base_device(), f"fubiao-acceptance-{uuid.uuid4().hex[:6]}")
    results, passed = {}, True
    try:
        acceptance.boot(device)
        for count in counts:
            seeded = work / f"seed-{count}"
            subprocess.run(["xcrun", "simctl", "uninstall", device, APP], capture_output=True)
            samples, ok = measure(work, device, bundle, count, seeded)
            passed = passed and ok
            if seeded.exists():
                samples.update(cold_start(work, device, app, count, seeded, sample and count == counts[-1]))
            results[count] = samples
    finally:
        subprocess.run(["xcrun", "simctl", "shutdown", device], capture_output=True)
        simctl("delete", device)
    print(f"\n模拟器（不代表真机），优化编译。中位数 / 最差（次数）。编译 {built:.0f} 秒，量 {time.time() - started - built:.0f} 秒")
    print("项目".ljust(24) + "".join(f"{count} 条".rjust(28) for count in counts))
    for key in sorted({key for samples in results.values() for key in samples}):
        cells = []
        for count in counts:
            values = results[count].get(key)
            cells.append(f"{statistics.median(values):.0f} / {max(values):.0f} ({len(values)})" if values else "-")
        print(key.ljust(24) + "".join(cell.rjust(28) for cell in cells))
    sys.exit(0 if passed else 1)


if __name__ == "__main__":
    main()
