"""不启动设备，核对 T06 如何判定删除和离线修改。"""
from contextlib import redirect_stdout
from io import StringIO
from types import SimpleNamespace
import unittest

from scenarios import Trio


class DeleteAgainstEditTests(unittest.TestCase):
    def setUp(self):
        self.server = [{"id": "other", "body_text": "另一条"}]
        self.seen = {
            name: {"records": [{"id": "other", "body": "另一条"}], "pending": 0}
            for name in ("iPhone", "Mac", "安卓")
        }
        self.android = self.seen["安卓"]

    def keep_copy(self, key="new"):
        self.server.append({"id": key, "body_text": "离线修改"})
        for client in self.seen.values():
            client["records"].append({"id": key, "body": "离线修改"})

    def keep_conflict(self, body="离线修改"):
        # 挡住的那条修改仍在待传队列里。
        self.android["pending"] = 1
        self.android["records"].append({"id": "old", "body": body, "conflict": True, "deleted": True})

    def check_result(self, *, deleted, recovered):
        server = SimpleNamespace(items=lambda: {"items": self.server})
        trio = Trio(server, {}, self.seen)
        with redirect_stdout(StringIO()) as output:
            trio.check_android_delete(self.seen, "old", "离线修改", {"other"})
        self.assertEqual([ok for _, ok in trio.results], [deleted, recovered], output.getvalue())

    def test_lost_edit_fails_even_when_deletion_synced(self):
        self.check_result(deleted=True, recovered=False)

    def test_local_conflict_keeps_edit(self):
        self.keep_conflict()
        self.check_result(deleted=True, recovered=True)

    def test_conflict_with_original_body_loses_edit(self):
        self.keep_conflict("原文")
        self.check_result(deleted=True, recovered=False)

    def test_new_id_agrees_on_all_clients(self):
        self.keep_copy()
        self.check_result(deleted=True, recovered=True)

    def test_duplicate_copy(self):
        self.keep_copy()
        self.keep_copy("duplicate")
        self.check_result(deleted=True, recovered=False)

    def test_old_id_restored_on_server(self):
        self.keep_copy()
        self.server.append({"id": "old", "body_text": "原文"})
        self.check_result(deleted=False, recovered=True)

    def test_old_id_still_visible_on_mac(self):
        self.keep_copy()
        self.seen["Mac"]["records"].append({"id": "old", "body": "原文"})
        self.check_result(deleted=False, recovered=True)

    def test_write_still_pending(self):
        self.keep_copy()
        self.android["pending"] = 1
        self.check_result(deleted=False, recovered=True)

    def test_extra_write_beside_the_held_edit(self):
        self.keep_conflict()
        self.android["pending"] = 2
        self.check_result(deleted=False, recovered=True)

    def test_held_edit_dropped_from_queue(self):
        self.keep_conflict()
        self.android["pending"] = 0
        self.check_result(deleted=False, recovered=True)

    def test_other_record_missing_from_iphone(self):
        self.keep_copy()
        self.seen["iPhone"]["records"].pop(0)
        self.check_result(deleted=False, recovered=True)

    def test_copy_missing_from_iphone(self):
        self.keep_copy()
        self.seen["iPhone"]["records"].pop()
        self.check_result(deleted=True, recovered=False)

    def check_kept(self, expected):
        server = SimpleNamespace(items=lambda: {"items": self.server})
        trio = Trio(server, {}, self.seen)
        with redirect_stdout(StringIO()) as output:
            trio.check_kept_copy("保留本机版本", self.seen, "old", "离线修改", 2)
        self.assertEqual([ok for _, ok in trio.results], [expected], output.getvalue())

    def test_kept_copy_on_all_clients(self):
        self.keep_copy()
        self.check_kept(True)

    def test_kept_copy_twice(self):
        self.keep_copy()
        self.keep_copy("duplicate")
        self.check_kept(False)

    def test_kept_copy_with_old_id_revived(self):
        self.keep_copy()
        self.server.append({"id": "old", "body_text": "离线修改"})
        self.check_kept(False)

    def test_kept_copy_while_conflict_remains(self):
        self.keep_copy()
        self.keep_conflict()
        self.android["pending"] = 0
        self.check_kept(False)

    def test_kept_copy_not_yet_uploaded(self):
        self.keep_copy()
        self.android["pending"] = 1
        self.check_kept(False)


if __name__ == "__main__":
    unittest.main()
