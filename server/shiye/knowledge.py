"""精选知识：草稿、预览、确认写入、撤回与按需读取。外部读写都在数据库锁之外执行。"""
import difflib
import json
import os
import re
import tempfile
from pathlib import Path, PurePosixPath
from uuid import UUID

import yaml

from . import models as m
from . import proc
from .config import get_settings
from .db import J, tx, write
from .errors import ApiError, invalid_state, not_found, validation
from .jobs import JobError, cancel, enqueue, fence, finish
from .store import drafts_json, touch
from .util import clean, clip, digest, iso, now

LABELS = {"obsidian": "Obsidian", "basic_memory": "Basic Memory"}


class TargetError(JobError):
    pass


class Conflict(Exception):
    """外部文件在预览或上次写入之后被改动。"""


class ObsidianTarget:
    name = "obsidian"

    @staticmethod
    def norm(text: str) -> str:
        return text

    def __init__(self):
        self.s = get_settings()
        self.vault = self.s.obsidian_vault

    def reason(self) -> str | None:
        if not self.vault:
            return "未配置 Obsidian 仓库目录。"
        if not self.vault.is_dir():
            return "Obsidian 仓库目录当前不可访问。"
        return None if os.access(self.vault, os.W_OK) else "没有写入 Obsidian 仓库的权限。"

    folder = property(lambda self: self.s.obsidian_folder)

    def _path(self, rel: str) -> Path:
        # 路径中不允许符号链接，否则会改到或删掉用户的其他笔记
        p = self.vault.resolve() / rel
        if p.resolve() != p or not p.is_relative_to(self.vault.resolve()) or p.suffix != ".md":
            raise TargetError("invalid_path", "目标路径无效。")
        return p

    def read(self, rel: str) -> str | None:
        p = self._path(rel)
        return p.read_text("utf-8") if p.is_file() else None

    def write(self, rel: str, text: str, before: str | None) -> None:
        p = self._path(rel)
        if self.read(rel) != before:
            raise Conflict
        p.parent.mkdir(parents=True, exist_ok=True)
        fd, tmp = tempfile.mkstemp(dir=p.parent, prefix=".shiye-", suffix=".tmp")
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                f.write(text)
                f.flush()
                os.fsync(f.fileno())
            os.chmod(tmp, 0o644)
            if before is None:
                try:
                    os.link(tmp, p)  # 目标已存在时失败，不覆盖
                except FileExistsError:
                    raise Conflict from None
            else:
                os.replace(tmp, p)
        finally:
            Path(tmp).unlink(missing_ok=True)

    def delete(self, rel: str, before: str) -> None:
        if self.read(rel) != before:
            raise Conflict
        self._path(rel).unlink()

    def search(self, q: str, limit: int) -> list[dict]:
        from .textindex import query_tokens
        terms = query_tokens(q)
        hits = []
        for i, p in enumerate(self.vault.rglob("*.md")):
            if i >= 20000:
                break
            try:
                if any(part.startswith(".") for part in p.relative_to(self.vault).parts) or p.is_symlink() or \
                        not p.resolve().is_relative_to(self.vault.resolve()) or p.stat().st_size > 1_000_000:
                    continue
                text = p.read_text("utf-8", "replace")
            except OSError:  # 遍历期间被移走的文件
                continue
            low = (p.stem + "\n" + text).lower()
            score = sum(t in low for t in terms) / (len(terms) or 1)
            if score >= 0.5:
                best = max(text.splitlines() or [""], key=lambda ln: sum(t in ln.lower() for t in terms))
                hits.append((score, {"target": self.name, "title": p.stem, "path": str(p.relative_to(self.vault)),
                                     "snippet": clip(best, 400)}))
        return [h for _, h in sorted(hits, key=lambda x: -x[0])[:limit]]


