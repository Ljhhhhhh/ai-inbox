"""Loopback-only product instance with an isolated, temporary PostgreSQL cluster."""

from contextlib import contextmanager
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
SERVER = ROOT / "server"
CLI = SERVER / ".venv/bin/shiye"
MODEL_ENV = (
    "AI_PROVIDER", "AI_MODEL", "AI_BASE_URL", "AI_API_KEY", "AI_INFERENCE_LOCATION",
    "AI_TIMEOUT_SECONDS", "AI_REASONING_EFFORT", "GROK_HOME", "GROK_BIN", "PI_AGENT_DIR", "PI_BIN",
    "EMBED_PROVIDER", "EMBED_MODEL", "EMBED_BASE_URL", "EMBED_API_KEY",
    "EMBED_MIN_SIMILARITY",
)
TRANSPORT_ENV = (
    "PATH", "SSL_CERT_FILE", "SSL_CERT_DIR", "HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY",
    "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy", "NODE_USE_ENV_PROXY", "HF_HUB_OFFLINE",
)


class Instance:
    def __init__(self, directory, live, embed_cache, use_logged_in_grok):
        self.path = Path(directory)
        self.pg = self.path / "pg"
        with socket.socket() as api, socket.socket() as pg:
            api.bind(("127.0.0.1", 0))
            pg.bind(("127.0.0.1", 0))
            self.port = api.getsockname()[1]
            self.pg_port = pg.getsockname()[1]
        self.url = f"http://127.0.0.1:{self.port}"
        self.env = {k: os.environ[k] for k in TRANSPORT_ENV if k in os.environ}
        if live:
            self.env.update({f"SHIYE_{k}": os.environ[f"SHIYE_{k}"] for k in MODEL_ENV
                             if f"SHIYE_{k}" in os.environ})
        if embed_cache:
            model_dir = self.path / "data" / "models"
            shutil.copytree(embed_cache, model_dir, ignore=shutil.ignore_patterns(".locks"))
            self.env["SHIYE_EMBED_PROVIDER"] = "fastembed"
            self.env["HF_HUB_OFFLINE"] = "1"
        provider = self.env.get("SHIYE_AI_PROVIDER", "none")
        use_default = provider == "grok_cli" and use_logged_in_grok and "SHIYE_GROK_HOME" not in self.env
        live_home = os.environ.get("HOME") if use_default else directory
        self.env.update(
            HOME=live_home or directory, TMPDIR=directory, LC_ALL="C", PYTHONDONTWRITEBYTECODE="1",
            SHIYE_RUN_DIR=directory, SHIYE_DATA_DIR=str(self.path / "data"),
            SHIYE_HOST="127.0.0.1", SHIYE_PORT=str(self.port), SHIYE_PG_PORT=str(self.pg_port),
            SHIYE_PUBLIC_BASE_URL=self.url, SHIYE_WORKER_CONCURRENCY="1",
            SHIYE_WORKER_POLL_SECONDS="0.15", SHIYE_AI_MAX_CALLS_PER_DAY="60",
            SHIYE_DATABASE_URL=f"postgresql://shiye@127.0.0.1:{self.pg_port}/shiye",
        )
        secret_home = {"grok_cli": "GROK_HOME", "pi_cli": "PI_AGENT_DIR"}.get(provider)
        if secret_home and not use_default:
            path = self.env.get("SHIYE_" + secret_home)
            if not path or not Path(path).is_absolute() or not Path(path).is_dir():
                raise RuntimeError(f"{provider} requires an explicit dedicated SHIYE_{secret_home}")
        self.children = {}

    def cmd(self, *args, timeout=35):
        result = subprocess.run(args, env=self.env, cwd=SERVER, capture_output=True, text=True, timeout=timeout)
        if result.returncode:
            raise RuntimeError(f"{Path(args[0]).name} exited {result.returncode}")
        return result.stdout

    def start(self, name):
        self.children[name] = subprocess.Popen([CLI, name], env=self.env, cwd=SERVER,
                                               stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def listener_verified(self):
        api = self.children["api"]
        if api.poll() is not None:
            raise RuntimeError("isolated API exited")
        result = subprocess.run(["lsof", "-nP", "-a", "-p", str(api.pid), f"-iTCP:{self.port}", "-sTCP:LISTEN", "-Fn"],
                                env=self.env, capture_output=True, text=True, timeout=4)
        return f"n127.0.0.1:{self.port}" in result.stdout.splitlines()

    @contextmanager
    def pause_worker(self):
        worker = self.children["worker"]
        if worker.poll() is not None:
            raise RuntimeError("isolated worker exited")
        worker.send_signal(signal.SIGSTOP)
        try:
            yield
        finally:
            if worker.poll() is None:
                worker.send_signal(signal.SIGCONT)

    def stop(self):
        for child in self.children.values():
            if child.poll() is not None:
                continue
            child.terminate()
            try:
                child.wait(timeout=5)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait(timeout=5)


@contextmanager
def isolated(live, embed_cache=None, use_logged_in_grok=False):
    with tempfile.TemporaryDirectory(prefix="shiye-quality-") as directory:
        s = Instance(directory, live, embed_cache, use_logged_in_grok)
        s.cmd("initdb", "-D", s.pg, "-U", "shiye", "-A", "trust", "-E", "UTF8", "--locale=C")
        try:
            s.cmd("pg_ctl", "-D", s.pg, "-l", s.path / "pg.log", "-w", "-o",
                  f"-p {s.pg_port} -c listen_addresses=127.0.0.1 -c unix_socket_directories=''", "start")
            s.cmd("createdb", "-h", "127.0.0.1", "-p", str(s.pg_port), "-U", "shiye", "shiye")
            s.cmd(CLI, "migrate")
            s.start("api")
            for _ in range(60):
                if s.listener_verified():
                    break
                time.sleep(.1)
            else:
                raise RuntimeError("unable to verify isolated API listener")
            s.start("worker")
            yield s
        finally:
            s.stop()
            pg = subprocess.run(["pg_ctl", "-D", s.pg, "status"], env=s.env, capture_output=True)
            if pg.returncode == 0:
                s.cmd("pg_ctl", "-D", s.pg, "-w", "-m", "fast", "stop")
