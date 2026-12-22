"""能力、对话、检索、问答、回顾、设置、精选与导出接口。"""
import json
import tempfile
import zipfile
from typing import Literal
from uuid import UUID

from fastapi import Depends, Query
from fastapi.responses import StreamingResponse

from . import conversation, knowledge, llm, review, search, social, transcribe
from . import models as m
from .api import limits
from .auth import current_device
from .config import get_settings
from .db import J, tx
from .errors import ApiError, not_found, validation
from .items import blob_path, get_item
from .jobs import cancel, enqueue
from .store import drafts_json, items_json, messages_json, questions_json, reminders_json, settings_json, touch
from .util import clean, iso, now, plain
from .web import Op, app, operation

LOCATION = {"grok_cli": "xAI 云端", "pi_cli": "由 Pi 配置的模型提供方", "openai_compatible": "由服务器配置的模型地址"}


@app.get("/v1/capabilities", response_model=m.Capabilities, tags=["状态"])
def capabilities(_: dict = Depends(current_device)):
    s = get_settings()
    ai, ai_why = llm.status()
    vis, vis_why, vis_prov, vis_model = llm.vision_status()
    stt, stt_why = transcribe.status()
    emb, emb_why = search.embed_status()
    remote = lambda p: "由服务器配置的地址" if p == "openai_compatible" else "本服务器"  # noqa: E731
    social_ok, social_why, social_prov = social.provider_status()
    wechat_note = "优先直连公开文章，触发验证时自动通过 TikHub 兜底" if social_ok else "公开文章可读，触发验证时需补录"
    x_note = ("优先 FxTwitter，受限时自动通过 TikHub 兜底" if social_ok
              else "优先 FxTwitter（免登录单条帖文与长帖），受限内容需补录" if s.social_fxtwitter_enabled
              else "仅公开的单条帖文，受限内容和长帖全文需补录")
    bili_status = "supported" if social_ok else ("best_effort" if s.social_ytdlp_enabled else "unavailable")
    bili_stt_hint = "，无字幕短视频可自动转写" if (s.social_fetch_media and stt) else ""
    bili_note = (f"优先提取视频简介与字幕，受限时通过 TikHub 兜底{bili_stt_hint}" if (s.social_ytdlp_enabled and social_ok)
                 else f"提取视频简介与公开字幕{bili_stt_hint}，无字幕或风控时需补录" if s.social_ytdlp_enabled
                 else f"通过 TikHub 提取视频简介与字幕{bili_stt_hint}" if social_ok
                 else "未启用 B站解析，需补录正文")
    xhs_dy_status = "supported" if social_ok else "unavailable"
    xhs_note = (f"通过 {social_prov} 提取笔记文案，并自动识别配图文字" if (social_ok and s.social_fetch_media and vis)
                else f"通过 {social_prov} 提取笔记文案（未开启多模态识图，不提取图中文字）" if social_ok
                else (social_why or "未配置社媒解析服务，小红书需补录正文"))
    dy_note = (f"通过 {social_prov} 提取作品文案，并自动转写短视频口播" if (social_ok and s.social_fetch_media and stt)
               else f"通过 {social_prov} 提取作品文案（未开启语音转写，仅保留文案）" if social_ok
               else (social_why or "未配置社媒解析服务，抖音需补录正文"))
    return {
        "ai": {"available": ai, "provider": s.ai_provider, "model": s.ai_model or None,
               "inference_location": (s.ai_inference_location or LOCATION.get(s.ai_provider)) if s.ai_provider != "none" else None,
               "data_sent": "当前条目的正文与对话，个人背景设置，以及按任务选取的少量相关片段" if s.ai_provider != "none" else None,
               "reason": ai_why},
        "vision": {"available": vis, "provider": vis_prov, "model": vis_model,
                   "inference_location": (s.ai_inference_location or LOCATION.get(vis_prov)) if vis_prov != "none" else None,
                   "data_sent": "图片附件、帖文配图和视频画面" if vis else None, "reason": vis_why},
        "transcription": {"available": stt, "provider": s.stt_provider, "model": s.stt_model or (
            s.stt_whisper_model.stem if s.stt_whisper_model else None), "inference_location": remote(s.stt_provider) if stt else None,
            "data_sent": "录音" if stt and s.stt_provider == "openai_compatible" else None, "reason": stt_why},
        "semantic_search": {"available": emb, "provider": s.embed_provider, "model": search.embed_model() or None,
                            "inference_location": remote(s.embed_provider) if emb else None,
                            "data_sent": "记录片段和检索词" if emb and s.embed_provider == "openai_compatible" else None, "reason": emb_why},
        "knowledge": knowledge.capabilities(),
        "sources": [{"kind": "wechat", "status": "supported" if social_ok else "best_effort", "note": wechat_note},
                    {"kind": "web", "status": "supported", "note": "需要登录或脚本渲染的页面需补录"},
                    {"kind": "x", "status": "supported" if social_ok else "best_effort", "note": x_note},
                    {"kind": "github", "status": "supported", "note": "公开仓库、文件与议题"},
                    {"kind": "xiaohongshu", "status": xhs_dy_status, "note": xhs_note},
                    {"kind": "douyin", "status": xhs_dy_status, "note": dy_note},
                    {"kind": "bilibili", "status": bili_status, "note": bili_note}],
        "limits": limits()}