class BasicMemoryTarget:
    """通过官方 CLI 访问指定项目，内容走标准输入，不拼接命令。"""
    name = "basic_memory"

    @staticmethod
    def norm(text: str) -> str:
        """Basic Memory 写入时会补充 type、permalink 并调整空白，比较时忽略这些差异。"""
        m = re.match(r"^---\n([\s\S]*?)\n---\n?([\s\S]*)$", text)
        try:
            meta = yaml.safe_load(m.group(1)) if m else None
        except yaml.YAMLError:
            meta = None
        if not isinstance(meta, dict):
            return text.strip() + "\n"
        meta = {k: v for k, v in meta.items() if k not in ("type", "permalink")}
        return f"---\n{yaml.safe_dump(meta, allow_unicode=True, sort_keys=True)}---\n\n{m.group(2).strip()}\n"

    def __init__(self):
        self.s = get_settings()
        self._last: tuple[str, str | None, str | None] | None = None

    folder = property(lambda self: self.s.basic_memory_folder)

    def reason(self) -> str | None:
        return None if self.s.basic_memory_project else "未配置 Basic Memory 项目。"

    def _run(self, *args: str, pos: str | None = None, stdin: str | None = None) -> dict:
        """pos 为位置参数，放在 -- 之后，以 - 开头也不会被当作选项。"""
        env = {"HOME": os.environ.get("HOME", "/")}
        if self.s.basic_memory_config_dir:
            env["BASIC_MEMORY_CONFIG_DIR"] = str(self.s.basic_memory_config_dir)
        try:
            code, out, err = proc.run([self.s.basic_memory_bin, "tool", *args, "--project", self.s.basic_memory_project,
                                       "--local", "--json", *(["--", pos] if pos is not None else [])], stdin=stdin, timeout=60, env=env)
        except proc.ProcMissing:
            raise TargetError("target_unavailable", "服务器上没有 Basic Memory 命令。") from None
        except proc.ProcTimeout:
            raise TargetError("target_timeout", "Basic Memory 响应超时。", retryable=True) from None
        try:
            data = json.loads(out)
        except ValueError:
            data = None
        if code != 0 or not isinstance(data, dict) or data.get("error"):
            text = json.dumps(data, ensure_ascii=False) if data else err + out
            if re.search(r"not.?found", text, re.I):
                raise FileNotFoundError
            if re.search(r"checksum|conflict|already.?exists", text, re.I):
                raise Conflict
            raise TargetError("target_error", "Basic Memory 写入或读取失败。", retryable=True)
        return data

    def read(self, rel: str) -> str | None:
        return self._read(rel)[0]

    def _read(self, rel: str) -> tuple[str | None, str | None]:
        try:
            d = self._run("read", pos=rel)
        except FileNotFoundError:
            self._last = (rel, None, None)
            return None, None
        res = d.get("content"), d.get("checksum")
        self._last = (rel, *res)
        return res

    def _cached(self, rel: str, before: str | None) -> tuple[str | None, str | None]:
        # 刚读过同一路径且内容一致时复用其 checksum，由 CLI 的无 --overwrite / --expected-checksum 做原子校验
        last, self._last = self._last, None
        if last and last[0] == rel and last[1] == before and (before is None or last[2]):
            return last[1], last[2]
        return self._read(rel)

    def write(self, rel: str, text: str, before: str | None) -> None:
        cur, checksum = self._cached(rel, before)
        if cur != before:
            raise Conflict
        extra = ["--overwrite", "--expected-checksum", checksum] if before is not None and checksum else []
        self._last = None
        self._run("write", f"--identifier={rel}", *extra, stdin=text)

    def delete(self, rel: str, before: str) -> None:
        cur, checksum = self._cached(rel, before)
        if cur != before:
            raise Conflict
        self._last = None
        self._run("delete", f"--identifier={rel}", *(["--expected-checksum", checksum] if checksum else []))

    def search(self, q: str, limit: int) -> list[dict]:
        d = self._run("search", "--page-size", str(limit), "--mode", "text", pos=q)
        rows = d.get("results") or d.get("notes") or []
        return [{"target": self.name, "title": r.get("title") or r.get("file_path") or "", "path": r.get("file_path")
                 or r.get("permalink") or "", "snippet": clip(str(r.get("content") or r.get("matched_chunk") or
                                                                   r.get("excerpt") or ""), 400)} for r in rows][:limit]


def target(name: str):
    return {"obsidian": ObsidianTarget, "basic_memory": BasicMemoryTarget}[name]()


def capabilities() -> list[dict]:
    out = []
    for name, label in LABELS.items():
        t = target(name)
        why = t.reason()
        out.append({"target": name, "available": why is None, "label": label,
                    "location": t.folder if why is None else None, "readable": why is None, "writable": why is None,
                    "reason": why})
    return out


