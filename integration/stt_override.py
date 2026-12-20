"""Replace only the isolated service's worker with one whose synthetic transcript contains a time phrase.

Used to see which auto-derived title, type and task survive the client's "keep the body empty" patch.
The API, database and data directory of integration/isolated_service.py stay as they are.
Stop with SIGTERM; then send SIGHUP to isolated_service.py to restore its own worker.
"""
import json
import os
import signal
import subprocess
import sys
import threading
from http.server import ThreadingHTTPServer
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "macos/Tests"))
from SyntheticProvider import Handler

TEXT = "明天下午提醒我核对试产清单"


class Override(Handler):
    def do_POST(self):
        if self.path != "/v1/audio/transcriptions":
            return super().do_POST()
        self.rfile.read(int(self.headers["Content-Length"]))
        self.send_payload(json.dumps({"text": TEXT}, ensure_ascii=False).encode(), "application/json; charset=utf-8")


if __name__ == "__main__":
    service_log = Path("/tmp/shiye-int-run/service.log").read_text().split()
    directory = Path(service_log[3])
    service_pid = int(Path("/tmp/shiye-int-run/service.pid").read_text())
    workers = subprocess.run(["pgrep", "-P", str(service_pid), "-f", "shiye worker$"], capture_output=True, text=True)
    for pid in workers.stdout.split():
        os.kill(int(pid), signal.SIGTERM)
    fixture = ThreadingHTTPServer(("127.0.0.1", 0), Override)
    threading.Thread(target=fixture.serve_forever, daemon=True).start()
    url = f"http://127.0.0.1:{fixture.server_port}/v1"
    env = {"PATH": os.environ["PATH"], "HOME": str(directory), "TMPDIR": str(directory), "LC_ALL": "C",
           "PYTHONDONTWRITEBYTECODE": "1", "SHIYE_RUN_DIR": str(directory), "SHIYE_DATA_DIR": str(directory / "data"),
           "SHIYE_DATABASE_URL": "postgresql://shiye@127.0.0.1:18792/shiye", "SHIYE_WORKER_CONCURRENCY": "1",
           "SHIYE_WORKER_POLL_SECONDS": "0.15", "SHIYE_AI_PROVIDER": "openai_compatible", "SHIYE_AI_BASE_URL": url,
           "SHIYE_AI_MODEL": "integration-synthetic", "SHIYE_AI_API_KEY": "loopback-only",
           "SHIYE_STT_PROVIDER": "openai_compatible", "SHIYE_STT_BASE_URL": url,
           "SHIYE_STT_MODEL": "integration-synthetic", "SHIYE_STT_API_KEY": "loopback-only"}
    worker = subprocess.Popen([ROOT / "server/.venv/bin/shiye", "worker"], env=env, cwd=ROOT / "server",
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    try:
        worker.wait()
    finally:
        worker.terminate()
        worker.wait(timeout=10)