# ---------- 对话 ----------
@app.get("/v1/skills", response_model=m.SkillList, tags=["对话"])
def skill_list(_: dict = Depends(current_device)):
    return {"skills": [s.public() for s in conversation.skills().values()]}


@app.get("/v1/items/{item_id}/messages", response_model=m.MessageList, tags=["对话"])
def message_list(item_id: UUID, after_seq: int = Query(0, ge=0), limit: int = Query(200, ge=1, le=500), _: dict = Depends(current_device)):
    with tx() as conn:
        get_item(conn, item_id)
        return {"messages": messages_json(conn, "item_id = %s AND seq > %s", (item_id, after_seq))[:limit]}


@app.post("/v1/items/{item_id}/messages", response_model=m.MessageOut, status_code=202, tags=["对话"])
def message_create(item_id: UUID, b: m.MessageIn, op: Op = Depends(operation)):
    return op.run(lambda c: conversation.post(c, item_id, b), item_id=item_id)


@app.post("/v1/items/{item_id}/skill", response_model=m.SkillStart, status_code=202, tags=["对话"])
def skill_start(item_id: UUID, b: m.SkillIn, op: Op = Depends(operation)):
    return op.run(lambda c: conversation.start_skill(c, item_id, b), item_id=item_id)


@app.delete("/v1/items/{item_id}/skill", response_model=m.Item, tags=["对话"])
def skill_stop(item_id: UUID, op: Op = Depends(operation)):
    return op.run(lambda c: conversation.stop_skill(c, item_id), item_id=item_id)


def _owner(message_id: UUID):
    with tx() as conn:
        r = conn.execute("SELECT item_id FROM messages WHERE id = %s", (message_id,)).fetchone()
    return r and r["item_id"]


@app.post("/v1/messages/{message_id}/retry", response_model=m.Message, status_code=202, tags=["对话"])
def message_retry(message_id: UUID, op: Op = Depends(operation)):
    return op.run(lambda c: conversation.retry(c, message_id), item_id=_owner(message_id))


@app.post("/v1/messages/{message_id}/cancel", response_model=m.Message, tags=["对话"])
def message_cancel(message_id: UUID, op: Op = Depends(operation)):
    return op.run(lambda c: conversation.cancel_reply(c, message_id), item_id=_owner(message_id))


# ---------- 检索与问答 ----------
@app.get("/v1/search", response_model=m.SearchOut, tags=["检索"])
def search_api(q: str = Query(min_length=1, max_length=500), mode: Literal["hybrid", "fulltext", "semantic"] = "hybrid",
               type: m.ItemType | Literal[""] | None = None, archived: Literal["true", "false", "all"] = "all",
               limit: int = Query(20, ge=1, le=100), _: dict = Depends(current_device)):
    vec = search.query_vector(q) if mode != "fulltext" else None
    if mode == "semantic" and vec is None:
        raise ApiError(503, "capability_unavailable", search.embed_status()[1] or "向量模型暂时不可用。", {"capability": "semantic_search"})
    with tx() as conn:
        rows = search.search(conn, clean(q), mode=mode, item_type=type or None, archived=archived, limit=limit, qvec=vec)
    return {"query": q, "mode_used": mode if vec is not None else "fulltext", "semantic_available": vec is not None or
            search.embed_status()[0], "hits": [search.hit_json(r, q) for r in rows]}


@app.post("/v1/questions", response_model=m.Question, status_code=202, tags=["检索"])
def question_create(b: m.QuestionIn, op: Op = Depends(operation)):
    def go(c):
        if not c.execute("SELECT 1 FROM questions WHERE id = %s", (b.id,)).fetchone():
            c.execute("INSERT INTO questions (id, question, item_ids, include_knowledge, timezone, status) VALUES (%s,%s,%s,%s,%s,'queued')",
                      (b.id, clean(b.question), b.item_ids, b.include_knowledge, b.timezone))
            enqueue(c, "question", entity_id=b.id)
            touch(c, "question", b.id)
        rows = questions_json(c, "id = %s AND deleted_at IS NULL", (b.id,))
        if not rows:
            raise ApiError(410, "item_deleted", "这次问答已删除。")
        return rows[0]
    return op.run(go, status=202)


