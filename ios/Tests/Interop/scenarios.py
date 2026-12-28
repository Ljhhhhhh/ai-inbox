"""三端互通的场景。iPhone、Mac、安卓各自走应用的存储和同步代码，连同一个隔离服务端。

每项都在三端核对记录编号、条数和内容。由 `python3 ios/acceptance.py interop` 调用。
"""
import base64
import hashlib
import time
import uuid


def live(reply):
    """这一端现在看得到的记录，按编号。"""
    visible = [r for r in reply["records"] if not r.get("deleted")]
    records = {r["id"].lower(): r for r in visible}
    if len(records) != len(visible):
        raise RuntimeError("本机重复列出了同一记录编号")
    return records


def conflicted(reply):
    """iPhone 和 Mac 单独列冲突，安卓记在记录上。"""
    listed = {c["id"].lower() for c in reply.get("conflicts", [])}
    return listed | {r["id"].lower() for r in reply["records"] if r.get("conflict")}


class Trio:
    def __init__(self, server, links, clients):
        self.server, self.links, self.clients = server, links, clients
        self.iphone, self.mac, self.android = (clients[n] for n in ("iPhone", "Mac", "安卓"))
        self.results = []

    def sync(self, *names):
        """几端各同步到没有待传为止，返回各自看到的。"""
        seen = {}
        for name in names or self.clients:
            for _ in range(10):
                seen[name] = self.clients[name].agent("sync")
                if not seen[name]["pending"] or conflicted(seen[name]):
                    break
                time.sleep(2)
        return seen

    def on_server(self):
        return {i["id"].lower(): i for i in self.server.items()["items"]}

    def check(self, name, passed, detail=""):
        self.results.append((name, bool(passed)))
        print("通过" if passed else "失败", name, "" if passed else detail, flush=True)

    def agree(self, name, seen, item, body, count):
        """三端都恰好有这一条、正文一样，总条数也一样。"""
        got = {who: (live(reply).get(item, {}).get("body"), len(live(reply))) for who, reply in seen.items()}
        self.check(name, set(got) == set(self.clients) and all(value == (body, count) for value in got.values()),
                   f"期望 {(body, count)}，实际 {got}")

    # 场景

    def offline_capture(self):
        item = str(uuid.uuid4())
        text = "离线记下：夜班交接单放在门卫室"
        before = len(self.on_server())
        self.links["iPhone"].offline()
        self.iphone.agent("capture", id=item, text=text)
        kept = self.iphone.agent("sync")
        others = self.sync("Mac", "安卓")
        self.check("离线新增：没网时只在 iPhone 上，且记为待传",
                   item in live(kept) and kept["pending"] and item not in self.on_server()
                   and all(item not in live(r) for r in others.values()), kept)
        self.links["iPhone"].online()
        seen = self.sync("iPhone", "Mac", "安卓")
        self.agree("离线新增：联网后三端各见一份", seen, item, text, before + 1)

    def reminder_withdrawn(self):
        count = len(self.on_server()) + 1
        item = self.server.add("给供应商回电话，确认到货时间", type="task").lower()
        at = time.strftime("%Y-%m-%dT%H:%M:00+00:00", time.gmtime(time.time() + 3 * 3600))
        task = self.server.call("GET", f"/items/{item}").get("task") or {}
        self.server.call("PUT", f"/items/{item}/reminder", dict(
            base_version=(task.get("reminder") or {}).get("version", 0), remind_at=at, timezone="Asia/Shanghai"))
        seen = self.sync()
        mine = [r for r in seen["iPhone"]["reminders"] if item.upper() in r.upper()]
        self.check("完成待办：iPhone 先挂上系统提醒", len(mine) == 1, seen["iPhone"]["reminders"])
        self.android.agent("complete", id=item)
        self.sync("安卓")
        seen = self.sync("iPhone", "Mac", "安卓")
        left = [r for r in seen["iPhone"]["reminders"] if item.upper() in r.upper()]
        self.check("完成待办：安卓完成后 iPhone 撤掉旧提醒", not left, left)
        self.agree("完成待办：三端的记录编号、条数和正文一致", seen, item, "给供应商回电话，确认到货时间", count)
        done = {who: live(reply).get(item, {}).get("done") for who, reply in seen.items()}
        self.check("完成待办：三端都是已完成", all(done.values()), done)

    def body_conflict(self):
        item = self.server.add("盘点表周五交").lower()
        count = len(self.on_server())
        self.sync()
        self.links["iPhone"].offline()
        self.iphone.agent("edit", id=item, text="iPhone 改：盘点表周四交")
        self.android.agent("edit", id=item, text="安卓改：盘点表下周一交")
        self.sync("安卓")
        self.links["iPhone"].online()
        seen = self.sync("iPhone")
        reply = seen["iPhone"]
        server_body = self.on_server()[item]["body_text"]
        self.check("正文冲突：iPhone 报冲突，服务端保留先到的",
                   server_body == "安卓改：盘点表下周一交"
                   and any(c["id"] == item and c["local"] == "iPhone 改：盘点表周四交"
                           and c["server"] == server_body and not c["deleted"] for c in reply["conflicts"]),
                   (reply["conflicts"], server_body, reply["block"], reply["pendingStates"], reply["writes"]))
        if item not in conflicted(reply):
            return
        self.iphone.agent("resolve", id=item, mine=True)
        seen = self.sync("iPhone", "安卓", "Mac")
        self.agree("正文冲突：选本机版本后三端一致", seen, item, "iPhone 改：盘点表周四交", count)
        self.check("正文冲突：冲突清掉", not any(item in conflicted(r) for r in seen.values()),
                   {who: sorted(conflicted(r)) for who, r in seen.items()})

    def delete_against_edit(self):
        """两个方向都要保留离线修改，且不得重新上传已删除的编号。"""
        item = self.server.add("叉车钥匙交给早班").lower()
        self.sync()
        count = len(self.on_server())
        self.links["iPhone"].offline()
        words = "iPhone 改：叉车钥匙交给早班组长"
        self.iphone.agent("edit", id=item, text=words)
        self.mac.agent("delete", id=item)
        self.sync("Mac", "安卓")
        self.links["iPhone"].online()
        seen = self.sync("iPhone")
        self.check("删除对修改：iPhone 报“别处已删除”，改过的话还在",
                   item in conflicted(seen["iPhone"]) and item not in self.on_server()
                   and any(c["id"] == item and c["local"] == words for c in seen["iPhone"]["conflicts"]),
                   seen["iPhone"]["conflicts"])
        self.iphone.agent("resolve", id=item, mine=True)
        seen = self.sync("iPhone", "Mac", "安卓")
        self.check_kept_copy("删除对修改：保留本机版本后三端各一份新记录，旧编号不复活", seen, item, words, count)

        item = self.server.add("周末值班表待确认").lower()
        self.sync()
        count = len(self.on_server())
        others = set(self.on_server()) - {item}
        self.links["安卓"].offline()
        words = "安卓改：周末值班表已确认"
        edited = self.android.agent("edit", id=item, text=words)
        self.check("删除对修改：安卓离线修改已写本机，仍在待传",
                   live(edited).get(item, {}).get("body") == words and edited["pending"] > 0
                   and self.on_server()[item]["body_text"] == "周末值班表待确认", edited)
        self.iphone.agent("delete", id=item)
        self.sync("iPhone", "Mac")
        link = self.links["安卓"]
        link.watch(f"PATCH /v1/items/{item} ")
        link.online()
        seen = self.sync("安卓", "iPhone", "Mac")
        self.check_android_delete(seen, item, words, others)
        self.sync("安卓")
        # 首次上传被回 410，之后再同步也不许向旧编号发送。
        self.check("删除对修改：安卓等用户选的时候不再向旧编号写入", link.watched_count == 1, link.watched_count)
        # 每一步代理都是一个新进程：冲突要经得住应用重开。处理两次也只能多一条。
        self.android.agent("resolve", id=item, mine=True)
        self.android.agent("resolve", id=item, mine=True)
        seen = self.sync("安卓", "iPhone", "Mac")
        self.check_kept_copy("删除对修改：安卓保留本机版本后三端各一份新记录，旧编号不复活", seen, item, words, count)

    def check_kept_copy(self, name, seen, item, words, count):
        copies = {who: [(i, r["body"]) for i, r in live(reply).items() if r["body"] == words]
                  for who, reply in seen.items()}
        ids = {i for found in copies.values() for i, _ in found}
        self.check(name, set(seen) == set(self.clients)
                   and all(len(found) == 1 for found in copies.values()) and len(ids) == 1 and item not in ids
                   and item not in self.on_server() and not any(reply["pending"] for reply in seen.values())
                   and all(len(live(r)) == count and item not in live(r) and item not in conflicted(r)
                           for r in seen.values()), copies)

    def check_android_delete(self, seen, item, words, others):
        # 旧编号不得复活。单独核对正文，防止清空本机修改也被判为通过。
        phone = seen["安卓"]
        server = self.on_server()
        records = {who: live(reply) for who, reply in seen.items()}
        copies = {who: {key for key, row in rows.items() if key != item and row["body"] == words}
                  for who, rows in records.items()}
        conflict = item in conflicted(phone)
        # 等用户选的这页和 iPhone 一样从列表里收起，正文要从代理的完整回报里核对。
        local = conflict and any(row["id"].lower() == item and row["body"] == words for row in phone["records"])
        self.check("删除对修改：旧编号没有再次上传，其他记录编号保持一致",
                   # 挡住的那条正文修改要留在队列里（它就是还没传上去的内容，iOS 同样保留），别的一条不许剩。
                   phone["pending"] == (1 if conflict else 0) and item not in server and others <= set(server)
                   and set(seen) == set(self.clients)
                   and all((item not in rows or (who == "安卓" and conflict))
                           and set(rows) - copies[who] - {item} == others
                           for who, rows in records.items()), {who: len(rows) for who, rows in records.items()})
        new_ids = copies["安卓"]
        saved = (len(new_ids) == 1 and all(ids == new_ids for ids in copies.values())
                 and server.get(next(iter(new_ids)), {}).get("body_text") == words
                 and set(server) - others - {item} == new_ids)
        self.check("删除对修改：安卓离线正文仍在本机冲突中，或已另存为三端一致的新记录",
                   (local and not any(copies.values()) and set(server) == others) or (not conflict and saved),
                   {"本机冲突": conflict, "各端副本数": {who: len(ids) for who, ids in copies.items()}})

    def attachments(self, folder):
        count = len(self.on_server()) + 1
        files = {}
        png = base64.b64decode("iVBORw0KGgoAAAANSUhEUgAAAAIAAAACCAIAAAD91JpzAAAAF0lEQVR4nGP4+vmZXpQzw/LTt97NjwQAOH0HzB2ZgosAAAAASUVORK5CYII=")
        for name, data in (("白板.png", png),
                           ("交接清单.bin", bytes((i * 31) % 251 for i in range(3 * 1024 * 1024)))):
            (folder / name).write_bytes(data)
            files[str(folder / name)] = hashlib.sha256(data).hexdigest()
        item = str(uuid.uuid4())
        self.iphone.agent("capture", id=item, text="白板照片和清单", files=list(files))
        seen = self.sync("iPhone", "Mac", "安卓")
        self.agree("附件：三端的记录编号、条数和正文一致", seen, item, "白板照片和清单", count)
        got = {who: sorted((a["id"], a["sha256"]) for a in live(reply).get(item, {}).get("attachments", []))
               for who, reply in seen.items()}
        self.check("附件：三端拿到的两个原件摘要一致",
                   all(value == got["iPhone"] and sorted(sha for _, sha in value) == sorted(files.values())
                       for value in got.values()), got)

    def duplicate_send(self):
        item = str(uuid.uuid4())
        text = "只该有一份：冷库钥匙在前台"
        before = len(self.on_server())
        link = self.links["iPhone"]
        dropped = link.dropped
        self.iphone.agent("capture", id=item, text=text)
        link.drop_reply("POST /v1/items ")
        # 跟正常使用一样，撤销期还没结束时，这条记录不会出队。
        for attempt in range(10):
            if attempt:
                time.sleep(1)
            first = self.iphone.agent("sync")
            if link.dropped > dropped or not first["pending"]:
                break
        self.check("重复发送：第一次送到了服务端、回执丢了、本机仍记待传",
                   link.dropped == dropped + 1 and item in self.on_server() and first["pending"],
                   (link.dropped - dropped, item in self.on_server(), first["pending"]))
        link.online()
        seen = self.sync("iPhone", "Mac", "安卓")
        self.check("重复发送：iPhone 确实重发并清除待传", link.watched_count >= 2 and not seen["iPhone"]["pending"],
                   (link.watched_count, seen["iPhone"]["pending"]))
        self.agree("重复发送：重发后仍只有一份", seen, item, text, before + 1)

    def run(self, work):
        for name, client in self.clients.items():
            link = self.links[name]
            if name == "安卓":
                client.reverse(link.port)
            client.agent("pair", url=link.url, code=self.server.pair_code())
        self.sync()
        for name, scenario in (("离线新增", self.offline_capture), ("完成待办", self.reminder_withdrawn),
                               ("正文冲突", self.body_conflict), ("删除对修改", self.delete_against_edit),
                               ("附件", lambda: self.attachments(work)), ("重复发送", self.duplicate_send)):
            try:
                scenario()
            except Exception as error:  # 一个场景走不下去，照样跑后面的
                self.check(name, False, repr(error))
                for link in self.links.values():
                    link.online()
        return all(passed for _, passed in self.results)