# ---------- 内容 ----------
def slug(title: str) -> str:
    s = re.sub(r'[\\/:*?"<>|#^\[\]\x00-\x1f]+', " ", title)
    s = " ".join(s.split()).strip(". ")
    return s.encode()[:150].decode("utf-8", "ignore").strip() or "未命名"


def render(d: dict) -> str:
    meta = {"title": d["title"], "shiye_id": str(d["id"]), "source": "拾页",
            "shiye_items": sorted({s["item_id"] for s in d["sources"]})}
    front = yaml.safe_dump(meta, allow_unicode=True, sort_keys=False).strip()
    lines = ["---", front, "---", "", f"# {d['title']}", "", d["text"].strip(), "", "## 来源", ""]
    for s in d["sources"]:
        title = re.sub(r"([\[\]\\])", r"\\\1", s["title"])
        lines.append(f"- [{title}](<{s['url']}>)" if s["url"] else f"- {title}，拾页记录 {s['item_id']}")
        lines.append("  > " + clip(s["quote"], 300))
    return "\n".join(lines) + "\n"


def _locate(t, d: dict) -> tuple[str, str | None]:
    """返回目标路径与现有内容。已写过则沿用原路径，同名文件若不属于本草稿则换名，不覆盖用户笔记。"""
    ref = next((w["external_ref"] for w in d["writes"] if w["target"] == t.name and w["external_ref"]), None)
    if ref:
        return ref, t.read(ref)
    base = PurePosixPath(t.folder) / slug(d["title"])
    for rel in (f"{base}.md", f"{base} {str(d['id'])[:8]}.md"):
        cur = t.read(rel)
        if cur is None or f"shiye_id: {d['id']}" in cur:
            return rel, cur
    raise TargetError("path_taken", "目标位置已有同名笔记，请换个标题。")


def previews(d: dict) -> list[dict]:
    out = []
    for name in d["targets"]:
        p = {"target": name, "mode": None, "path": None, "diff": None, "content_hash": None, "error": None}
        t = target(name)
        try:
            if why := t.reason():
                raise TargetError("target_unavailable", why)
            rel, before = _locate(t, d)
            after = render(d)
            old, new = t.norm(before or ""), after if before is None else t.norm(after)
            p |= {"path": rel, "mode": "create" if before is None else "unchanged" if old == new else "update",
                  "content_hash": digest([before, after]),
                  "diff": "".join(difflib.unified_diff((old if before is not None else "").splitlines(True), new.splitlines(True),
                                                       "/dev/null" if before is None else rel, rel))}
        except (TargetError, OSError, UnicodeError, Conflict) as e:
            p["error"] = e.info() if isinstance(e, TargetError) else {
                "code": "target_error", "message": "暂时无法读取目标位置。", "retryable": True}
        out.append(p)
    return out


def draft_row(conn, draft_id) -> dict:
    d = conn.execute("SELECT * FROM knowledge_drafts WHERE id = %s", (draft_id,)).fetchone()
    if not d:
        raise not_found("精选草稿")
    return d


def with_previews(body: dict) -> dict:
    """响应返回前补上实时预览，在事务之外执行。"""
    if body["status"] in ("cancelled", "withdrawn", "withdrawing", "writing"):
        return body
    return {**body, "previews": previews(body)}


def _json(conn, draft_id) -> dict:
    return drafts_json(conn, "id = %s", (draft_id,))[0]


# ---------- 草稿 ----------
def _source(item: dict, quote: str, snapshot_id=None, paragraph_id=None) -> dict:
    from .items import require_processing
    require_processing(item)
    return {"item_id": str(item["id"]), "title": item["title"], "url": item["url"],
            "snapshot_id": str(snapshot_id) if snapshot_id else None, "paragraph_id": paragraph_id,
            "quote": clip(quote, 500)}