@app.get("/v1/questions", response_model=m.QuestionList, tags=["检索"])
def question_list(limit: int = Query(20, ge=1, le=100), _: dict = Depends(current_device)):
    with tx() as conn:
        return {"questions": questions_json(conn, "deleted_at IS NULL", ())[:limit]}


def _question(conn, qid) -> dict:
    rows = questions_json(conn, "id = %s AND deleted_at IS NULL", (qid,))
    if not rows:
        raise not_found("问答")
    return rows[0]


@app.get("/v1/questions/{question_id}", response_model=m.Question, tags=["检索"])
def question_get(question_id: UUID, _: dict = Depends(current_device)):
    with tx() as conn:
        return _question(conn, question_id)


@app.post("/v1/questions/{question_id}/retry", response_model=m.Question, status_code=202, tags=["检索"])
def question_retry(question_id: UUID, op: Op = Depends(operation)):
    def go(c):
        q = _question(c, question_id)
        if q["status"] in ("failed", "cancelled", "invalidated"):
            c.execute("UPDATE questions SET status = 'queued', error = NULL, read_item_ids = '{}' WHERE id = %s", (question_id,))
            enqueue(c, "question", entity_id=question_id)
            touch(c, "question", question_id)
        return _question(c, question_id)
    return op.run(go, status=202)


@app.delete("/v1/questions/{question_id}", response_model=m.Question, tags=["检索"])
def question_delete(question_id: UUID, op: Op = Depends(operation)):
    def go(c):
        q = _question(c, question_id)
        cancel(c, kind="question", entity_id=question_id)
        c.execute("UPDATE questions SET deleted_at = now(), question = '', answer = NULL, points = '[]', citations = '[]', gap = NULL, "
                  "status = 'cancelled' WHERE id = %s", (question_id,))
        touch(c, "question", question_id, 0, "delete")
        c.execute("DELETE FROM idempotency WHERE body->>'id' = %s", (str(question_id),))  # 旧响应里有问题和答案
        return {**q, "question": "", "status": "cancelled", "answer": None, "points": [], "citations": [], "gap": None, "read_scope": None}
    return op.run(go)


# ---------- 回顾与设置 ----------
@app.get("/v1/review/today", response_model=m.ReviewToday, tags=["回顾"])
def review_today(timezone: m.Tz | None = None, _: dict = Depends(current_device)):
    return review.today(timezone)


@app.post("/v1/review/cards/{card_id}/action", response_model=m.Card, tags=["回顾"])
def review_action(card_id: UUID, b: m.CardActionIn, op: Op = Depends(operation)):
    return op.run(lambda c: review.action(c, card_id, b))


@app.get("/v1/settings", response_model=m.SettingsOut, tags=["设置"])
def settings_get(_: dict = Depends(current_device)):
    with tx() as conn:
        return settings_json(conn)


@app.patch("/v1/settings", response_model=m.SettingsOut, tags=["设置"])
def settings_patch(b: m.SettingsPatch, op: Op = Depends(operation)):
    def go(c):
        cur = settings_json(c)
        if cur["version"] != b.base_version:
            raise ApiError(409, "version_conflict", "设置已在另一台设备上修改。", {"fields": ["settings"], "conflict_ids": [], "current": cur})
        vals = {k: getattr(b, k) for k in b.model_fields_set - {"base_version"} if getattr(b, k) is not None}
        if "assessment_dimensions" in vals:
            vals["assessment_dimensions"] = J([d.model_dump() for d in vals["assessment_dimensions"]])
        cats = vals.get("categories", cur["categories"])
        if "category_notes" in vals:
            if unknown := [k for k in vals["category_notes"] if k not in cats]:
                raise validation("category_notes", f"分类说明里的“{unknown[0]}”不在分类列表中。")
        if "categories" in vals or "category_notes" in vals:
            # 只改分类列表的旧客户端照常保存，已不存在分类的说明随之清掉
            notes = vals.get("category_notes", cur["category_notes"])
            vals["category_notes"] = J({k: v for k, v in notes.items() if k in cats and v})
        if "categories" in vals:
            vals["categories"] = J(vals["categories"])
        if vals:
            c.execute(f"UPDATE settings SET {', '.join(f'{k} = %s' for k in vals)}, version = version + 1, updated_at = now()",
                      tuple(vals.values()))
            from .store import SETTINGS_ID
            touch(c, "settings", SETTINGS_ID, cur["version"] + 1)
        return settings_json(c)
    return op.run(go)


# ---------- 精选知识 ----------
@app.post("/v1/knowledge/drafts", response_model=m.Draft, status_code=201, tags=["精选"])
def draft_create(b: m.DraftIn, op: Op = Depends(operation)):
    return op.run(lambda c: knowledge.create(c, b), status=201, item_id=b.source.item_id, after=knowledge.with_previews)


