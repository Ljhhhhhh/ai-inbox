"""图片与文件上传、缩略图、文档提取、多模态识图、检索与对话附件测试。"""
import hashlib
import io
import uuid
import zipfile

import stubs
from PIL import Image

NOW = "2026-12-21T07:00:00Z"


def _png_bytes(color=(42, 120, 80)) -> bytes:
    img = Image.new("RGB", (640, 480), color)
    buf = io.BytesIO()
    img.save(buf, format="PNG")
    return buf.getvalue()


def _docx_bytes(text: str) -> bytes:
    buf = io.BytesIO()
    with zipfile.ZipFile(buf, "w") as zf:
        zf.writestr(
            "word/document.xml",
            '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
            '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
            f"<w:body><w:p><w:r><w:t>{text}</w:t></w:r></w:p></w:body></w:document>",
        )
    return buf.getvalue()


def _att_meta(kind: str, filename: str, mime: str, data: bytes) -> dict:
    return {
        "id": str(uuid.uuid4()),
        "kind": kind,
        "filename": filename,
        "mime_type": mime,
        "byte_size": len(data),
        "sha256": hashlib.sha256(data).hexdigest(),
    }


def _upload(dev, aid: str, data: bytes) -> dict:
    return dev(
        "PATCH",
        f"/v1/attachments/{aid}/content",
        content=data,
        headers={"Upload-Offset": "0", "Content-Type": "application/octet-stream"},
    )


def test_image_and_document_extraction_and_search(phone, drain):
    dev = phone
    img_bytes = _png_bytes()
    doc_bytes = _docx_bytes("夜班交接清单核对项目：设备巡检与异常处理。")
    img_att = _att_meta("image", "board.png", "image/png", img_bytes)
    doc_att = _att_meta("file", "handover-guide.docx", "application/vnd.openxmlformats-officedocument.wordprocessingml.document", doc_bytes)

    iid = str(uuid.uuid4())
    out = dev(
        "POST",
        "/v1/items",
        {"id": iid, "text": "", "captured_at": NOW, "timezone": "Asia/Taipei", "attachments": [img_att, doc_att]},
        expect=201,
    )
    assert out["item"]["source"]["kind"] == "file"
    assert len(out["item"]["attachments"]) == 2

    _upload(dev, img_att["id"], img_bytes)
    _upload(dev, doc_att["id"], doc_bytes)

    # Thumbnail endpoint works for images and sets nosniff
    thumb = dev("GET", f"/v1/attachments/{img_att['id']}/thumbnail?max_px=240")
    assert thumb.status_code == 200
    assert thumb.headers["content-type"].startswith("image/jpeg")
    assert thumb.headers.get("x-content-type-options") == "nosniff"

    # Run worker jobs: extract_attachment for image & docx
    drain()

    item = dev("GET", f"/v1/items/{iid}")
    atts = {a["id"]: a for a in item["attachments"]}
    assert atts[img_att["id"]]["extract_state"] == "succeeded"
    assert "夜班复查点" in (atts[img_att["id"]]["extracted_text"] or "")
    assert atts[doc_att["id"]]["extract_state"] == "succeeded"
    assert "设备巡检" in (atts[doc_att["id"]]["extracted_text"] or "")

    # Search hits both image OCR/description and docx text
    s1 = dev("GET", "/v1/search?q=夜班复查点&mode=fulltext")
    assert any(h["item_id"] == iid and h["field"] == "attachment" for h in s1["hits"])
    s2 = dev("GET", "/v1/search?q=设备巡检&mode=fulltext")
    assert any(h["item_id"] == iid and h["field"] == "attachment" for h in s2["hits"])


def test_unsafe_file_download_forces_attachment_disposition(phone):
    dev = phone
    html_bytes = b"<script>alert(1)</script>"
    att = _att_meta("file", "evil.html", "text/html", html_bytes)
    iid = str(uuid.uuid4())
    dev("POST", "/v1/items", {"id": iid, "text": "测试", "captured_at": NOW, "timezone": "Asia/Taipei", "attachments": [att]}, expect=201)
    _upload(dev, att["id"], html_bytes)
    resp = dev("GET", f"/v1/attachments/{att['id']}/content")
    assert resp.headers.get("x-content-type-options") == "nosniff"
    assert "attachment" in resp.headers.get("content-disposition", "").lower()


