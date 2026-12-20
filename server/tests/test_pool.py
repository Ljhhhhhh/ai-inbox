"""后台进程启动时多个线程同时首次取连接池。"""
import threading
import time


def test_concurrent_first_use_creates_one_pool(monkeypatch):
    from shiye import db
    made = []

    class Slow:
        def __init__(self, *a, **kw):
            time.sleep(0.05)
            made.append(self)

    monkeypatch.setattr(db, "ConnectionPool", type("Fake", (Slow,), {"check_connection": None}))
    monkeypatch.setattr(db, "_pool", None)
    start, got = threading.Barrier(8), []

    def use():
        start.wait()
        got.append(db.pool())

    threads = [threading.Thread(target=use) for _ in range(8)]
    for t in threads:
        t.start()
    for t in threads:
        t.join()
    assert len(made) == 1 and got == made * 8
