"""真实智能体、转写与向量的端到端检查。只使用合成内容和公开页面。

用法：SHIYE_DATABASE_URL=… python scripts/real_check.py <base_url> [--audio 文件] [--record]
--record 会把结果录制为 contracts/fixtures/12 起的样例。
"""
import argparse
import hashlib
import json
import sys
import time
from pathlib import Path

sys.path.insert(0, str(Path(__file__).parent))
import record_fixtures as rf

p = argparse.ArgumentParser()
p.add_argument("base")
p.add_argument("--audio", type=Path)
p.add_argument("--article", required=True)
p.add_argument("--record", action="store_true")
a = p.parse_args()
rf.BASE = a.base
T0 = time.time()


def say(*x):
    print(f"[{time.time() - T0:6.1f}s]", *x, flush=True)


def until(d, path, ok, limit=420):
    end = time.time() + limit
    while time.time() < end:
        rec, out = d.call("GET", path)
        if ok(out):
            return rec, out
        time.sleep(1)
    raise SystemExit(f"超时：{path} {json.dumps(out, ensure_ascii=False)[:600]}")


def save(name, title, steps, notes=None):
    bad = [s["request"]["path"] for s in steps if s["response"]["status"] >= 500]
    assert not bad, bad
    if a.record:
        rf.save(name, title, steps, notes)


def settled(i):
    return i["processing"]["state"] in ("idle", "failed")


phone = rf.Device("示例手机", "android")
_, out = phone.call("POST", "/v1/pairing/claim", {"code": rf.code(), "device_id": phone.id, "device_name": phone.name, "platform": "android", "app_version": "1.0.0", "timezone": "Asia/Taipei"})
phone.token = out["token"]
caps = phone.call("GET", "/v1/capabilities")
say(json.dumps(caps[1]["ai"], ensure_ascii=False), caps[1]["transcription"]["available"], caps[1]["semantic_search"]["available"])
base = {"timezone": "Asia/Taipei"}

idea = rf.uid("real-idea")
phone.call("POST", "/v1/items", base | {"id": idea, "text": "能不能让班长说一段话，自动整理出夜班交接清单？最后再由本人核对。", "captured_at": "2026-12-19T01:48:00Z"}, "r-idea")
art = rf.uid("real-article")
s = [phone.call("POST", "/v1/items", base | {"id": art, "url": a.article, "captured_at": "2026-12-19T02:24:00Z"}, "r-art")[0]]
rec, it = until(phone, f"/v1/items/{art}", settled)
assert it["analysis"], it["processing"]
say("提炼", it["analysis"]["verdict_label"], it["analysis"]["one_line"], "|", it["analysis"]["reason"])
for r in it["analysis"]["recommended_sections"]:
    say("  推荐", r["section_index"], r["title"], r["reason"], "«", r["quote"], "»")
say("  关联", it["analysis"]["relations"], it["analysis"]["model"])
s += [rec, phone.call("GET", f"/v1/items/{art}/snapshot")[0]]
save("12_processed_article", "文章提取与提炼完成后的条目和原文快照", s, ["第 2 步为处理完成后的状态，客户端通常从同步流得到。"])

s = [phone.call("POST", f"/v1/items/{idea}/skill", {"skill_id": "grill_me", "reply_id": rf.uid("g1")}, "r-g1")[0]]
for n, text in enumerate(["接班的夜班班长，他常要回拨电话。", "不知道谁负责复查停机设备。"], 2):
    _, m = until(phone, f"/v1/items/{idea}/messages", lambda o: o["messages"][-1]["status"] in ("succeeded", "failed"))
    say("Grill", m["messages"][-1]["status"], m["messages"][-1]["text"])
    assert m["messages"][-1]["text"].count("？") <= 1
    s.append(phone.call("POST", f"/v1/items/{idea}/messages", {"id": rf.uid(f"u{n}"), "text": text, "reply_id": rf.uid(f"g{n}"), "skill_id": None, "selection": None}, f"r-u{n}")[0])
until(phone, f"/v1/items/{idea}/messages", lambda o: o["messages"][-1]["status"] in ("succeeded", "failed"))
for sk in ("value_feasibility", "conclusion"):
    s.append(phone.call("POST", f"/v1/items/{idea}/skill", {"skill_id": sk, "reply_id": rf.uid(sk)}, "r-" + sk)[0])
    rec, m = until(phone, f"/v1/items/{idea}/messages", lambda o: o["messages"][-1]["status"] in ("succeeded", "failed"))
    say(sk, m["messages"][-1]["status"], m["messages"][-1]["text"])