def create(conn, b: m.DraftIn) -> dict:
    from .items import get_item
    if conn.execute("SELECT 1 FROM knowledge_drafts WHERE id = %s", (b.id,)).fetchone():
        return _json(conn, b.id)
    s, text, title, sources = b.source, b.text, b.title, []
    if sum(x is not None for x in (s.item_id, s.message_id, s.question_id)) == 0:
        raise validation("source", "请指定来源记录、消息或问答。")
    if s.question_id:
        q = conn.execute("SELECT * FROM questions WHERE id = %s AND deleted_at IS NULL", (s.question_id,)).fetchone()
        if not q:
            raise not_found("问答")
        if q["status"] != "succeeded" or not q["grounded"]:
            raise invalid_state("没有依据的回答不能写入知识库。")
        text = text or "\n".join(f"- {p['text']}" for p in q["points"]) or q["answer"]
        title = title or clip(q["question"], 60)
        for c in q["citations"]:
            if c["origin"] == "item":
                sources.append(_source(get_item(conn, c["item_id"]), c["quote"], c["snapshot_id"], c["paragraph_id"]))
    elif s.message_id:
        msg = conn.execute("SELECT * FROM messages WHERE id = %s", (s.message_id,)).fetchone()
        if not msg or msg["status"] != "succeeded":
            raise not_found("消息")
        item = get_item(conn, msg["item_id"])
        text, title = text or msg["text"], title or item["title"]
        sources.append(_source(item, msg["text"]))
    else:
        item = get_item(conn, s.item_id)
        title = title or item["title"]
        sid = item["extraction"]["snapshot_id"]
        if s.paragraph_ids:
            snap = conn.execute("SELECT paragraphs FROM snapshots WHERE id = %s", (sid,)).fetchone()
            ps = [p for p in (snap["paragraphs"] if snap else []) if p["id"] in s.paragraph_ids]
            if len(ps) != len(set(s.paragraph_ids)):
                raise validation("source.paragraph_ids", "段落不属于当前快照。")
            text = text or "\n\n".join(p["text"] for p in ps)
            sources += [_source(item, p["text"], sid, p["id"]) for p in ps]
        else:
            a = item["analysis"]
            text = text or (a["summary"] if a else item["body_text"])
            ev = a["evidence"] if a else []
            sources += [_source(item, e["quote"], sid, e["paragraph_id"]) for e in ev] or \
                       [_source(item, item["body_text"] or item["title"])]
    if not (text or "").strip():
        raise validation("text", "没有可写入的内容。")
    targets = list(dict.fromkeys(b.targets))
    conn.execute(
        "INSERT INTO knowledge_drafts (id, title, text, targets, sources, source_item_ids, writes) "
        "VALUES (%s,%s,%s,%s,%s,%s,%s)",
        (b.id, clean(title or "未命名"), clean(text), targets, J(sources),
         list({UUID(x["item_id"]) for x in sources}), J([_pending(t) for t in targets])))
    touch(conn, "knowledge_draft", b.id, 1)
    return _json(conn, b.id)


def _pending(t: str) -> dict:
    return {"target": t, "status": "pending", "external_ref": None, "written_at": None, "error": None}


def _check(d: dict, base: int) -> None:
    if d["version"] != base:
        raise ApiError(409, "version_conflict", "草稿已有新的修改，请重新核对。", {
            "fields": ["draft"], "conflict_ids": [], "current": None})


def _sources_alive(conn, d: dict) -> None:
    n = conn.execute("SELECT count(*) n FROM items WHERE id = ANY(%s) AND deleted_at IS NULL", (d["source_item_ids"],)).fetchone()["n"]
    if n != len(d["source_item_ids"]):
        raise invalid_state("来源记录已删除，不能再写入知识库。")


def patch(conn, draft_id, b: m.DraftPatch) -> dict:
    d = draft_row(conn, draft_id)
    _check(d, b.base_version)
    if d["status"] in ("writing", "withdrawing", "cancelled"):
        raise invalid_state("当前状态不能修改草稿。")
    targets = list(dict.fromkeys(b.targets)) if b.targets else d["targets"]
    kept = {w["target"]: w for w in d["writes"]}
    if any(w["status"] == "written" and t not in targets for t, w in kept.items()):
        raise invalid_state("已写入的目标需先撤回再移除。")
    writes = [kept.get(t) or _pending(t) for t in targets]
    conn.execute("UPDATE knowledge_drafts SET title = %s, text = %s, targets = %s, writes = %s, status = 'draft', "
                 "version = version + 1, updated_at = now() WHERE id = %s",
                 (clean(b.title or d["title"]), clean(b.text or d["text"]), targets, J(writes), draft_id))
    touch(conn, "knowledge_draft", draft_id, d["version"] + 1)
    return _json(conn, draft_id)


