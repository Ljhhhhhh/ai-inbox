"""条目、附件、冲突、待办与提醒的业务规则。每个函数都在调用方的写事务内运行。"""
import hashlib
import os
from datetime import timedelta
from pathlib import Path
from uuid import UUID, uuid4

from . import consent, quota
from . import models as m
from .config import get_settings
from .db import J, data_root, multi
from .errors import ApiError, invalid_state, not_found, validation
from .jobs import cancel, enqueue
from .store import item_json, reindex, reminder_json, touch, touch_item
from .timeparse import analyze_voice, looks_like_task, parse_time, task_title
from .urls import canonicalize, find_url, source_kind
from .util import clean, clip, iso, now

MAX_CHUNK = 8 * 1024 * 1024
IDLE = {"stage": None, "state": "idle", "attempts": 0, "next_retry_at": None, "error": None}
NO_EXTRACT = {"state": "not_applicable", "coverage": "none", "snapshot_id": None, "manual": False, "message": None,
              "error_code": None}
GONE = "这条记录已删除。"


def get_item(conn, item_id, *, trashed: bool = False) -> dict:
    row = conn.execute("SELECT * FROM items WHERE id = %s", (item_id,)).fetchone()
    if row and (trashed or row["deleted_at"] is None):
        return row
    if row or conn.execute("SELECT 1 FROM changes WHERE entity_type = 'item' AND entity_id = %s AND op = 'delete'",
                           (item_id,)).fetchone():
        raise ApiError(410, "item_deleted", GONE)
    raise not_found()


def set_processing(conn, item_id, stage: str | None, state: str, attempts: int = 0, next_retry_at: str | None = None,
                   error: dict | None = None) -> None:
    conn.execute("UPDATE items SET processing = %s WHERE id = %s", (J(
        {"stage": stage, "state": state, "attempts": attempts, "next_retry_at": next_retry_at, "error": error}), item_id))


def require_processing(item: dict) -> None:
    if item["storage_only"]:
        raise ApiError(403, "processing_blocked", "这条记录只存储，未授权后台处理。")


def start_stage(conn, item_id, stage: str) -> None:
    require_processing(get_item(conn, item_id))
    for k in ("transcribe", "extract", "analyze"):
        cancel(conn, kind=k, entity_id=item_id)
    if enqueue(conn, stage, item_id=item_id, entity_id=item_id):
        set_processing(conn, item_id, stage, "queued")


def candidate_key(text: str, remind_at: str | None) -> str:
    return f"{clean(text)[:60]}|{remind_at or ''}"


def new_task(text: str, at, tz: str) -> dict:
    c = parse_time(text, at, tz)
    return {"status": "open", "completed_at": None, "candidate": c and {
        "remind_at": iso(c.at), "timezone": tz, "source_text": c.source_text, "needs_confirmation": True,
        "explanation": c.explanation}}


def classify(text: str, at, tz: str) -> tuple[str, str, dict | None]:
    """返回类型、自动标题、待办信息。"""
    c = parse_time(text, at, tz)
    if looks_like_task(text, c is not None):
        return "task", clip(task_title(text, c.source_text if c else None), 60), new_task(text, at, tz)
    first = next((ln for ln in text.splitlines() if ln.strip()), "")
    return "idea", clip(first, 60), None


def classify_voice(text: str, at, tz: str, *, dismissed_key: str | None = None) -> tuple[str, str, dict | None, int]:
    """语音转写专用分类：返回 (类型, 标题, task, multiple_count)。尊重已拒绝的提醒建议。"""
    va = analyze_voice(text, at, tz)
    if va.multiple_count >= 2:
        return "idea", clip(va.title, 60), None, va.multiple_count
    if va.negated_reminder:
        return "idea", clip(va.title, 60), None, 0
    if va.is_task:
        cand_dict = None
        if va.candidate:
            rem_iso = iso(va.candidate.at)
            key = candidate_key(text, rem_iso)
            if key != dismissed_key:
                cand_dict = {
                    "remind_at": rem_iso, "timezone": tz, "source_text": va.candidate.source_text,
                    "needs_confirmation": True, "explanation": va.candidate.explanation,
                }
        task = {
            "status": "open",
            "completed_at": None,
            "candidate": cand_dict,
            "deadline_note": va.deadline_note,
            "dismissed_candidate_key": dismissed_key,
            "ambiguous_source": va.ambiguous_source,
            "ambiguous_times": va.ambiguous_times,
            "multiple_count": 0,
        }
        return "task", clip(va.title, 60), task, 0
    first = next((ln for ln in text.splitlines() if ln.strip()), "")
    return "idea", clip(first, 60), None, 0