s.append(rec)
save("13_conversation", "Grill Me 两轮、价值与可行性、整理结论", s)

rec1, _ = phone.call("POST", f"/v1/items/{art}/messages", {"id": rf.uid("c1"), "text": "怎么用于夜班？", "reply_id": rf.uid("c2")}, "r-c1")
_, m = until(phone, f"/v1/items/{art}/messages", lambda o: o["messages"][-1]["status"] in ("succeeded", "failed"))
say("追问", m["messages"][-1]["text"], m["messages"][-1]["citations"])

s = []
for name, q in (("q1", "夜班交接要核对哪些信息？"), ("q2", "去年的年会在哪里举办？")):
    qid = rf.uid(name)
    s.append(phone.call("POST", "/v1/questions", {"id": qid, "question": q, "item_ids": None, "include_knowledge": False, "timezone": "Asia/Taipei"}, "r-" + name)[0])
    rec, o = until(phone, f"/v1/questions/{qid}", lambda o: o["status"] in ("succeeded", "failed"))
    say("问答", q, o["status"], o["grounded"], o["answer"], o["gap"], [c["quote"] for c in o["citations"]])
    s.append(rec)
assert s[1]["response"]["body"]["grounded"] and s[3]["response"]["body"]["grounded"] is False
s.append(phone.call("GET", "/v1/search?q=换班时怎么防止遗漏&limit=5")[0])
say("语义检索", s[-1]["response"]["body"]["mode_used"], [(h["title"], h["field"], h["matched_by"], h["score"]) for h in s[-1]["response"]["body"]["hits"]])
save("14_question_search", "有依据与无依据的问答，以及检索结果", s)

phone.call("POST", "/v1/items", base | {"id": rf.uid("undated"), "text": "整理供应商打样反馈", "captured_at": "2026-12-18T02:00:00Z"}, "r-undated")
phone.call("GET", "/v1/review/today")
time.sleep(12)
rec, o = phone.call("GET", "/v1/review/today")
for c in o["cards"]:
    say("回顾", c["kind"], c["reason"], c["insight"])
save("15_review", "今日回顾与能力说明", [rec, caps[0], phone.call("GET", "/v1/settings")[0], phone.call("GET", "/v1/skills")[0]])

if caps[1]["knowledge"][0]["available"]:
    did = rf.uid("draft")
    r1, d = phone.call("POST", "/v1/knowledge/drafts", {"id": did, "title": "夜班交接核对项", "text": None, "targets": ["obsidian"], "source": {"item_id": art, "message_id": None, "question_id": None, "paragraph_ids": []}}, "r-draft")
    r2, _ = phone.call("POST", f"/v1/knowledge/drafts/{did}/confirm", {"base_version": 1, "content_hashes": {"obsidian": d["previews"][0]["content_hash"]}}, "r-confirm")
    r3, d = until(phone, f"/v1/knowledge/drafts/{did}", lambda o: o["status"] not in ("writing",))
    say("精选", d["status"], d["writes"])
    save("16_knowledge", "精选草稿、确认与写入完成", [r1, r2, r3])

if a.audio:
    data, aid, vid = a.audio.read_bytes(), rf.uid("real-audio"), rf.uid("real-voice")
    r1, _ = phone.call("POST", "/v1/items", base | {"id": vid, "text": "", "captured_at": "2026-12-19T02:40:00Z", "attachments": [{"id": aid, "kind": "audio", "filename": "voice.m4a", "mime_type": "audio/mp4", "byte_size": len(data), "sha256": hashlib.sha256(data).hexdigest(), "duration_ms": 3000}]}, "r-voice")
    import httpx
    r = httpx.patch(f"{a.base}/v1/attachments/{aid}/content", content=data, headers={"Authorization": f"Bearer {phone.token}", "Upload-Offset": "0"}, trust_env=False)
    assert r.status_code == 200, r.text
    r2, v = until(phone, f"/v1/items/{vid}", settled)
    say("转写", v["transcription"], v["type"], v["title"], v["task"] and v["task"]["candidate"])
    save("17_voice_transcribed", "录音上传并转写后的条目", [r1, r2], ["录音二进制上传步骤未收录，格式见 07。"])
say("完成")
