"""完整导出与自托管无损导入。

导出 ZIP 同时保留兼容旧版的顶层 JSON 文件，并附带 `portable.json`（format_version=2）用于把整份用户数据无损迁移到
自托管单人库或另一个多用户账号。不导出设备、令牌、同步游标和后台任务。
"""
import hashlib
import json
import os
import stat
import tempfile
import zipfile
from pathlib import Path, PurePosixPath
from typing import BinaryIO
from uuid import UUID

from . import db
from .db import J
from .items import blob_path
from .store import (
    SETTINGS_ID,
    drafts_json,
    items_json,
    messages_json,
    questions_json,
    reindex,
    reminders_json,
    settings_json,
    touch,
)
from .util import iso, now, plain

FORMAT_VERSION = 2
MAX_ZIP_ENTRIES = 50_000
MAX_PORTABLE_JSON_BYTES = 128 * 1024 * 1024  # 128 MiB
MAX_TOTAL_UNCOMPRESSED_BYTES = 10 * 1024 * 1024 * 1024  # 10 GiB
_CHUNK = 64 * 1024


class ImportError(ValueError):
    """导入校验或目标状态不满足要求。"""


def _safe_filename(name: str) -> str:
    cleaned = name.replace("/", "_").replace("\\", "_").replace("\x00", "").lstrip(".")
    return cleaned or "file"


def _schema_version(conn) -> int:
    r = conn.execute("SELECT max(version) AS v FROM schema_migrations").fetchone()
    return int(r["v"]) if r and r["v"] is not None else db.latest_version()