def test_message_with_multimodal_image_defers_reply_until_upload(phone, drain):
    dev = phone
    iid = str(uuid.uuid4())
    dev("POST", "/v1/items", {"id": iid, "text": "讨论白板照片", "captured_at": NOW, "timezone": "Asia/Taipei"}, expect=201)

    img_bytes = _png_bytes((200, 80, 40))
    att = _att_meta("image", "photo.png", "image/png", img_bytes)
    mid, rid = str(uuid.uuid4()), str(uuid.uuid4())

    stubs.Llm.calls.clear()
    out = dev(
        "POST",
        f"/v1/items/{iid}/messages",
        {"id": mid, "text": "", "reply_id": rid, "attachments": [att]},
        expect=202,
    )
    assert out["message"]["attachments"][0]["id"] == att["id"]
    assert out["reply"]["status"] == "queued"

    # Worker should NOT run reply before attachment is uploaded
    drain()
    msgs = dev("GET", f"/v1/items/{iid}/messages")["messages"]
    reply_msg = next(m for m in msgs if m["id"] == rid)
    assert reply_msg["status"] == "queued"

    # Upload attachment -> triggers extract_attachment + reply
    _upload(dev, att["id"], img_bytes)
    drain()

    msgs = dev("GET", f"/v1/items/{iid}/messages")["messages"]
    reply_msg = next(m for m in msgs if m["id"] == rid)
    assert reply_msg["status"] == "succeeded"

    # Verify multimodal image_url was sent to LLM
    assert any(
        isinstance(c["messages"][1]["content"], list)
        and any(p.get("type") == "image_url" for p in c["messages"][1]["content"])
        for c in stubs.Llm.calls
    )


def test_link_think_waits_for_analysis_and_image(phone, drain, web):
    img = _png_bytes((10, 90, 120))
    att = _att_meta("image", "a.png", "image/png", img)
    iid = str(uuid.uuid4())
    phone("POST", "/v1/items", {"id": iid, "type": "article", "url": web + "/article", "capture_mode": "think",
                                "captured_at": NOW, "timezone": "Asia/Taipei", "attachments": [att]}, expect=201)
    drain()  # 提炼已完成，图片还没传完
    assert phone("GET", f"/v1/items/{iid}")["analysis"]
    assert phone("GET", f"/v1/items/{iid}/messages")["messages"] == []
    _upload(phone, att["id"], img)
    drain()
    ms = phone("GET", f"/v1/items/{iid}/messages")["messages"]
    assert [m["skill_id"] for m in ms] == ["think"] and ms[0]["status"] == "succeeded"


def test_capture_think_with_text_and_image_waits_for_image_upload(phone, drain):
    dev = phone
    img_bytes = _png_bytes((60, 140, 200))
    att = _att_meta("image", "logo.png", "image/png", img_bytes)
    iid = str(uuid.uuid4())

    stubs.Llm.calls.clear()
    dev(
        "POST",
        "/v1/items",
        {
            "id": iid,
            "type": "idea",
            "text": "帮我看看这个 logo 设计怎么样",
            "capture_mode": "think",
            "captured_at": NOW,
            "timezone": "Asia/Taipei",
            "attachments": [att],
        },
        expect=201,
    )

    # Before image upload finishes, think reply must NOT have run yet
    drain()
    assert dev("GET", f"/v1/items/{iid}/messages")["messages"] == []

    # After image upload finishes, extract_attachment runs first and then think reply runs with image + extracted text
    _upload(dev, att["id"], img_bytes)
    drain()

    msgs = dev("GET", f"/v1/items/{iid}/messages")["messages"]
    assert len(msgs) == 1
    assert msgs[0]["skill_id"] == "think"
    assert msgs[0]["status"] == "succeeded"

    # Find the think call (has hypothesis in schema) and verify it received image_url + extracted text
    think_calls = [
        c for c in stubs.Llm.calls
        if "hypothesis" in c["response_format"]["json_schema"]["schema"]["properties"]
    ]
    assert think_calls
    content = think_calls[-1]["messages"][1]["content"]
    assert isinstance(content, list)
    assert any(p.get("type") == "image_url" for p in content)
    text_part = "\n".join(p.get("text", "") for p in content if p.get("type") == "text")
    assert "夜班复查点" in text_part

