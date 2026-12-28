#!/usr/bin/env python3
"""协议互通：临时起一台空的单用户服务端，让 iOS 数据层和按 contracts/fixtures 发请求的另一端对着它收发。

用法：python3 ios/interop.py
只证明协议互通，不代表安卓应用、Mac 应用和 iPhone 应用在真机上互通过。
"""
from pathlib import Path
import os
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "integration"))
from isolated import CLI, isolated

with isolated(live=False) as server:
    code = re.search(r"\b[A-Z0-9]{4}-[A-Z0-9]{4}\b", server.cmd(CLI, "pair-code")).group()
    env = dict(os.environ, FUBIAO_INTEROP_SERVER=server.url, FUBIAO_INTEROP_CODE=code)
    sys.exit(subprocess.run(["swift", "test", "--package-path", str(ROOT / "ios"), "--scratch-path",
                             "/tmp/fubiao-core-build", "--filter", "LiveInteropTests"], env=env).returncode)