# ---------- 收录 ----------
def capture(conn, body: m.ItemIn, device_id, *, from_agent: bool = False, require_protection: bool = False) -> tuple[int, dict]:
    """from_agent：Agent 存入的内容常带链接，原样保存，不识别网址，因此也不抓取、不提炼、不并入已有文章。"""
    storage_only = body.processing_policy == "storage_only_v1"
    if storage_only and body.processing_scope:
        raise validation("processing_scope", "仅存储的记录不能同时授权处理。")
    if (require_protection and not storage_only and not body.processing_scope) or (storage_only and body.capture_mode != "save_only"):
        raise ApiError(403, "processing_blocked", "此收录仅支持按仅存储策略保存。")
    exists = conn.execute("SELECT deleted_at, storage_only FROM items WHERE id = %s", (body.id,)).fetchone()
    if storage_only and exists and not exists["storage_only"]:
        raise ApiError(409, "processing_blocked", "该标识已属于未受仅存储保护的记录。")
    if exists and exists["deleted_at"] is None:
        return 200, {"result": "exists", "item": item_json(conn, body.id), "merged_from": None}
    tomb = conn.execute("SELECT op, merged_into FROM changes WHERE entity_type = 'item' AND entity_id = %s",
                        (body.id,)).fetchone()
    if tomb and tomb["merged_into"]:
        target = get_item(conn, tomb["merged_into"])
        if storage_only and not target["storage_only"]:
            raise ApiError(409, "processing_blocked", "已有记录不具备仅存储保护。")
        return 200, {"result": "duplicate", "item": item_json(conn, target["id"]), "merged_from": str(body.id)}
    if exists or (tomb and tomb["op"] == "delete"):
        raise ApiError(410, "item_deleted", GONE)

    text = clean(body.text)
    url = None if from_agent else (body.url or "").strip() or find_url(text)
    if url and not url.lower().startswith(("http://", "https://")):
        raise validation("url", "只支持 http 或 https 链接。")
    if not (text.strip() or url or body.attachments):
        raise validation("text", "请输入文字、链接或附件。")
    for a in body.attachments:
        if a.byte_size > get_settings().max_attachment_bytes:
            raise ApiError(413, "payload_too_large", "附件超过大小上限。")
        if conn.execute("SELECT 1 FROM attachments WHERE id = %s", (a.id,)).fetchone():
            raise validation("attachments", "附件 ID 已被使用。")
    if len({a.id for a in body.attachments}) != len(body.attachments):
        raise validation("attachments", "附件 ID 重复。")

    canonical = None
    if url:
        try:
            canonical = canonicalize(url)
        except ValueError:
            raise validation("url", "链接格式无效。") from None
        # 只有纯链接收录才并入已有条目，带附件或明确选择其他类型时单独保存
        if not body.allow_duplicate and not body.attachments and body.type in (None, "article"):
            dup = conn.execute("SELECT id FROM items WHERE canonical_url = %s AND deleted_at IS NULL "
                               "AND type = 'article' AND storage_only = %s AND processing_scope IS NOT DISTINCT FROM %s ORDER BY created_at LIMIT 1",
                               (canonical, storage_only, body.processing_scope)).fetchone()
            if dup:
                return 200, _merge_duplicate(conn, dup["id"], body, text, url, device_id)

    audio = any(a.kind == "audio" for a in body.attachments)
    images_only = bool(body.attachments) and all(a.kind == "image" for a in body.attachments)
    kind = source_kind(url) if url else "voice" if audio else "image" if images_only else "file" if body.attachments else "text"
    if audio:  # Mac 在本机转写后带着文字提交，同样按口语规则认
        auto_type, auto_title, task, _ = classify_voice(text, body.captured_at, body.timezone)
    else:
        auto_type, auto_title, task = classify(text, body.captured_at, body.timezone)
    if url:
        auto_type, task = "article", None
        auto_title = clip(text.replace(url, "").strip(), 80) or clip(canonical.split("//", 1)[1], 80)
    elif not text.strip():
        default_title = "语音记录" if audio else "图片记录" if images_only else clip(body.attachments[0].filename, 60)
        auto_type, auto_title, task = "idea", default_title, None
    typ = body.type or auto_type
    if typ == "task" and not task:
        task = new_task(text, body.captured_at, body.timezone)
    elif typ != "task":
        task = None
    extraction = {**NO_EXTRACT, "state": "pending"} if url and not storage_only else NO_EXTRACT
    transcription = None
    if audio and storage_only:
        transcription = {"state": "unavailable", "text": None, "language": None, "provider": None,
                         "error": {"code": "processing_blocked", "message": "这条记录只存储，录音未转写。", "retryable": False}}
    elif audio:
        ok = get_settings().stt_provider != "none"
        transcription = {"state": "pending" if ok else "unavailable", "text": None, "language": None, "provider": None,
                         "error": None if ok else {"code": "capability_unavailable",
                                                   "message": "服务器未配置语音转写，可手动填写文字。", "retryable": False}}
    conn.execute(
        """INSERT INTO items (id, type, type_source, title, title_source, raw_text, body_text, note, capture_mode,
             source_kind, url, canonical_url, extraction, transcription, task, captured_at, timezone,
             created_by_device_id, capture_context_item_id, storage_only, processing_scope)
           VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
        (body.id, typ, "user" if body.type else "auto", clean(body.title or "") or auto_title,
         "user" if body.title else "auto", text, text, clean(body.note), body.capture_mode, kind, url, canonical,
         J(extraction), J(transcription) if transcription else None, J(task) if task else None, body.captured_at,
         body.timezone, device_id, body.capture_context_item_id, storage_only, body.processing_scope))
    for a in body.attachments:
        ext_state = "pending" if a.kind in ("image", "file") and not storage_only else "not_applicable"
        conn.execute("INSERT INTO attachments (id, item_id, kind, filename, mime_type, byte_size, sha256, duration_ms, extract_state) "
                     "VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s)",
                     (a.id, body.id, a.kind, clean(a.filename), a.mime_type, a.byte_size, a.sha256.lower(),
                      a.duration_ms, ext_state))
    has_rich = any(a.kind in ("image", "file") for a in body.attachments)
    if url and not storage_only:
        start_stage(conn, body.id, "extract")
    elif body.capture_mode == "think" and text.strip() and not has_rich and not consent.held(conn, "reply", body.id):
        from .conversation import start_think
        start_think(conn, body.id)
    reindex(conn, body.id)
    touch_item(conn, body.id)
    return 201, {"result": "created", "item": item_json(conn, body.id), "merged_from": None}


def _merge_duplicate(conn, target_id, body: m.ItemIn, text: str, url: str, device_id) -> dict:
    extra = "\n".join(t for t in (text.replace(url, "").strip(), clean(body.note).strip()) if t)
    if extra:
        conn.execute("UPDATE items SET capture_notes = capture_notes || %s WHERE id = %s", (J([{
            "id": str(uuid4()), "text": extra, "captured_at": iso(body.captured_at), "device_id": str(device_id)}]),
            target_id))
        reindex(conn, target_id)
    touch_item(conn, target_id)
    touch(conn, "item", body.id, 0, "delete", merged_into=target_id)
    return {"result": "duplicate", "item": item_json(conn, target_id), "merged_from": str(body.id)}


# ---------- 修改与冲突 ----------
LAST_WRITE_WINS = {"bookmarked", "read", "read_paragraph_id"}
NULLABLE = {"read_paragraph_id"}


def bump(conn, item: dict, fields: list[str]) -> None:
    v = item["version"] + 1
    conn.execute("UPDATE items SET version = %s, field_versions = field_versions || %s WHERE id = %s",
                 (v, J({f: v for f in fields}), item["id"]))


def check_version(item: dict, base: int) -> None:
    if base > item["version"]:
        raise validation("base_version", "base_version 高于服务端版本。")


def require_agreed(item: dict, agreed_scope: str | None, what: str) -> None:
    """ios 写内容到会被处理的记录：须带与当前一致的授权范围。"""
    if item["storage_only"] or item["processing_scope"]:
        return
    if not agreed_scope:
        raise ApiError(403, "processing_blocked", f"该记录未受仅存储保护，{what}保留在本机。")
    consent.require_current(agreed_scope, True)


def patch(conn, item_id: UUID, body: m.ItemPatch, device_id, op_id, *, require_protection=False,
          agreed_scope: str | None = None) -> dict:
    item = get_item(conn, item_id)
    if require_protection and body.model_fields_set & {"body_text", "note", "title"}:
        require_agreed(item, agreed_scope, "新的正文")
    check_version(item, body.base_version)
    changes = {}
    for f in body.model_fields_set - {"base_version"}:
        v = getattr(body, f)
        if v is None and f not in NULLABLE:
            raise validation(f, "不能为 null，不修改时请省略该字段。")
        v = clean(v) if isinstance(v, str) else v
        if v != item[f]:
            changes[f] = v
    stale = [f for f in changes if f not in LAST_WRITE_WINS
             and item["field_versions"].get(f, 1) > body.base_version]
    if stale:
        ids = []
        for f in changes:  # 整次修改都不生效，没有冲突的长文本也要留副本，不丢字
            if f in ("body_text", "note"):
                row = conn.execute(
                    """INSERT INTO item_conflicts (item_id, operation_id, field, text, base_version, device_id)
                       VALUES (%s,%s,%s,%s,%s,%s) ON CONFLICT (item_id, operation_id, field)
                       DO UPDATE SET text = item_conflicts.text RETURNING id""",
                    (item_id, op_id, f, changes[f], body.base_version, device_id)).fetchone()
                ids.append(str(row["id"]))
        if ids:
            touch_item(conn, item_id)
        raise ApiError(409, "version_conflict", "这条记录已在另一台设备上修改。",
                       {"fields": sorted(stale), "conflict_ids": ids, "current": item_json(conn, item_id)},
                       commit=bool(ids))
    if "body_text" in body.model_fields_set:
        # 提交正文就算用户定稿，与现值相同也一样（例如主动留空），之后的转写不再填入。内容没变所以版本不变
        conn.execute("UPDATE items SET body_edited = true WHERE id = %s", (item_id,))
    if not changes:
        if "body_text" in body.model_fields_set:
            drop_transcript_derivations(conn, item_id)
        return item_json(conn, item_id)
    sets = dict(changes)
    if "type" in changes:
        sets["type_source"] = "user"
        if changes["type"] == "task":
            sets["task"] = J(new_task(changes.get("body_text", item["body_text"]), item["captured_at"], item["timezone"]))
        elif item["type"] == "task":
            sets["task"] = None
            stop_reminder(conn, item_id, "cancelled", device_id)
    if "title" in changes:
        sets["title_source"] = "user"
    if "archived" in changes:
        sets["archived_at"] = now() if changes["archived"] else None
    cols = ", ".join(f"{k} = %s" for k in sets)  # 键名来自模型字段，不含外部输入
    conn.execute(f"UPDATE items SET {cols} WHERE id = %s", (*sets.values(), item_id))
    bump(conn, item, list(changes))
    if changes.keys() & {"title", "body_text", "note"}:
        reindex(conn, item_id)
    if "title" in changes:
        r = conn.execute("SELECT id, version FROM reminders WHERE item_id = %s", (item_id,)).fetchone()
        if r:
            touch(conn, "reminder", r["id"], r["version"])
    if "body_text" in changes:
        from .voice_followup import invalidate_source_proposals
        invalidate_source_proposals(conn, item_id, "来源正文已修改")
        drop_transcript_derivations(conn, item_id)
    touch_item(conn, item_id)
    return item_json(conn, item_id)


def drop_transcript_derivations(conn, item_id) -> None:
    """用户清空了转写填入的正文，撤回仅由这段转写自动推出的内容。可重复执行。

    用户定下的标题和类型、确认过的提醒、处理过的待办、参与过的对话保持原样。这些属于服务端结果，不增加版本。
    """
    it = get_item(conn, item_id)
    heard = (it["transcription"] or {}).get("text")
    if not heard or it["body_text"].strip() or it["raw_text"].strip():
        return
    settled = (it["task"] or {}).get("status", "open") != "open" or conn.execute(
        "SELECT 1 FROM reminders WHERE item_id = %s", (item_id,)).fetchone()
    if not settled:
        snap = conn.execute("SELECT title FROM snapshots WHERE id = %s", (it["extraction"]["snapshot_id"],)).fetchone()
        said = classify(heard, it["captured_at"], it["timezone"])[1]
        vsaid = classify_voice(heard, it["captured_at"], it["timezone"])[1]
        # 有链接或正文快照时，标题可能来自网页或补录，只撤回与转写推出的一致的那种
        if it["title_source"] == "auto" and (not (it["url"] or snap) or it["title"] in (said, vsaid)):
            title = (snap and snap["title"] != said and snap["title"]) or (
                clip(it["canonical_url"].split("//", 1)[1], 80) if it["url"] else "语音记录")
            conn.execute("UPDATE items SET title = %s WHERE id = %s", (title, item_id))
        if it["type_source"] == "auto":
            conn.execute("UPDATE items SET type = %s, task = NULL WHERE id = %s",
                         ("article" if it["url"] else "idea", item_id))
        elif (it["task"] or {}).get("candidate"):
            conn.execute("UPDATE items SET task = %s WHERE id = %s", (J({**it["task"], "candidate": None}), item_id))
    # 转写后自动发起、用户还没有参与的主动思考
    if it["capture_mode"] == "think" and not conn.execute(
            "SELECT 1 FROM messages WHERE item_id = %s AND role = 'user'", (item_id,)).fetchone():
        for r in conn.execute("DELETE FROM messages WHERE item_id = %s AND skill_id = 'think' AND reply_to IS NULL "
                              "RETURNING id", (item_id,)).fetchall():
            cancel(conn, kind="reply", entity_id=r["id"])
            touch(conn, "message", r["id"], 0, "delete")
    # 回顾卡片摘录了正文和时间表达，仍然成立的下次按现有内容重新生成
    from .voice_followup import invalidate_source_proposals
    invalidate_source_proposals(conn, item_id, "来源正文已清空")
    conn.execute("DELETE FROM review_cards WHERE %s = ANY(item_ids) AND status <> 'dismissed'", (item_id,))
    reindex(conn, item_id)
    touch_item(conn, item_id)


def resolve(conn, item_id, conflict_id, body: m.ResolveIn, *, require_protection=False,
            agreed_scope: str | None = None) -> dict:
    item = get_item(conn, item_id)
    if require_protection and body.choice == "merged":
        require_agreed(item, agreed_scope, "合并文字")
    c = conn.execute("SELECT * FROM item_conflicts WHERE id = %s AND item_id = %s", (conflict_id, item_id)).fetchone()
    if not c:
        raise not_found("冲突副本")
    if body.choice == "merged" and body.text is None:
        raise validation("text", "合并时需要提供文本。")
    if body.choice != "keep_current":
        f = c["field"]
        if item["field_versions"].get(f, 1) > body.base_version:
            raise ApiError(409, "version_conflict", "内容又有新的修改，请重新核对。",
                           {"fields": [f], "conflict_ids": [str(c["id"])], "current": item_json(conn, item_id)})
        text = c["text"] if body.choice == "use_copy" else clean(body.text)
        conn.execute(f"UPDATE items SET {f} = %s{', body_edited = true' if f == 'body_text' else ''} WHERE id = %s",
                     (text, item_id))
        bump(conn, item, [f])
        reindex(conn, item_id)
        if f == "body_text":
            drop_transcript_derivations(conn, item_id)
    conn.execute("DELETE FROM item_conflicts WHERE id = %s", (conflict_id,))
    touch_item(conn, item_id)
    return item_json(conn, item_id)


# ---------- 处理 ----------
def has_original(conn, item: dict) -> bool:
    sid = item["extraction"]["snapshot_id"]
    return bool(sid and conn.execute("SELECT 1 FROM snapshots WHERE id = %s AND paragraphs <> '[]'::jsonb",
                                     (sid,)).fetchone())


def make_snapshot(conn, item_id, *, title, author, site_name, url, coverage, note, manual, paragraphs) -> str:
    from .util import digest
    h = digest([p["text"] for p in paragraphs])
    same = conn.execute("SELECT id FROM snapshots WHERE item_id = %s AND content_hash = %s AND coverage = %s "
                        "AND manual = %s", (item_id, h, coverage, manual)).fetchone()
    if same:  # 相同正文的旧快照已丢弃正文，提炼前重新放回
        conn.execute("UPDATE snapshots SET paragraphs = %s WHERE id = %s", (J(paragraphs), same["id"]))
        return str(same["id"])
    return str(conn.execute(
        """INSERT INTO snapshots (item_id, title, author, site_name, url, coverage, coverage_note, manual, content_hash,
             paragraphs) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s) RETURNING id""",
        (item_id, title, author, site_name, url, coverage, note, manual, h, J(paragraphs))).fetchone()["id"])


def manual_content(conn, item_id, body: m.ManualContentIn) -> dict:
    from .extract import paragraphs_from_text
    item = get_item(conn, item_id)
    paras = paragraphs_from_text(clean(body.text))
    if not paras:
        raise validation("text", "正文为空。")
    note = None if body.coverage == "full" else "由你补充的部分正文。"
    sid = make_snapshot(conn, item_id, title=body.title or item["title"], author=item["author"],
                        site_name=item["site_name"], url=item["url"], coverage=body.coverage, note=note, manual=True,
                        paragraphs=paras)
    ext = {"state": "succeeded" if body.coverage == "full" else "partial", "coverage": body.coverage,
           "snapshot_id": sid, "manual": True, "message": note, "error_code": None}
    conn.execute("UPDATE items SET extraction = %s, analysis = NULL WHERE id = %s", (J(ext), item_id))
    if body.title and item["title_source"] == "auto":
        conn.execute("UPDATE items SET title = %s WHERE id = %s", (clean(body.title), item_id))
    start_stage(conn, item_id, "analyze")
    reindex(conn, item_id)
    touch_item(conn, item_id)
    return item_json(conn, item_id)


def reprocess(conn, item_id, stage: str, *, require_protection=False, agreed_scope: str | None = None) -> dict:
    item = get_item(conn, item_id)
    if require_protection:
        require_agreed(item, agreed_scope, "重新处理请求")
    if stage == "analyze" and multi():
        require_processing(item)
        # 条目附件没有单独的重试入口：超额或服务暂时不可用的在这里一起重跑
        again = conn.execute(
            "UPDATE attachments SET extract_state = 'pending', extract_error = NULL WHERE item_id = %s AND message_id IS NULL "
            "AND extract_state IN ('failed', 'unavailable') AND extract_error->>'code' = ANY(%s) RETURNING id",
            (item_id, list(quota.RETRY_ATTACHMENT))).fetchall()
        for a in again:
            enqueue(conn, "extract_attachment", item_id=item_id, entity_id=a["id"])
        if again:
            touch_item(conn, item_id)
            if not has_original(conn, item):  # 没有正文要提炼，只重跑附件
                return item_json(conn, item_id)
    if stage == "extract":
        if not item["url"]:
            raise invalid_state("这条记录没有链接。")
        if item["extraction"]["state"] == "failed":
            conn.execute("UPDATE items SET extraction = %s WHERE id = %s",
                         (J({**NO_EXTRACT, "state": "pending"}), item_id))
    elif stage == "analyze" and not item["extraction"]["snapshot_id"]:
        raise invalid_state("还没有可用的正文，先重试提取或补充正文。")
    elif stage == "analyze" and not has_original(conn, item):
        # 原文提炼后即丢弃，重新提炼需要重新取得正文
        if not item["url"] or item["extraction"]["manual"]:
            raise invalid_state("原文不保存，重新提炼需要再次补充正文。")
        stage = "extract"
    elif stage == "transcribe":
        if get_settings().stt_provider == "none":
            raise ApiError(503, "capability_unavailable", "服务器未配置语音转写。", {"capability": "transcription"})
        if not conn.execute("SELECT 1 FROM attachments WHERE item_id = %s AND kind = 'audio' AND state = 'ready'",
                            (item_id,)).fetchone():
            raise invalid_state("录音尚未上传完成。")
        conn.execute("UPDATE items SET transcription = %s WHERE id = %s", (J(
            {**(item["transcription"] or {"text": None, "language": None, "provider": None}), "state": "pending",
             "error": None}), item_id))
    start_stage(conn, item_id, stage)
    touch_item(conn, item_id)
    return item_json(conn, item_id)


def cancel_processing(conn, item_id) -> dict:
    item = get_item(conn, item_id)
    n = sum(cancel(conn, kind=k, entity_id=item_id) for k in ("transcribe", "extract", "analyze"))
    if n:
        p = item["processing"]
        err = {"code": "cancelled", "message": "处理已取消，可以重试。", "retryable": True}
        set_processing(conn, item_id, p["stage"], "cancelled", p["attempts"])
        if item["extraction"]["state"] == "pending":
            conn.execute("UPDATE items SET extraction = %s WHERE id = %s", (J(
                {**NO_EXTRACT, "state": "failed", "message": err["message"], "error_code": "cancelled"}), item_id))
        if (item["transcription"] or {}).get("state") == "pending" and p["stage"] == "transcribe":
            conn.execute("UPDATE items SET transcription = %s WHERE id = %s",
                         (J({**item["transcription"], "state": "failed", "error": err}), item_id))
        touch_item(conn, item_id)
    return item_json(conn, item_id)


def consent_processing(conn, item_id, value: str) -> dict:
    """用户对单条记录主动要求处理：解除仅存储保护或更新同意范围，并补排尚未完成的处理。"""
    consent.require_current(value, True)
    item = get_item(conn, item_id)
    if not item["storage_only"] and item["processing_scope"] == value:
        return item_json(conn, item_id)
    conn.execute("UPDATE items SET storage_only = false, processing_scope = %s WHERE id = %s", (value, item_id))
    stt = get_settings().stt_provider != "none"
    files = conn.execute("SELECT * FROM attachments WHERE item_id = %s AND message_id IS NULL", (item_id,)).fetchall()
    for a in files:
        if a["kind"] in ("image", "file") and a["extract_state"] != "succeeded":
            conn.execute("UPDATE attachments SET extract_state = 'pending', extract_error = NULL WHERE id = %s", (a["id"],))
            if a["state"] == "ready":
                enqueue(conn, "extract_attachment", item_id=item_id, entity_id=a["id"])
    audio = [a for a in files if a["kind"] == "audio"]
    untranscribed = audio and (item["transcription"] or {}).get("state") != "succeeded"
    if untranscribed:
        conn.execute("UPDATE items SET transcription = %s WHERE id = %s", (J(
            {"state": "pending" if stt else "unavailable", "text": None, "language": None, "provider": None,
             "error": None}), item_id))
    if item["url"] and item["extraction"]["state"] not in ("succeeded", "partial"):
        conn.execute("UPDATE items SET extraction = %s WHERE id = %s", (J({**NO_EXTRACT, "state": "pending"}), item_id))
        start_stage(conn, item_id, "extract")
    elif untranscribed and stt and any(a["state"] == "ready" for a in audio):
        start_stage(conn, item_id, "transcribe")
    elif item["extraction"]["snapshot_id"] and not item["analysis"] and has_original(conn, item):
        start_stage(conn, item_id, "analyze")
    reindex(conn, item_id)
    touch_item(conn, item_id)
    return item_json(conn, item_id)


# ---------- 附件 ----------
def blob_path(attachment_id) -> Path:
    s = str(UUID(str(attachment_id)))
    return data_root() / "attachments" / s[:2] / s


def thumb_path(attachment_id, max_px: int = 480) -> Path:
    s = str(UUID(str(attachment_id)))
    return data_root() / "thumbnails" / s[:2] / f"{s}_{max_px}.jpg"


def get_attachment(conn, attachment_id) -> dict:
    a = conn.execute("SELECT * FROM attachments WHERE id = %s", (attachment_id,)).fetchone()
    if not a:
        raise not_found("附件")
    get_item(conn, a["item_id"])
    return a


def append_chunk(conn, attachment_id, offset: int, data: bytes) -> dict:
    a = get_attachment(conn, attachment_id)
    protected = get_item(conn, a["item_id"])["storage_only"]
    if a["state"] == "ready" and offset + len(data) <= a["byte_size"]:
        return a  # 最后一块的响应丢失后重发
    if offset != a["uploaded_bytes"]:
        raise ApiError(409, "offset_mismatch", "续传位置不一致。", {"uploaded_bytes": a["uploaded_bytes"]})
    if not data or offset + len(data) > a["byte_size"]:
        raise ApiError(413, "payload_too_large", "数据长度与登记的附件大小不符。", {"byte_size": a["byte_size"]})
    if multi() and offset == 0:
        quota.check_storage(conn, a)
    path = blob_path(attachment_id)
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with open(path, "r+b" if path.exists() else "w+b") as f:
        if f.seek(0, os.SEEK_END) < offset:  # 先比较，truncate 会用零字节补足缺失部分
            conn.execute("UPDATE attachments SET uploaded_bytes = 0 WHERE id = %s", (attachment_id,))
            raise ApiError(409, "offset_mismatch", "服务端文件不完整，请从头上传。", {"uploaded_bytes": 0}, commit=True)
        f.truncate(offset)  # 清掉上次崩溃时未提交的尾部
        f.seek(offset)
        f.write(data)
        f.flush()
        os.fsync(f.fileno())
        size = offset + len(data)
        if size == a["byte_size"]:
            f.seek(0)
            if hashlib.file_digest(f, "sha256").hexdigest() != a["sha256"]:
                f.truncate(0)
                conn.execute("UPDATE attachments SET uploaded_bytes = 0 WHERE id = %s", (attachment_id,))
                touch_item(conn, a["item_id"])
                raise ApiError(422, "checksum_mismatch", "附件校验失败，请重新上传。", {"uploaded_bytes": 0}, commit=True)
    state = "ready" if size == a["byte_size"] else "pending"
    a = conn.execute("UPDATE attachments SET uploaded_bytes = %s, state = %s WHERE id = %s RETURNING *",
                     (size, state, attachment_id)).fetchone()
    if state == "ready" and protected:  # 仅存储：原件存下即完成，不排任何处理任务
        touch_item(conn, a["item_id"])
    elif state == "ready":
        if a["kind"] == "audio" and a["message_id"] is None and get_settings().stt_provider != "none":
            start_stage(conn, a["item_id"], "transcribe")
        if a["kind"] in ("image", "file") or (a["kind"] == "audio" and a["message_id"] is not None):
            enqueue(conn, "extract_attachment", item_id=a["item_id"], entity_id=a["id"])
        if a["message_id"] is not None:
            touch(conn, "message", a["message_id"])
            pending_att = conn.execute(
                "SELECT 1 FROM attachments WHERE message_id = %s AND (state <> 'ready' OR extract_state = 'pending')",
                (a["message_id"],),
            ).fetchone()
            if not pending_att:
                reply = conn.execute(
                    "SELECT id FROM messages WHERE reply_to = %s AND role = 'assistant' AND status = 'queued'",
                    (a["message_id"],),
                ).fetchone()
                if reply and not conn.execute(
                    "SELECT 1 FROM jobs WHERE kind = 'reply' AND entity_id = %s AND state IN ('queued','running')",
                    (reply["id"],),
                ).fetchone():
                    enqueue(conn, "reply", item_id=a["item_id"], entity_id=reply["id"])
        touch_item(conn, a["item_id"])
    return a


# ---------- 待办与提醒 ----------
def stop_reminder(conn, item_id, status: str, device_id) -> None:
    r = conn.execute("SELECT * FROM reminders WHERE item_id = %s", (item_id,)).fetchone()
    if not r or r["status"] not in ("scheduled", "due"):
        return
    v = r["version"] + 1
    conn.execute("UPDATE reminders SET status = %s, version = %s, history = history || %s, updated_at = now() "
                 "WHERE id = %s", (status, v, J([event(status, r["remind_at"], device_id)]), r["id"]))
    touch(conn, "reminder", r["id"], v)


def event(action: str, at, device_id) -> dict:
    return {"action": action, "remind_at": iso(at), "device_id": str(device_id) if device_id else None, "at": iso(now())}


def set_reminder(conn, item_id, body: m.ReminderIn, device_id) -> dict:
    item = get_item(conn, item_id)
    r = conn.execute("SELECT * FROM reminders WHERE item_id = %s", (item_id,)).fetchone()
    if body.base_version != (r["version"] if r else 0):
        raise ApiError(409, "version_conflict", "提醒已在另一台设备上变更。", {
            "fields": ["reminder"], "conflict_ids": [], "current": reminder_json(conn, r["id"]) if r else None})
    task = item["task"] or {"status": "open", "completed_at": None, "candidate": None}
    if task["status"] in ("done", "dropped"):
        raise invalid_state("这件事已完成或放弃，请先重新打开。")
    t = now()
    due = body.remind_at <= t
    status = "due" if due else "scheduled"
    active = r and r["status"] in ("scheduled", "due")
    ev = J([event("rescheduled" if active else "confirmed", body.remind_at, device_id)])
    if r:
        r = conn.execute(
            """UPDATE reminders SET version = version + 1, plan_version = plan_version + 1, status = %s, remind_at = %s,
                 timezone = %s, confirmed_at = %s, due_at = %s, missed = %s, history = history || %s, updated_at = %s
               WHERE id = %s RETURNING *""",
            (status, body.remind_at, body.timezone, t, t if due else None, due, ev, t, r["id"])).fetchone()
    else:
        r = conn.execute(
            """INSERT INTO reminders (item_id, version, plan_version, status, remind_at, timezone, confirmed_at, due_at,
                 missed, history) VALUES (%s,1,1,%s,%s,%s,%s,%s,%s,%s) RETURNING *""",
            (item_id, status, body.remind_at, body.timezone, t, t if due else None, due, ev)).fetchone()
    task = {**task, "status": "open", "completed_at": None, "candidate": None}
    conn.execute("UPDATE items SET task = %s WHERE id = %s", (J(task), item_id))
    conn.execute("UPDATE items SET type = 'task', type_source = 'user' WHERE id = %s", (item_id,))  # 确认后不再自动改类型
    if item["type"] != "task":
        bump(conn, item, ["type"])
    close_cards(conn, item_id, ("undated_task", "unconfirmed_task"))
    touch(conn, "reminder", r["id"], r["version"])
    touch_item(conn, item_id)
    return reminder_json(conn, r["id"])


def cancel_reminder(conn, item_id, base_version: int, device_id) -> dict:
    get_item(conn, item_id)
    r = conn.execute("SELECT * FROM reminders WHERE item_id = %s", (item_id,)).fetchone()
    if not r:
        raise not_found("提醒")
    if r["version"] != base_version:
        raise ApiError(409, "version_conflict", "提醒已在另一台设备上变更。", {
            "fields": ["reminder"], "conflict_ids": [], "current": reminder_json(conn, r["id"])})
    stop_reminder(conn, item_id, "cancelled", device_id)
    touch_item(conn, item_id)
    return reminder_json(conn, r["id"])


def dismiss_task_candidate(conn, item_id, body: m.TaskCandidateDismissIn, device_id) -> dict:
    """用户选择「不提醒了」：持久记录已拒绝的候选，不调用取消提醒，重试转写也不再重提同一建议。"""
    item = get_item(conn, item_id)
    if item["type"] != "task" or not item["task"]:
        raise invalid_state("只有待办可以拒绝提醒建议。")
    task = dict(item["task"])
    cand = task.get("candidate")
    key = body.candidate_key or (cand and candidate_key(item["body_text"] or (item["transcription"] or {}).get("text") or "", cand["remind_at"]))
    if key:
        task["dismissed_candidate_key"] = key
    task["candidate"] = None
    conn.execute("UPDATE items SET task = %s WHERE id = %s", (J(task), item_id))
    close_cards(conn, item_id, ("unconfirmed_task",))
    touch_item(conn, item_id)
    return item_json(conn, item_id)


def set_task_status(conn, item_id, status: str, device_id) -> dict:
    item = get_item(conn, item_id)
    if item["type"] != "task":
        raise invalid_state("只有待办可以更改完成状态。")
    task = item["task"]
    if task["status"] != status:
        task = {**task, "status": status, "completed_at": iso(now()) if status == "done" else None}
        conn.execute("UPDATE items SET task = %s, type_source = 'user' WHERE id = %s", (J(task), item_id))
    if status != "open":
        stop_reminder(conn, item_id, "completed" if status == "done" else "cancelled", device_id)
        close_cards(conn, item_id, ("undated_task", "unconfirmed_task"))
    touch_item(conn, item_id)
    return item_json(conn, item_id)


def report_delivery(conn, reminder_id, body: m.DeliveryIn, device_id) -> dict:
    r = conn.execute("SELECT r.*, i.deleted_at FROM reminders r JOIN items i ON i.id = r.item_id WHERE r.id = %s",
                     (reminder_id,)).fetchone()
    if not r:
        raise not_found("提醒")
    if r["deleted_at"]:
        raise ApiError(410, "item_deleted", GONE)
    # 撤销旧计划的登记总是有意义，其他状态必须针对当前计划。高于现值的计划不存在
    if body.plan_version > r["plan_version"] or body.state != "unregistered" and (
            body.plan_version != r["plan_version"] or r["status"] not in ("scheduled", "due")):
        raise ApiError(409, "stale_plan", "提醒计划已更新。", {"current": reminder_json(conn, reminder_id)})
    prev = conn.execute("SELECT * FROM reminder_deliveries WHERE reminder_id = %s AND device_id = %s",
                        (reminder_id, device_id)).fetchone()
    # 乱序到达的回报不得覆盖较新的。同一计划一旦送达就不再改变
    if not prev or prev["plan_version"] < body.plan_version or (
            prev["plan_version"] == body.plan_version and prev["state"] != "delivered"
            and prev["occurred_at"] <= body.occurred_at):
        conn.execute(
            """INSERT INTO reminder_deliveries VALUES (%s,%s,%s,%s,%s,%s) ON CONFLICT (reminder_id, device_id) DO UPDATE
               SET plan_version = excluded.plan_version, state = excluded.state, detail = excluded.detail,
                   occurred_at = excluded.occurred_at""",
            (reminder_id, device_id, body.plan_version, body.state, body.detail, body.occurred_at))
    touch(conn, "reminder", reminder_id, r["version"])
    touch_item(conn, r["item_id"])
    return reminder_json(conn, reminder_id)


def close_cards(conn, item_id, kinds: tuple[str, ...]) -> None:
    conn.execute("UPDATE review_cards SET status = 'done' WHERE %s = ANY(item_ids) AND kind = ANY(%s) "
                 "AND status IN ('open','snoozed')", (item_id, list(kinds)))


# ---------- 删除 ----------
def delete(conn, item_id, remove_external: bool, device_id) -> dict:
    from .knowledge import request_withdraw
    item = get_item(conn, item_id)
    t = now()
    purge = t + timedelta(hours=get_settings().trash_hours)
    cancel(conn, item_id=item_id)
    stop_reminder(conn, item_id, "cancelled", device_id)
    conn.execute("UPDATE messages SET status = 'cancelled', updated_at = now() WHERE item_id = %s "
                 "AND status IN ('queued','running')", (item_id,))
    conn.execute("UPDATE items SET deleted_at = %s, purge_at = %s, version = version + 1, processing = %s WHERE id = %s",
                 (t, purge, J(IDLE), item_id))
    conn.execute("DELETE FROM chunks WHERE item_id = %s", (item_id,))
    conn.execute("DELETE FROM recognition_cache WHERE item_id = %s", (item_id,))
    conn.execute("DELETE FROM review_cards WHERE %s = ANY(item_ids) AND status <> 'dismissed'", (item_id,))
    # 已生成的答案可能含有被删内容
    for q in conn.execute(
            """UPDATE questions SET status = 'invalidated', answer = NULL, grounded = NULL, points = '[]', citations = '[]',
                 gap = NULL, read_scope = NULL, error = NULL WHERE %s = ANY(read_item_ids) AND deleted_at IS NULL
               RETURNING id""", (item_id,)).fetchall():
        cancel(conn, kind="question", entity_id=q["id"])
        touch(conn, "question", q["id"])
    _strip_relations(conn, item_id)
    from .voice_followup import cleanup_source_deletion
    cleanup_source_deletion(conn, item_id)
    copies = []
    for d in conn.execute("SELECT * FROM knowledge_drafts WHERE %s = ANY(source_item_ids)", (item_id,)).fetchall():
        written = [w for w in d["writes"] if w["status"] == "written"]
        for w in written:
            copies.append({"draft_id": str(d["id"]), "target": w["target"], "external_ref": w["external_ref"],
                           "removal": "queued" if remove_external else "kept"})
        if d["status"] == "writing" and not (written and not remove_external):
            request_withdraw(conn, d)  # 停止写入，并清掉可能刚写到一半的副本
        elif written and remove_external:
            request_withdraw(conn, d)
        elif d["status"] == "writing":  # 已写好的按用户选择保留，其余目标不再写入
            cancel(conn, kind="knowledge_write", entity_id=d["id"])
            conn.execute("UPDATE knowledge_drafts SET status = 'partial', version = version + 1 WHERE id = %s", (d["id"],))
            touch(conn, "knowledge_draft", d["id"], d["version"] + 1)
        elif d["status"] in ("draft", "failed"):
            conn.execute("UPDATE knowledge_drafts SET status = 'cancelled', version = version + 1 WHERE id = %s", (d["id"],))
            touch(conn, "knowledge_draft", d["id"], d["version"] + 1)
    for r in conn.execute("SELECT id FROM messages WHERE item_id = %s", (item_id,)).fetchall():
        touch(conn, "message", r["id"], 0, "delete")
    for r in conn.execute("SELECT id, version FROM reminders WHERE item_id = %s", (item_id,)).fetchall():
        touch(conn, "reminder", r["id"], r["version"], "delete")
    touch(conn, "item", item_id, item["version"] + 1, "delete")
    return {"item_id": str(item_id), "deleted_at": iso(t), "purge_at": iso(purge), "external_copies": copies}


def _strip_relations(conn, item_id) -> None:
    """其他条目的提炼中若引用了被删条目，去掉该关联。"""
    for r in conn.execute("SELECT id, analysis FROM items WHERE analysis->'relations' @> %s",
                          (J([{"item_id": str(item_id)}]),)).fetchall():
        a = r["analysis"]
        a["relations"] = [x for x in a["relations"] if x["item_id"] != str(item_id)]
        conn.execute("UPDATE items SET analysis = %s WHERE id = %s", (J(a), r["id"]))
        touch_item(conn, r["id"])


def restore(conn, item_id) -> dict:
    item = get_item(conn, item_id, trashed=True)
    if item["deleted_at"] is None:
        return item_json(conn, item_id)
    conn.execute("UPDATE items SET deleted_at = NULL, purge_at = NULL, version = version + 1 WHERE id = %s", (item_id,))
    for r in conn.execute("SELECT id FROM messages WHERE item_id = %s ORDER BY seq", (item_id,)).fetchall():
        touch(conn, "message", r["id"])
    for r in conn.execute("SELECT id, version FROM reminders WHERE item_id = %s", (item_id,)).fetchall():
        touch(conn, "reminder", r["id"], r["version"])
    if item["extraction"]["state"] == "pending":
        start_stage(conn, item_id, "extract")
    elif item["extraction"]["snapshot_id"] and not item["analysis"] and has_original(conn, item):
        start_stage(conn, item_id, "analyze")
    elif (item["transcription"] or {}).get("state") == "pending" and conn.execute(
            "SELECT 1 FROM attachments WHERE item_id = %s AND kind = 'audio' AND state = 'ready'", (item_id,)).fetchone():
        start_stage(conn, item_id, "transcribe")
    reindex(conn, item_id)
    touch_item(conn, item_id)
    return item_json(conn, item_id)


def purge(conn, item_id) -> None:
    """彻底清除，只留 changes 中的 ID 墓碑。"""
    from .knowledge import render, target
    from .util import digest, plain
    for a in conn.execute("SELECT id FROM attachments WHERE item_id = %s", (item_id,)).fetchall():
        blob_path(a["id"]).unlink(missing_ok=True)
        tdir = thumb_path(a["id"]).parent
        if tdir.is_dir():
            for tf in tdir.glob(f"{a['id']}_*.jpg"):
                tf.unlink(missing_ok=True)
    # 操作记录保存了完整响应，凡提到该条目的都要清掉。删除操作自身的回执只去掉文件名，仍可重放
    sid = str(item_id)
    conn.execute("UPDATE idempotency SET body = jsonb_set(body, '{external_copies}', '[]') WHERE body->>'item_id' = %s "
                 "AND body ? 'external_copies'", (sid,))
    conn.execute("DELETE FROM idempotency WHERE (item_id = %s OR position(%s IN body::text) > 0) AND NOT (body ? 'external_copies')",
                 (item_id, sid))
    conn.execute("DELETE FROM review_cards WHERE %s = ANY(item_ids)", (item_id,))
    conn.execute("DELETE FROM jobs WHERE item_id = %s", (item_id,))
    for d in conn.execute("SELECT * FROM knowledge_drafts WHERE %s = ANY(source_item_ids)", (item_id,)).fetchall():
        # 仍有外部副本或正在撤回的草稿保留定位信息，原句清除
        src = [s for s in d["sources"] if s["item_id"] != str(item_id)]
        if any(w["status"] == "written" for w in d["writes"]) or d["status"] == "withdrawing":
            # 撤回时靠哈希确认文件是我们写的，正文清除前先补上
            hashes = {w["target"]: digest(target(w["target"]).norm(render(plain(d)))) for w in d["writes"]} | d["file_hashes"]
            conn.execute("UPDATE knowledge_drafts SET file_hashes = %s WHERE id = %s", (J(hashes), d["id"]))
            conn.execute("UPDATE knowledge_drafts SET sources = %s, text = CASE WHEN %s THEN text ELSE '' END WHERE id = %s",
                         (J(src), bool(src), d["id"]))
            touch(conn, "knowledge_draft", d["id"], d["version"])
        else:
            conn.execute("DELETE FROM knowledge_drafts WHERE id = %s", (d["id"],))
            touch(conn, "knowledge_draft", d["id"], d["version"], "delete")
    conn.execute("DELETE FROM items WHERE id = %s", (item_id,))