def _portable_payload(conn) -> tuple[dict, list[tuple[UUID, str]], dict[str, int]]:
    """收集当前空间中全部未删除且外键一致的可重建数据。返回 (portable, [(att_id, archive_path)], counts)。"""
    items_rows = conn.execute("SELECT * FROM items WHERE deleted_at IS NULL ORDER BY captured_at, id").fetchall()
    item_ids = [r["id"] for r in items_rows]
    item_id_set = set(item_ids)

    snapshots_rows = (
        conn.execute("SELECT * FROM snapshots WHERE item_id = ANY(%s) ORDER BY fetched_at, id", (item_ids,)).fetchall()
        if item_ids else []
    )
    messages_rows = (
        conn.execute("SELECT * FROM messages WHERE item_id = ANY(%s) ORDER BY item_id, seq", (item_ids,)).fetchall()
        if item_ids else []
    )
    msg_ids = [r["id"] for r in messages_rows]
    msg_item_ids = {r["item_id"] for r in messages_rows}

    attachments_rows = (
        conn.execute(
            "SELECT * FROM attachments WHERE item_id = ANY(%s) AND (message_id IS NULL OR message_id = ANY(%s)) "
            "ORDER BY created_at, id",
            (item_ids, msg_ids),
        ).fetchall()
        if item_ids else []
    )
    conflicts_rows = (
        conn.execute(
            "SELECT * FROM item_conflicts WHERE item_id = ANY(%s) ORDER BY created_at, id", (item_ids,)
        ).fetchall()
        if item_ids else []
    )
    reminders_rows = (
        conn.execute("SELECT * FROM reminders WHERE item_id = ANY(%s) ORDER BY remind_at, id", (item_ids,)).fetchall()
        if item_ids else []
    )
    proposals_rows = []
    if item_ids and conn.execute("SELECT to_regclass('voice_proposals') AS t").fetchone()["t"] is not None:
        proposals_rows = conn.execute(
            "SELECT * FROM voice_proposals WHERE source_item_id = ANY(%s) ORDER BY created_at, id", (item_ids,)
        ).fetchall()

    questions_rows = conn.execute(
        "SELECT id, question, item_ids, include_knowledge, timezone, status, grounded, answer, points, gap, "
        "citations, read_scope, error, model, read_item_ids, created_at "
        "FROM questions WHERE deleted_at IS NULL ORDER BY created_at, id"
    ).fetchall()
    drafts_rows = conn.execute(
        "SELECT * FROM knowledge_drafts "
        "WHERE source_item_ids <@ (SELECT coalesce(array_agg(id), '{}') FROM items WHERE deleted_at IS NULL) "
        "ORDER BY created_at, id"
    ).fetchall()
    settings_row = conn.execute("SELECT * FROM settings WHERE id = 1").fetchone()

    # 清洗 items 里的可选外部引用，保证不指向已删条目
    portable_items = []
    for r in items_rows:
        row = dict(r)
        if row.get("capture_context_item_id") not in item_id_set:
            row["capture_context_item_id"] = None
        row.pop("deleted_at", None)
        row.pop("purge_at", None)
        portable_items.append(plain(row))

    conversations = [
        {"item_id": str(r["id"]), "active_skill": r["active_skill"]}
        for r in items_rows
        if r["active_skill"] is not None or r["id"] in msg_item_ids
    ]

    portable_attachments = []
    files: list[tuple[UUID, str]] = []
    for a in attachments_rows:
        row = dict(a)
        archive_path: str | None = None
        if a["state"] == "ready" and blob_path(a["id"]).is_file():
            archive_path = f"attachments/{a['id']}/{_safe_filename(a['filename'])}"
            files.append((a["id"], archive_path))
        elif a["state"] != "ready":
            row["uploaded_bytes"] = 0
        row["archive_path"] = archive_path
        portable_attachments.append(plain(row))

    portable_proposals = []
    for p in proposals_rows:
        row = dict(p)
        if row.get("target_item_id") not in item_id_set:
            row["target_item_id"] = None
        portable_proposals.append(plain(row))

    settings_clean = dict(settings_row)
    settings_clean.pop("id", None)
    settings_clean.pop("entity_id", None)

    exported_at = iso(now())
    portable = {
        "format_version": FORMAT_VERSION,
        "schema_version": _schema_version(conn),
        "exported_at": exported_at,
        "settings": plain(settings_clean),
        "items": portable_items,
        "snapshots": [plain(r) for r in snapshots_rows],
        "attachments": portable_attachments,
        "conversations": conversations,
        "messages": [plain(r) for r in messages_rows],
        "item_conflicts": [plain(r) for r in conflicts_rows],
        "reminders": [plain(r) for r in reminders_rows],
        "voice_proposals": portable_proposals,
        "questions": [plain(r) for r in questions_rows],
        "knowledge_drafts": [plain(r) for r in drafts_rows],
    }
    counts = {
        "items": len(portable_items),
        "snapshots": len(snapshots_rows),
        "attachments": len(files),
        "messages": len(messages_rows),
        "reminders": len(reminders_rows),
        "questions": len(questions_rows),
        "knowledge_drafts": len(drafts_rows),
    }
    return portable, files, counts


def write_export_zip(conn, fileobj: BinaryIO) -> dict[str, int]:
    """向 fileobj 写入完整导出 ZIP（兼容原有顶层 JSON + portable.json + 附件文件），返回数量统计。"""
    portable, files, counts = _portable_payload(conn)
    ids = [UUID(x["id"]) for x in portable["items"]]
    legacy = {
        "items": list(items_json(conn, ids).values()),
        "snapshots": [plain(r) for r in conn.execute("SELECT * FROM snapshots WHERE item_id = ANY(%s)", (ids,))],
        "messages": messages_json(conn, "item_id = ANY(%s)", (ids,)),
        "reminders": reminders_json(conn, "r.item_id = ANY(%s)", (ids,)),
        "questions": questions_json(conn, "deleted_at IS NULL", ()),
        "knowledge_drafts": drafts_json(
            conn,
            "source_item_ids <@ (SELECT coalesce(array_agg(id), '{}') FROM items WHERE deleted_at IS NULL)",
            (),
        ),
        "settings": settings_json(conn),
        "exported_at": portable["exported_at"],
    }
    with zipfile.ZipFile(fileobj, "w", zipfile.ZIP_DEFLATED) as z:
        for k, v in legacy.items():
            z.writestr(f"{k}.json", json.dumps(v, ensure_ascii=False, indent=1))
        z.writestr("portable.json", json.dumps(portable, ensure_ascii=False, indent=1))
        for att_id, archive_path in files:
            p = blob_path(att_id)
            if p.is_file():
                z.write(p, archive_path)
    return counts