@app.get("/v1/knowledge/drafts", response_model=m.DraftList, tags=["精选"])
def draft_list(item_id: UUID | None = None, _: dict = Depends(current_device)):
    with tx() as conn:
        return {"drafts": drafts_json(conn, "%s::uuid IS NULL OR %s = ANY(source_item_ids)", (item_id, item_id))}


@app.get("/v1/knowledge/drafts/{draft_id}", response_model=m.Draft, tags=["精选"])
def draft_get(draft_id: UUID, _: dict = Depends(current_device)):
    with tx() as conn:
        knowledge.draft_row(conn, draft_id)
        d = drafts_json(conn, "id = %s", (draft_id,))[0]
    return knowledge.with_previews(d)


@app.patch("/v1/knowledge/drafts/{draft_id}", response_model=m.Draft, tags=["精选"])
def draft_patch(draft_id: UUID, b: m.DraftPatch, op: Op = Depends(operation)):
    return op.run(lambda c: knowledge.patch(c, draft_id, b), after=knowledge.with_previews)


@app.post("/v1/knowledge/drafts/{draft_id}/confirm", response_model=m.Draft, status_code=202, tags=["精选"])
def draft_confirm(draft_id: UUID, b: m.ConfirmIn, op: Op = Depends(operation)):
    def live():
        with tx() as conn:
            knowledge.draft_row(conn, draft_id)
            d = drafts_json(conn, "id = %s", (draft_id,))[0]
        return knowledge.previews(d)
    return op.run(lambda c, p: knowledge.confirm(c, draft_id, b, p), status=202, prepare=live)


@app.post("/v1/knowledge/drafts/{draft_id}/cancel", response_model=m.Draft, tags=["精选"])
def draft_cancel(draft_id: UUID, op: Op = Depends(operation)):
    return op.run(lambda c: knowledge.cancel_draft(c, draft_id))


@app.post("/v1/knowledge/drafts/{draft_id}/retry", response_model=m.Draft, status_code=202, tags=["精选"])
def draft_retry(draft_id: UUID, op: Op = Depends(operation)):
    return op.run(lambda c: knowledge.retry(c, draft_id), status=202)


@app.post("/v1/knowledge/drafts/{draft_id}/withdraw", response_model=m.Draft, status_code=202, tags=["精选"])
def draft_withdraw(draft_id: UUID, op: Op = Depends(operation)):
    return op.run(lambda c: knowledge.request_withdraw(c, knowledge.draft_row(c, draft_id)), status=202)


@app.get("/v1/knowledge/lookup", response_model=m.LookupOut, tags=["精选"])
def knowledge_lookup(q: str = Query(min_length=1, max_length=500), limit: int = Query(5, ge=1, le=20), _: dict = Depends(current_device)):
    return knowledge.lookup(clean(q), limit)


# ---------- 导出 ----------
@app.get("/v1/export", tags=["设置"], response_class=StreamingResponse,
         responses={200: {"content": {"application/zip": {"schema": {"type": "string", "format": "binary"}}}}})
def export(_: dict = Depends(current_device)):
    f = tempfile.SpooledTemporaryFile(max_size=32 * 1024 * 1024)
    with tx() as conn, zipfile.ZipFile(f, "w", zipfile.ZIP_DEFLATED) as z:
        ids = [r["id"] for r in conn.execute("SELECT id FROM items WHERE deleted_at IS NULL ORDER BY captured_at")]
        data = {"items": list(items_json(conn, ids).values()),
                "snapshots": [plain(r) for r in conn.execute("SELECT * FROM snapshots WHERE item_id = ANY(%s)", (ids,))],
                "messages": messages_json(conn, "item_id = ANY(%s)", (ids,)),
                "reminders": reminders_json(conn, "r.item_id = ANY(%s)", (ids,)),
                "questions": questions_json(conn, "deleted_at IS NULL", ()), "knowledge_drafts": drafts_json(
                    conn, "source_item_ids <@ (SELECT coalesce(array_agg(id), '{}') FROM items WHERE deleted_at IS NULL)", ()),
                "settings": settings_json(conn), "exported_at": iso(now())}
        for k, v in data.items():
            z.writestr(f"{k}.json", json.dumps(v, ensure_ascii=False, indent=1))
        for a in conn.execute("SELECT id, filename FROM attachments WHERE item_id = ANY(%s) AND state = 'ready'", (ids,)):
            if (p := blob_path(a["id"])).is_file():
                z.write(p, f"attachments/{a['id']}/{a['filename'].replace('/', '_').replace(chr(92), '_').lstrip('.') or 'file'}")
    f.seek(0)
    return StreamingResponse(iter(lambda: f.read(1 << 16), b""), media_type="application/zip",
                             headers={"Content-Disposition": f'attachment; filename="shiye-{now():%Y%m%d}.zip"'})
