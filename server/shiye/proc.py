"""受限子进程：不经 shell、只传白名单环境变量、空工作目录、限时限输出、超时杀整个进程组。"""
import os
import signal
import subprocess
import tempfile
import threading

BASE_ENV = ("PATH", "LANG", "LC_ALL", "TMPDIR", "SSL_CERT_FILE", "SSL_CERT_DIR")
PROXY_ENV = ("HTTP_PROXY", "HTTPS_PROXY", "ALL_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "all_proxy", "no_proxy",
             "NODE_USE_ENV_PROXY")


class ProcTimeout(Exception):
    pass


class ProcCancelled(Exception):
    pass


class ProcMissing(Exception):
    pass


def run(argv: list[str], *, stdin: str | None = None, timeout: float, env: dict[str, str] | None = None,
        proxy: bool = False, cancelled: threading.Event | None = None, max_output: int = 4 * 1024 * 1024,
        cwd: str | None = None) -> tuple[int, str, str]:
    keep = BASE_ENV + (PROXY_ENV if proxy else ())
    full = {k: os.environ[k] for k in keep if k in os.environ} | (env or {})
    with tempfile.TemporaryDirectory(prefix="shiye-") as tmp, tempfile.TemporaryFile() as out, \
            tempfile.TemporaryFile() as err, tempfile.TemporaryFile() as inp:
        inp.write((stdin or "").encode())
        inp.seek(0)
        full.setdefault("HOME", tmp)
        try:
            p = subprocess.Popen(argv, stdin=inp, stdout=out, stderr=err, cwd=cwd or tmp, env=full,
                                 start_new_session=True)
        except FileNotFoundError:
            raise ProcMissing(argv[0]) from None
        try:
            waited = 0.0
            while True:
                try:
                    p.wait(0.25)
                    break
                except subprocess.TimeoutExpired:
                    waited += 0.25
                    if cancelled is not None and cancelled.is_set():
                        raise ProcCancelled from None
                    if waited >= timeout:
                        raise ProcTimeout from None
                    if os.fstat(out.fileno()).st_size > max_output:
                        raise ProcTimeout from None
        finally:
            try:
                os.killpg(p.pid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
            p.wait()
        out.seek(0), err.seek(0)
        return p.returncode, out.read(max_output).decode("utf-8", "replace"), err.read(20000).decode("utf-8", "replace")