def export_to_path(out_path: Path) -> dict[str, int]:
    """把当前用户的数据导出到 out_path（0600 权限，同目录原子写临时文件再 rename）。"""
    out_path = Path(out_path)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp_name = tempfile.mkstemp(prefix=".shiye-export-", suffix=".tmp", dir=out_path.parent)
    tmp_path = Path(tmp_name)
    try:
        os.chmod(tmp_path, 0o600)
        with os.fdopen(fd, "wb") as f:
            with db.tx(repeatable=True) as conn:
                counts = write_export_zip(conn, f)
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp_path, out_path)
        os.chmod(out_path, 0o600)
        return counts
    except BaseException:
        tmp_path.unlink(missing_ok=True)
        raise


# ---------- 导入 ----------
def _validate_zip_entry(info: zipfile.ZipInfo) -> None:
    name = info.filename
    if not name or name.startswith("/") or name.startswith("\\") or "\\" in name or "\x00" in name:
        raise ImportError(f"压缩包包含非法路径：{name!r}")
    # 拒绝 Windows 盘符路径（如 C:/foo）
    if len(name) >= 2 and name[1] == ":":
        raise ImportError(f"压缩包包含非法路径：{name!r}")
    parts = PurePosixPath(name).parts
    if any(part in ("..", "") or part.startswith("/") for part in parts):
        raise ImportError(f"压缩包包含越界路径：{name!r}")
    mode = (info.external_attr >> 16) & 0o170000
    if mode == stat.S_IFLNK:
        raise ImportError(f"压缩包不允许包含符号链接：{name!r}")


def _read_bounded(z: zipfile.ZipFile, info: zipfile.ZipInfo, max_bytes: int, total_budget: list[int]) -> bytes:
    buf = bytearray()
    with z.open(info, "r") as src:
        while chunk := src.read(_CHUNK):
            buf += chunk
            total_budget[0] += len(chunk)
            if len(buf) > max_bytes:
                raise ImportError(f"文件 {info.filename} 超过大小上限，已拒绝导入。")
            if total_budget[0] > MAX_TOTAL_UNCOMPRESSED_BYTES:
                raise ImportError("压缩包解压总大小超过上限，已拒绝导入。")
    return bytes(buf)


def _uuid_list(values: list | None) -> list[UUID] | None:
    if values is None:
        return None
    return [UUID(str(x)) for x in values]


def _jsonb(v):
    return None if v is None else J(v)


