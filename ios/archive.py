#!/usr/bin/env python3
"""打一个不签名的 Release 归档，核对能不能拿去上架：python3 ios/archive.py [已有的 .xcarchive]

只在本机生成，不签名、不上传。有一项不对就以 1 退出。"""
import plistlib
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PLUGINS = ["FubiaoShare", "FubiaoWidget"]
# 用到左边的符号，就必须有右边的说明，否则一调用就被系统杀掉。
USAGE = {"AVCaptureDevice": "NSCameraUsageDescription", "AVAudioRecorder|AVAudioEngine": "NSMicrophoneUsageDescription",
         "PHPhotoLibrary": "NSPhotoLibraryAddUsageDescription"}
# 苹果要求在隐私清单里写理由的接口。
REASONS = {"FileTimestamp": r"_f?l?stat$|_NSURLContentModificationDateKey|_NSFileModificationDate",
           "UserDefaults": r"_OBJC_CLASS_\$_NSUserDefaults", "SystemBootTime": r"_mach_absolute_time",
           "DiskSpace": r"_statv?fs$|_NSURLVolumeAvailableCapacity\w*|_NSFileSystemFreeSize"}
# 测试入口、开发机路径、写死的地址，都不该出现在正式包里。
FORBIDDEN = r"FUBIAO_[A-Z]+|CrashPoint|AccountScenario|/Users/\w+|\b(?!127\.0\.0\.1\b)\d{1,3}(?:\.\d{1,3}){3}\b"


def output(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True, errors="replace").stdout


def archive(folder):
    target, log = folder / "Fubiao.xcarchive", folder / "archive.log"
    with open(log, "w") as out:
        code = subprocess.run(["xcodebuild", "-project", str(ROOT / "ios/Fubiao.xcodeproj"), "-scheme", "Fubiao",
                               "-configuration", "Release", "-destination", "generic/platform=iOS",
                               "-derivedDataPath", str(folder / "build"), "-archivePath", str(target),
                               "CODE_SIGNING_ALLOWED=NO", "archive"], stdout=out, stderr=subprocess.STDOUT).returncode
    if code:
        sys.exit(f"归档失败，见 {log}")
    return target


def main():
    target = Path(sys.argv[1]) if len(sys.argv) > 1 else archive(Path(tempfile.mkdtemp(prefix="fubiao-archive.")))
    app = target / "Products/Applications/Fubiao.app"
    bundles = {"Fubiao": app, **{name: app / f"PlugIns/{name}.appex" for name in PLUGINS}}
    wrong = []

    def expect(ok, text):
        if not ok:
            wrong.append(text)

    infos = {name: plistlib.loads((path / "Info.plist").read_bytes()) for name, path in bundles.items()}
    main_info = infos["Fubiao"]
    for name, path in bundles.items():
        info, binary = infos[name], path / name
        for key in ("CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion"):
            expect(info[key] == main_info[key], f"{name} 的 {key} 是 {info[key]}，主应用是 {main_info[key]}")
        expect(info["UIDeviceFamily"] == [1], f"{name} 不只支持 iPhone")
        expect(output("lipo", "-archs", str(binary)).split() == ["arm64"], f"{name} 不只有 arm64")
        expect((target / f"dSYMs/{path.name}.dSYM").exists(), f"{name} 没有调试符号")
        # Swift 十五字节以内的字符串直接编进指令，strings 看不到，所以这里只能查出长的。
        for found in sorted(set(re.findall(FORBIDDEN, output("strings", "-a", str(binary))))):
            expect(False, f"{name} 里有 {found}")
        symbols = output("nm", "-u", str(binary)).split()
        declared = plistlib.loads((path / "PrivacyInfo.xcprivacy").read_bytes())
        reasons = {one["NSPrivacyAccessedAPIType"].removeprefix("NSPrivacyAccessedAPICategory")
                   for one in declared.get("NSPrivacyAccessedAPITypes", [])}
        for reason, pattern in REASONS.items():
            used = [symbol for symbol in symbols if re.search(pattern, symbol)]
            expect(not used or reason in reasons, f"{name} 用了 {'、'.join(used)}，隐私清单没写 {reason}")
        expect(declared["NSPrivacyTracking"] is False, f"{name} 声明了跟踪")
        if name == "Fubiao":
            for pattern, key in USAGE.items():
                expect(not any(re.search(pattern, symbol) for symbol in symbols) or info.get(key), f"缺 {key}")
    expect(main_info["CFBundleIdentifier"] == "app.fubiao.ios", "包名不对")
    expect(main_info["UISupportedInterfaceOrientations"] == ["UIInterfaceOrientationPortrait"], "不只竖屏")
    expect(main_info.get("ITSAppUsesNonExemptEncryption") is False, "没写出口声明")
    expect("NSAppTransportSecurity" not in main_info, "放宽了 HTTPS 要求")
    size = sum(file.stat().st_size for file in app.rglob("*") if file.is_file()) / 1e6
    print(f"{target}\n版本 {main_info['CFBundleShortVersionString']}（{main_info['CFBundleVersion']}），"
          f"最低 iOS {main_info['MinimumOSVersion']}，{size:.1f} MB")
    print("\n".join("不对：" + text for text in wrong) or "全部符合")
    sys.exit(bool(wrong))


main()