def confirm(conn, draft_id, b: m.ConfirmIn, live: list[dict]) -> dict:
    d = draft_row(conn, draft_id)
    _check(d, b.base_version)
    if d["status"] != "draft":
        raise invalid_state("只有待确认的草稿可以写入。")
    _sources_alive(conn, d)
    for p in live:
        if p["error"]:
            raise ApiError(503, "capability_unavailable", p["error"]["message"], {"capability": p["target"]})
        if b.content_hashes.get(p["target"]) != p["content_hash"]:
            raise ApiError(409, "version_conflict", "目标内容在预览后有变化，请重新核对。", {
                "fields": [p["target"]], "conflict_ids": [], "current": {**_json(conn, draft_id), "previews": live}})
    writes = [{**w, "status": "pending", "error": None} for w in d["writes"]]
    conn.execute("UPDATE knowledge_drafts SET status = 'writing', confirmed_hashes = %s, writes = %s, "
                 "version = version + 1, updated_at = now() WHERE id = %s",
                 (J({p["target"]: p["content_hash"] for p in live}), J(writes), draft_id))
    enqueue(conn, "knowledge_write", entity_id=draft_id)
    touch(conn, "knowledge_draft", draft_id, d["version"] + 1)
    return _json(conn, draft_id)


def cancel_draft(conn, draft_id) -> dict:
    d = draft_row(conn, draft_id)
    if d["status"] == "cancelled":
        return _json(conn, draft_id)
    if d["status"] not in ("draft", "failed") or any(w["external_ref"] for w in d["writes"]):
        raise invalid_state("已写入的内容请使用撤回。")
    conn.execute("UPDATE knowledge_drafts SET status = 'cancelled', version = version + 1, updated_at = now() "
                 "WHERE id = %s", (draft_id,))
    touch(conn, "knowledge_draft", draft_id, d["version"] + 1)
    return _json(conn, draft_id)


def retry(conn, draft_id) -> dict:
    d = draft_row(conn, draft_id)
    if d["status"] not in ("failed", "partial"):
        raise invalid_state("没有需要重试的写入。")
    ws = d["writes"]
    # 上次失败的是撤回，就继续撤回，不能把已撤回的笔记写回去
    if any(w["status"] == "withdrawn" or (w["status"] in ("written", "pending") and w["error"]) for w in ws) or \
            not any(w["status"] in ("failed", "pending") for w in ws):
        return request_withdraw(conn, d)
    _sources_alive(conn, d)
    conn.execute("UPDATE knowledge_drafts SET status = 'writing', updated_at = now() WHERE id = %s", (draft_id,))
    enqueue(conn, "knowledge_write", entity_id=draft_id)
    touch(conn, "knowledge_draft", draft_id, d["version"])
    return _json(conn, draft_id)


def request_withdraw(conn, d: dict) -> dict:
    if d["status"] == "withdrawing":
        return _json(conn, d["id"])
    if d["status"] == "writing":
        cancel(conn, kind="knowledge_write", entity_id=d["id"])
    elif not any(w["status"] in ("written", "conflict") or (w["status"] == "pending" and w["error"]) for w in d["writes"]):
        raise invalid_state("没有已写入的外部副本。")
    conn.execute("UPDATE knowledge_drafts SET status = 'withdrawing', version = version + 1, updated_at = now() "
                 "WHERE id = %s", (d["id"],))
    enqueue(conn, "knowledge_withdraw", entity_id=d["id"], max_attempts=5)
    touch(conn, "knowledge_draft", d["id"], d["version"] + 1)
    return _json(conn, d["id"])


# ---------- 后台 ----------
def _save(job: dict, draft_id, w: dict, file_hash: str | None = None) -> None:
    with write() as conn:
        fence(conn, job)
        d = draft_row(conn, draft_id)
        writes = [w if x["target"] == w["target"] else x for x in d["writes"]]
        hashes = d["file_hashes"] | ({w["target"]: file_hash} if file_hash else {})
        conn.execute("UPDATE knowledge_drafts SET writes = %s, file_hashes = %s, updated_at = now() WHERE id = %s",
                     (J(writes), J(hashes), draft_id))
        touch(conn, "knowledge_draft", draft_id, d["version"])