def import_zip(zip_path: Path) -> dict[str, int]:
    """把导出 ZIP 无损导入当前空间。目标空间非空或校验失败时拒绝导入且不留残余。"""
    zip_path = Path(zip_path)
    if not zip_path.is_file():
        raise ImportError(f"找不到导出文件：{zip_path}")

    try:
        zf = zipfile.ZipFile(zip_path, "r")
    except zipfile.BadZipFile as e:
        raise ImportError("不是有效的 ZIP 压缩包。") from e

    written_files: list[Path] = []
    with zf as z:
        infos = z.infolist()
        if len(infos) > MAX_ZIP_ENTRIES:
            raise ImportError("压缩包文件数量超过上限，已拒绝导入。")
        by_name: dict[str, zipfile.ZipInfo] = {}
        for info in infos:
            _validate_zip_entry(info)
            if info.filename in by_name:
                raise ImportError(f"压缩包包含重复条目：{info.filename}")
            by_name[info.filename] = info

        if "portable.json" not in by_name:
            raise ImportError("导出文件缺少 portable.json，无法用于无损导入（请使用新版导出）。")

        total_read = [0]
        raw_portable = _read_bounded(z, by_name["portable.json"], MAX_PORTABLE_JSON_BYTES, total_read)
        try:
            portable = json.loads(raw_portable.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError) as e:
            raise ImportError("portable.json 格式无效。") from e

        if not isinstance(portable, dict):
            raise ImportError("portable.json 结构无效。")
        if portable.get("format_version") != FORMAT_VERSION:
            raise ImportError(f"不支持的导出格式版本：{portable.get('format_version')!r}。")
        schema_ver = portable.get("schema_version")
        if not isinstance(schema_ver, int) or schema_ver < 1:
            raise ImportError("portable.json 缺少有效的 schema_version。")
        if schema_ver > db.latest_version():
            raise ImportError(f"导出文件的数据库结构版本（{schema_ver}）比当前程序（{db.latest_version()}）更新，请先升级服务端。")

        items_list = portable.get("items") or []
        snapshots_list = portable.get("snapshots") or []
        attachments_list = portable.get("attachments") or []
        conversations_list = portable.get("conversations") or []
        messages_list = portable.get("messages") or []
        conflicts_list = portable.get("item_conflicts") or []
        reminders_list = portable.get("reminders") or []
        proposals_list = portable.get("voice_proposals") or []
        questions_list = portable.get("questions") or []
        drafts_list = portable.get("knowledge_drafts") or []
        settings_data = portable.get("settings")

        conv_skills = {
            str(c["item_id"]): c.get("active_skill")
            for c in conversations_list
            if isinstance(c, dict) and c.get("item_id") is not None and c.get("active_skill") is not None
        }

        # 预先定位每个 ready 附件对应的压缩包条目
        att_members: dict[str, zipfile.ZipInfo] = {}
        for att in attachments_list:
            att_id = str(UUID(str(att["id"])))
            if att.get("state") == "ready":
                ap = att.get("archive_path")
                if ap:
                    if ap not in by_name:
                        raise ImportError(f"附件 {att_id} 的文件内容缺失：{ap}")
                    att_members[att_id] = by_name[ap]
                else:
                    prefix = f"attachments/{att_id}/"
                    matches = [info for name, info in by_name.items() if name.startswith(prefix) and not info.is_dir()]
                    if len(matches) != 1:
                        raise ImportError(f"附件 {att_id} 在压缩包中缺少唯一文件内容。")
                    att_members[att_id] = matches[0]

        try:
            with db.write() as conn:
                if conn.execute("SELECT 1 FROM items LIMIT 1").fetchone():
                    raise ImportError("目标空间已有数据，为避免覆盖已有内容，已拒绝导入。请使用空数据库或新建空账号。")
                if conn.execute("SELECT 1 FROM questions LIMIT 1").fetchone() or conn.execute(
                    "SELECT 1 FROM knowledge_drafts LIMIT 1"
                ).fetchone():
                    raise ImportError("目标空间已有问答或知识草稿，为避免覆盖已有内容，已拒绝导入。")

                # 先落盘并校验全部 ready 附件（SHA-256 与字节数），失败时清理已写文件并回滚
                for att in attachments_list:
                    if att.get("state") != "ready":
                        continue
                    att_id = str(UUID(str(att["id"])))
                    expected_size = int(att["byte_size"])
                    expected_sha = str(att["sha256"]).lower()
                    info = att_members[att_id]
                    dest = blob_path(att_id)
                    dest.parent.mkdir(parents=True, exist_ok=True)
                    hasher = hashlib.sha256()
                    actual_size = 0
                    with z.open(info, "r") as src, dest.open("wb") as dst:
                        written_files.append(dest)
                        while chunk := src.read(_CHUNK):
                            actual_size += len(chunk)
                            total_read[0] += len(chunk)
                            if total_read[0] > MAX_TOTAL_UNCOMPRESSED_BYTES:
                                raise ImportError("压缩包解压总大小超过上限，已拒绝导入。")
                            if actual_size > expected_size:
                                raise ImportError(f"附件 {att_id} 实际大小超出登记值，已拒绝导入。")
                            hasher.update(chunk)
                            dst.write(chunk)
                        dst.flush()
                    if actual_size != expected_size:
                        raise ImportError(
                            f"附件 {att_id} 字节数不匹配（期望 {expected_size}，实际 {actual_size}），已拒绝导入。"
                        )
                    if hasher.hexdigest() != expected_sha:
                        raise ImportError(f"附件 {att_id} 的 SHA-256 校验失败，已拒绝导入。")

                # 1. settings
                settings_version = 1
                if isinstance(settings_data, dict):
                    settings_version = int(settings_data.get("version", 1))
                    cols = [
                        "version", "timezone", "review_enabled", "review_max_cards", "relations_enabled",
                        "ai_enabled", "personal_context", "assessment_dimensions", "categories",
                        "category_notes", "updated_at",
                    ]
                    present = [c for c in cols if c in settings_data]
                    if present:
                        json_cols = {"assessment_dimensions", "categories", "category_notes"}
                        vals = [_jsonb(settings_data[c]) if c in json_cols else settings_data[c] for c in present]
                        conn.execute(
                            f"UPDATE settings SET {', '.join(f'{c} = %s' for c in present)} WHERE id = 1",
                            tuple(vals),
                        )

                # 2. items
                imported_item_ids: list[UUID] = []
                for it in items_list:
                    iid = UUID(str(it["id"]))
                    imported_item_ids.append(iid)
                    active_skill = it.get("active_skill")
                    if active_skill is None and str(iid) in conv_skills:
                        active_skill = conv_skills[str(iid)]
                    conn.execute(
                        """INSERT INTO items (
                             id, version, field_versions, type, type_source, title, title_source,
                             raw_text, body_text, body_edited, note, capture_notes, capture_mode,
                             source_kind, url, canonical_url, site_name, author, published_at,
                             archived, archived_at, bookmarked, read, read_paragraph_id,
                             processing, extraction, analysis, transcription, task, active_skill,
                             captured_at, timezone, created_by_device_id, created_at, updated_at,
                             transcript_revision, supplements, capture_context_item_id,
                             storage_only, processing_scope
                           ) VALUES (
                             %s,%s,%s,%s,%s,%s,%s,
                             %s,%s,%s,%s,%s,%s,
                             %s,%s,%s,%s,%s,%s,
                             %s,%s,%s,%s,%s,
                             %s,%s,%s,%s,%s,%s,
                             %s,%s,%s,%s,%s,
                             %s,%s,%s,%s,%s
                           )""",
                        (
                            iid,
                            int(it.get("version", 1)),
                            _jsonb(it.get("field_versions") or {}),
                            it["type"],
                            it.get("type_source", "auto"),
                            it.get("title", ""),
                            it.get("title_source", "auto"),
                            it.get("raw_text", ""),
                            it.get("body_text", ""),
                            bool(it.get("body_edited", False)),
                            it.get("note", ""),
                            _jsonb(it.get("capture_notes") or []),
                            it.get("capture_mode", "save_only"),
                            it["source_kind"],
                            it.get("url"),
                            it.get("canonical_url"),
                            it.get("site_name"),
                            it.get("author"),
                            it.get("published_at"),
                            bool(it.get("archived", False)),
                            it.get("archived_at"),
                            bool(it.get("bookmarked", False)),
                            bool(it.get("read", False)),
                            it.get("read_paragraph_id"),
                            _jsonb(it.get("processing") or {
                                "stage": None, "state": "idle", "attempts": 0, "next_retry_at": None, "error": None,
                            }),
                            _jsonb(it.get("extraction") or {
                                "state": "not_applicable", "coverage": "none", "snapshot_id": None,
                                "manual": False, "message": None, "error_code": None,
                            }),
                            _jsonb(it.get("analysis")),
                            _jsonb(it.get("transcription")),
                            _jsonb(it.get("task")),
                            active_skill,
                            it["captured_at"],
                            it["timezone"],
                            it.get("created_by_device_id"),
                            it.get("created_at") or it["captured_at"],
                            it.get("updated_at") or it["captured_at"],
                            int(it.get("transcript_revision", 0)),
                            _jsonb(it.get("supplements") or []),
                            it.get("capture_context_item_id"),
                            bool(it.get("storage_only", False)),  # 只存着的记录搬过去仍只存着
                            it.get("processing_scope"),
                        ),
                    )

                # 3. snapshots
                for s in snapshots_list:
                    conn.execute(
                        """INSERT INTO snapshots (
                             id, item_id, title, author, site_name, url, coverage, coverage_note,
                             manual, fetched_at, content_hash, paragraphs
                           ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
                        (
                            UUID(str(s["id"])),
                            UUID(str(s["item_id"])),
                            s.get("title"),
                            s.get("author"),
                            s.get("site_name"),
                            s.get("url"),
                            s["coverage"],
                            s.get("coverage_note"),
                            bool(s.get("manual", False)),
                            s["fetched_at"],
                            s["content_hash"],
                            _jsonb(s.get("paragraphs") or []),
                        ),
                    )

                # 4. messages（必须在 attachments 之前，attachments.message_id 引用 messages）
                for msg in messages_list:
                    conn.execute(
                        """INSERT INTO messages (
                             id, item_id, seq, role, kind, skill_id, text, status, error,
                             reply_to, selection, citations, structured, model, created_at, updated_at
                           ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
                        (
                            UUID(str(msg["id"])),
                            UUID(str(msg["item_id"])),
                            int(msg["seq"]),
                            msg["role"],
                            msg.get("kind", "text"),
                            msg.get("skill_id"),
                            msg.get("text", ""),
                            msg["status"],
                            _jsonb(msg.get("error")),
                            msg.get("reply_to"),
                            _jsonb(msg.get("selection")),
                            _jsonb(msg.get("citations") or []),
                            _jsonb(msg.get("structured")),
                            _jsonb(msg.get("model")),
                            msg["created_at"],
                            msg.get("updated_at") or msg["created_at"],
                        ),
                    )

                # 5. attachments
                for att in attachments_list:
                    state = att.get("state", "pending")
                    uploaded_bytes = int(att["byte_size"]) if state == "ready" else 0
                    conn.execute(
                        """INSERT INTO attachments (
                             id, item_id, message_id, kind, filename, mime_type, byte_size, sha256,
                             duration_ms, uploaded_bytes, state, extracted_text, extract_state,
                             extract_error, created_at
                           ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
                        (
                            UUID(str(att["id"])),
                            UUID(str(att["item_id"])),
                            att.get("message_id"),
                            att["kind"],
                            att["filename"],
                            att["mime_type"],
                            int(att["byte_size"]),
                            str(att["sha256"]).lower(),
                            att.get("duration_ms"),
                            uploaded_bytes,
                            state,
                            att.get("extracted_text"),
                            att.get("extract_state", "not_applicable"),
                            _jsonb(att.get("extract_error")),
                            att["created_at"],
                        ),
                    )

                # 6. item_conflicts
                for c in conflicts_list:
                    conn.execute(
                        """INSERT INTO item_conflicts (
                             id, item_id, operation_id, field, text, base_version, device_id, created_at
                           ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s)""",
                        (
                            UUID(str(c["id"])),
                            UUID(str(c["item_id"])),
                            UUID(str(c["operation_id"])),
                            c["field"],
                            c["text"],
                            int(c["base_version"]),
                            c.get("device_id"),
                            c["created_at"],
                        ),
                    )

                # 7. reminders
                for r in reminders_list:
                    conn.execute(
                        """INSERT INTO reminders (
                             id, item_id, version, plan_version, status, remind_at, timezone,
                             confirmed_at, due_at, missed, history, updated_at
                           ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
                        (
                            UUID(str(r["id"])),
                            UUID(str(r["item_id"])),
                            int(r["version"]),
                            int(r["plan_version"]),
                            r["status"],
                            r["remind_at"],
                            r["timezone"],
                            r["confirmed_at"],
                            r.get("due_at"),
                            bool(r.get("missed", False)),
                            _jsonb(r.get("history") or []),
                            r.get("updated_at") or r["confirmed_at"],
                        ),
                    )

                # 8. voice_proposals
                for p in proposals_list:
                    conn.execute(
                        """INSERT INTO voice_proposals (
                             id, source_item_id, source_revision, action_index, revision, action, status,
                             target_item_id, candidate_targets, excerpt, before_state, after_state,
                             target_version, reminder_version, needs_time_input, reason,
                             applied_operation_id, resolved_at, resolved_by_device_id, created_at, updated_at
                           ) VALUES (
                             %s,%s,%s,%s,%s,%s,%s,
                             %s,%s,%s,%s,%s,
                             %s,%s,%s,%s,
                             %s,%s,%s,%s,%s
                           )""",
                        (
                            UUID(str(p["id"])),
                            UUID(str(p["source_item_id"])),
                            int(p.get("source_revision", 0)),
                            int(p.get("action_index", 0)),
                            int(p.get("revision", 1)),
                            p["action"],
                            p.get("status", "pending"),
                            p.get("target_item_id"),
                            _jsonb(p.get("candidate_targets") or []),
                            p.get("excerpt", ""),
                            _jsonb(p.get("before_state")),
                            _jsonb(p.get("after_state")),
                            p.get("target_version"),
                            p.get("reminder_version"),
                            bool(p.get("needs_time_input", False)),
                            p.get("reason"),
                            p.get("applied_operation_id"),
                            p.get("resolved_at"),
                            p.get("resolved_by_device_id"),
                            p["created_at"],
                            p.get("updated_at") or p["created_at"],
                        ),
                    )

                # 9. questions
                for q in questions_list:
                    conn.execute(
                        """INSERT INTO questions (
                             id, question, item_ids, include_knowledge, timezone, status, grounded,
                             answer, points, gap, citations, read_scope, error, model, read_item_ids, created_at
                           ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
                        (
                            UUID(str(q["id"])),
                            q["question"],
                            _uuid_list(q.get("item_ids")),
                            bool(q.get("include_knowledge", False)),
                            q["timezone"],
                            q["status"],
                            q.get("grounded"),
                            q.get("answer"),
                            _jsonb(q.get("points") or []),
                            q.get("gap"),
                            _jsonb(q.get("citations") or []),
                            _jsonb(q.get("read_scope")),
                            _jsonb(q.get("error")),
                            _jsonb(q.get("model")),
                            _uuid_list(q.get("read_item_ids")) or [],
                            q["created_at"],
                        ),
                    )

                # 10. knowledge_drafts
                for d in drafts_list:
                    conn.execute(
                        """INSERT INTO knowledge_drafts (
                             id, version, status, title, text, targets, sources, source_item_ids,
                             writes, confirmed_hashes, file_hashes, created_at, updated_at
                           ) VALUES (%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s,%s)""",
                        (
                            UUID(str(d["id"])),
                            int(d.get("version", 1)),
                            d.get("status", "draft"),
                            d["title"],
                            d["text"],
                            list(d.get("targets") or []),
                            _jsonb(d.get("sources") or []),
                            _uuid_list(d.get("source_item_ids")) or [],
                            _jsonb(d.get("writes") or []),
                            _jsonb(d.get("confirmed_hashes") or {}),
                            _jsonb(d.get("file_hashes") or {}),
                            d["created_at"],
                            d.get("updated_at") or d["created_at"],
                        ),
                    )

                # 重建全文检索索引
                for iid in imported_item_ids:
                    reindex(conn, iid)

                # 写入新 changes 与 change_seq，并刷新 epoch，确保新配对客户端全量同步拉到全部导入数据
                touch(conn, "settings", SETTINGS_ID, settings_version)
                for it in items_list:
                    touch(conn, "item", UUID(str(it["id"])), int(it.get("version", 1)))
                for msg in messages_list:
                    touch(conn, "message", UUID(str(msg["id"])), 0)
                for r in reminders_list:
                    touch(conn, "reminder", UUID(str(r["id"])), int(r["version"]))
                for q in questions_list:
                    touch(conn, "question", UUID(str(q["id"])), 0)
                for d in drafts_list:
                    touch(conn, "knowledge_draft", UUID(str(d["id"])), int(d.get("version", 1)))
                conn.execute("UPDATE meta SET value = substr(md5(random()::text), 1, 8) WHERE key = 'epoch'")
        except BaseException:
            root = db.data_root()
            for p in written_files:
                p.unlink(missing_ok=True)
                cur = p.parent
                while cur != root and root in cur.parents:
                    try:
                        cur.rmdir()
                    except OSError:
                        break
                    cur = cur.parent
            raise

    return {
        "items": len(items_list),
        "snapshots": len(snapshots_list),
        "attachments": len(att_members),
        "messages": len(messages_list),
        "reminders": len(reminders_list),
        "questions": len(questions_list),
        "knowledge_drafts": len(drafts_list),
    }
