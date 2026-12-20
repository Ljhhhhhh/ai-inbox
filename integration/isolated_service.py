"""Start the current product API, worker and DB with loopback-only synthetic providers."""
import argparse
from contextlib import contextmanager
from http.server import ThreadingHTTPServer
from io import BytesIO
import json
import os
from pathlib import Path
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent
sys.path[:0] = [str(ROOT / "verification/quality"), str(ROOT / "macos/Tests")]
from isolated import CLI, Instance
from SyntheticProvider import Handler, QUOTE


PROFILE = "验收偏好代号 ROC-812，仅关注夜班交接的责任人"


class IntegrationFixtures(Handler):
    profile_seen = False

    def do_POST(self):
        if self.path == "/v1/chat/completions":
            payload = self.rfile.read(int(self.headers["Content-Length"]))
            request = json.loads(payload)
            fields = request["response_format"]["json_schema"]["schema"]["properties"]
            if "verdict" in fields and any(PROFILE in message["content"] for message in request["messages"]):
                type(self).profile_seen = True
            self.rfile = BytesIO(payload)
        return super().do_POST()

    def do_GET(self):
        if self.path.split("?", 1)[0] == "/partial":
            fragments = ("<!doctype html><html lang=zh><title>公开的夜班交接节选</title><article><h1>公开的夜班交接节选</h1><p>"
                         + QUOTE + "。接班人要把预计完成时间、负责环节和下一步逐条记录。"
                         "</p><p>交班前逐项复述并留下复核记录。第二天白班可以按交接表检查漏项。"
                         "</p><p>每周核对留下的未闭环事项，重新分派已经过期的检查任务。"
                         "</p></article><footer>展开全文，查看后续章节</footer></html>")
            return self.send_payload(fragments.encode(), "text/html; charset=utf-8")
        return super().do_GET()


@contextmanager
def isolated(api_port, pg_port):
    with tempfile.TemporaryDirectory(prefix="shiye-integration-") as directory:
        server = Instance(directory, False, None, False)
        with socket.socket() as a, socket.socket() as b:
            a.bind(("127.0.0.1", api_port))
            b.bind(("127.0.0.1", pg_port))
            api_port, pg_port = a.getsockname()[1], b.getsockname()[1]
        server.port, server.pg_port = api_port, pg_port
        server.url = f"http://127.0.0.1:{api_port}"
        IntegrationFixtures.profile_seen = False
        fixture = ThreadingHTTPServer(("127.0.0.1", 0), IntegrationFixtures)
        thread = threading.Thread(target=fixture.serve_forever, daemon=True)
        thread.start()
        fixture_host = f"127.0.0.1:{fixture.server_port}"
        for key in tuple(server.env):
            if "proxy" in key.lower():
                server.env.pop(key)
        server.env.update(
            SHIYE_PORT=str(api_port), SHIYE_PG_PORT=str(pg_port),
            SHIYE_DATABASE_URL=f"postgresql://shiye@127.0.0.1:{pg_port}/shiye",
            SHIYE_PUBLIC_BASE_URL=server.url, SHIYE_AI_PROVIDER="openai_compatible",
            SHIYE_AI_BASE_URL=f"http://{fixture_host}/v1", SHIYE_AI_MODEL="integration-synthetic",
            SHIYE_AI_API_KEY="loopback-only", SHIYE_STT_PROVIDER="openai_compatible",
            SHIYE_STT_BASE_URL=f"http://{fixture_host}/v1", SHIYE_STT_MODEL="integration-synthetic",
            SHIYE_STT_API_KEY="loopback-only", SHIYE_FETCH_ALLOW_PRIVATE_HOSTS=fixture_host,
            SHIYE_OBSIDIAN_VAULT=str(server.path / "obsidian"),
        )
        (server.path / "obsidian").mkdir()
        try:
            server.cmd("initdb", "-D", server.pg, "-U", "shiye", "-A", "trust", "-E", "UTF8", "--locale=C")
            server.cmd("pg_ctl", "-D", server.pg, "-l", server.path / "pg.log", "-w", "-o",
                       f"-p {pg_port} -c listen_addresses=127.0.0.1 -c unix_socket_directories=''", "start")
            server.cmd("createdb", "-h", "127.0.0.1", "-p", str(pg_port), "-U", "shiye", "shiye")
            server.cmd(CLI, "migrate")
            server.start("api")
            for _ in range(80):
                if server.listener_verified():
                    break
                time.sleep(.1)
            else:
                raise RuntimeError("Isolated API listener missing")
            server.start("worker")
            server.fixture_url = f"http://{fixture_host}"
            yield server
        finally:
            server.stop()
            if (server.pg / "postmaster.pid").exists():
                server.cmd("pg_ctl", "-D", server.pg, "-w", "-m", "fast", "stop")
            fixture.shutdown()
            fixture.server_close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--api", type=int, default=18791)
    parser.add_argument("--pg", type=int, default=18792)
    args = parser.parse_args()
    signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
    with isolated(args.api, args.pg) as service:
        def restart(*_):
            # SIGHUP: stop API, worker and PostgreSQL, then start them again on the same data.
            service.stop()
            service.cmd("pg_ctl", "-D", service.pg, "-w", "-m", "fast", "stop")
            service.cmd("pg_ctl", "-D", service.pg, "-l", service.path / "pg.log", "-w", "-o",
                        f"-p {service.pg_port} -c listen_addresses=127.0.0.1 -c unix_socket_directories=''", "start")
            service.start("api")
            service.start("worker")
            print("restarted", flush=True)

        signal.signal(signal.SIGHUP, restart)
        print(service.url, service.pg_port, service.fixture_url, service.path, flush=True)
        while True:
            signal.pause()