def run_write(job: dict) -> None:
    did = job["entity_id"]
    with tx() as conn:
        d = draft_row(conn, did)
    transient = None
    for w in d["writes"]:
        if w["status"] == "written":
            continue
        t = target(w["target"])
        try:
            if why := t.reason():
                raise TargetError("target_unavailable", why, retryable=True)
            rel, before = _locate(t, d)
            after = render(d)
            if before is None or t.norm(before) != t.norm(after):  # 相同说明上次已写成功但未来得及记录
                if digest([before, after]) != d["confirmed_hashes"].get(w["target"]):
                    raise Conflict
                with write() as conn:  # 写外部文件前再确认没有被取消
                    fence(conn, job)
                t.write(rel, after, before)
            stored = t.read(rel)
            if stored is None or t.norm(stored) != t.norm(after):
                raise TargetError("verify_failed", "写入后核对不一致，请重试。", retryable=True)
            _save(job, did, {**w, "status": "written", "external_ref": rel, "written_at": iso(now()), "error": None},
                  digest(t.norm(stored)))
        except Conflict:
            _save(job, did, {**w, "status": "conflict", "error": {
                "code": "target_changed", "message": "目标笔记在确认后被修改，未覆盖，请重新核对。", "retryable": False}})
        except (TargetError, OSError) as e:
            err = e if isinstance(e, TargetError) else TargetError("target_error", "写入目标位置失败。", retryable=True)
            _save(job, did, {**w, "status": "failed", "error": err.info()})
            transient = err if err.retryable else transient
    if transient and job["attempts"] < job["max_attempts"]:
        raise transient
    settle(job, did)


def settle(job: dict, did) -> None:
    with write() as conn:
        fence(conn, job)
        d = draft_row(conn, did)
        states = {w["status"] for w in d["writes"]}
        if job["kind"] == "knowledge_withdraw":
            status = "withdrawn" if states <= {"withdrawn", "pending"} else "partial"
        elif states == {"written"}:
            status = "synced"
        elif "conflict" in states and "failed" not in states:
            status = "draft"  # 重新预览并确认
        else:
            status = "partial" if "written" in states else "failed"
        conn.execute("UPDATE knowledge_drafts SET status = %s, updated_at = now() WHERE id = %s", (status, did))
        finish(conn, job)
        touch(conn, "knowledge_draft", did, d["version"])


def run_withdraw(job: dict) -> None:
    did = job["entity_id"]
    with tx() as conn:
        d = draft_row(conn, did)
    transient = None
    for w in d["writes"]:
        if w["status"] == "withdrawn":
            continue
        t = target(w["target"])
        try:
            if why := t.reason():
                raise TargetError("target_unavailable", why, retryable=True)
            rel, cur = (w["external_ref"], t.read(w["external_ref"])) if w["external_ref"] else _locate(t, d)
            if cur is not None:
                known = d["file_hashes"].get(w["target"])
                if digest(t.norm(cur)) not in (known, digest(t.norm(render(d)))):
                    raise Conflict
                with write() as conn:  # 租约可能已过期，删除外部文件前再确认
                    fence(conn, job)
                t.delete(rel, cur)
            _save(job, did, {**w, "status": "withdrawn", "error": None})
        except Conflict:
            _save(job, did, {**w, "status": "conflict", "error": {
                "code": "target_changed", "message": "外部副本已被修改，为避免误删已保留，请手动处理。", "retryable": False}})
        except (TargetError, OSError) as e:
            err = e if isinstance(e, TargetError) else TargetError("target_error", "移除外部副本失败。", retryable=True)
            _save(job, did, {**w, "error": err.info()})
            transient = err
    if transient and job["attempts"] < job["max_attempts"]:
        raise transient
    settle(job, did)


def lookup(q: str, limit: int) -> dict:
    results, missing = [], []
    for name in LABELS:
        t = target(name)
        why = t.reason()
        if not why:
            try:
                results += t.search(q, limit)
                continue
            except (TargetError, OSError, FileNotFoundError, Conflict) as e:
                why = e.message if isinstance(e, TargetError) else "来源暂时不可用。"
        missing.append({"target": name, "reason": why})
    return {"results": results[:limit * 2], "unavailable": missing}
