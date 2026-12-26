"""对运行中的服务执行一组合成场景，把真实请求与响应录制到 contracts/fixtures/。

用法：SHIYE_FIXTURE_CODE=<配对码> python scripts/record_fixtures.py [base_url]
只可对空的测试环境运行。服务端须带 SHIYE_MCP_ENABLED=true 启动。令牌与配对码在写盘前替换为占位符。
"""
import hashlib
import json
import os
import subprocess
import sys
import uuid
from pathlib import Path

import httpx

BASE = sys.argv[1] if len(sys.argv) > 1 else "http://127.0.0.1:18741"
OUT = Path(__file__).resolve().parents[2] / "contracts" / "fixtures"
NS = uuid.UUID("5c1e1a52-0000-4000-8000-000000000000")


def uid(name: str) -> str:
    return str(uuid.uuid5(NS, name))


def code() -> str:
    return subprocess.run([sys.executable, "-m", "shiye.cli", "pair-code"], capture_output=True, text=True,
                          check=True).stdout.splitlines()[0]


class Device:
    def __init__(self, name: str, platform: str):
        self.name, self.platform, self.id, self.token = name, platform, uid("device-" + platform), None

    def call(self, method: str, path: str, body=None, op: str | None = None, *, data: bytes | None = None, headers=None):
        h = dict(headers or {})
        if self.token:
            h["Authorization"] = f"Bearer {self.token}"
        if op:
            h["Idempotency-Key"] = uid("op-" + op)
        r = httpx.request(method, BASE + path, json=body, content=data, headers=h, trust_env=False, timeout=30)
        shown = {k: ("Bearer <device_token>" if k == "Authorization" else v) for k, v in h.items()}
        out = r.json()
        rec = {"device": self.platform,
               "request": {"method": method, "path": path, "headers": shown, "body": body},
               "response": {"status": r.status_code,
                            "headers": {k: v for k, v in (("Idempotent-Replay", r.headers.get("Idempotent-Replay")),) if v},
                            "body": json.loads(json.dumps(out))}}
        if data is not None:
            rec["request"]["body_bytes_utf8"] = data.decode()
        if "token" in out:
            rec["response"]["body"]["token"] = "shy_<redacted>"
        if body and "code" in body:
            rec["request"]["body"] = {**body, "code": "<pairing_code>"}
        return rec, out


def save(name: str, title: str, steps: list, notes: list[str] | None = None) -> None:
    OUT.mkdir(parents=True, exist_ok=True)
    (OUT / f"{name}.json").write_text(json.dumps(
        {"name": name, "title": title, "contract_version": "1.0", "notes": notes or [], "steps": steps},
        ensure_ascii=False, indent=2) + "\n", "utf-8")
    print(name, [s["response"]["status"] for s in steps])


def agent_record(mac: Device) -> None:
    token = subprocess.run([sys.executable, "-m", "shiye.cli", "agent-add", "Claude Code", "--access", "manage"],
                           capture_output=True, text=True, check=True).stdout.strip()
    r = httpx.post(BASE + "/mcp", trust_env=False, timeout=30,
                   headers={"Authorization": f"Bearer {token}", "Accept": "application/json, text/event-stream"},
                   json={"jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": {"name": "save_record", "arguments": {
                       "type": "idea", "title": "夜班交接结论", "text": "交接单只写未闭环事项，每条写明负责人。"}}})
    item_id = r.json()["result"]["structuredContent"]["id"]
    save("19_agent_record", "Agent 经 MCP 存入的记录带 created_by_agent，设备列表里的 Agent 带 kind 与 access",
         [mac.call("GET", f"/v1/items/{item_id}")[0], mac.call("GET", "/v1/devices")[0]],
         ["旧客户端忽略这几个字段即可。记录时间取自录制当时。"])


def main() -> None:
    phone, mac = Device("示例手机", "android"), Device("示例 Mac", "macos")
    steps = []
    for d, c in ((phone, os.environ.get("SHIYE_FIXTURE_CODE") or code()), (mac, None)):
        c = c or phone.call("POST", "/v1/pairing/codes")[1]["code"]
        rec, out = d.call("POST", "/v1/pairing/claim", {
            "code": c, "device_id": d.id, "device_name": d.name, "platform": d.platform, "app_version": "1.0.0",
            "timezone": "Asia/Taipei"})
        d.token = out["token"]
        steps.append(rec)
    steps.append(phone.call("PATCH", "/v1/devices/me", {"notification_permission": "granted"}, "perm")[0])
    bad = Device("未知设备", "other")
    steps.append(bad.call("POST", "/v1/pairing/claim", {
        "code": "AAAA-AAAA", "device_id": bad.id, "device_name": bad.name, "platform": "other", "timezone": "UTC"})[0])
    steps.append(bad.call("GET", "/v1/devices")[0])
    save("01_pairing", "两台设备配对、上报通知权限，以及无效配对码和缺少令牌", steps)

    idea = {"id": uid("idea"), "type": None, "text": "能不能让班长说一段话，自动整理出夜班交接清单？最后再由本人核对。",
            "url": None, "title": None, "note": "", "capture_mode": "save_only", "captured_at": "2026-12-19T01:48:00Z",
            "timezone": "Asia/Taipei", "allow_duplicate": False, "attachments": []}
    r1, _ = phone.call("POST", "/v1/items", idea, "create-idea")
    r2, _ = phone.call("POST", "/v1/items", idea, "create-idea")
    r3, _ = phone.call("POST", "/v1/items", idea, "create-idea-after-queue-rebuild")
    r4, _ = phone.call("POST", "/v1/items", {**idea, "text": "换了内容"}, "create-idea")
    save("02_offline_retry_dedup", "离线收录恢复后重发：同操作 ID 返回首次结果，同条目 ID 不会产生第二条", [r1, r2, r3, r4], [
        "第 2 步带 Idempotent-Replay: true，响应体与第 1 步完全一致。",
        "第 3 步是操作 ID 丢失后用同一条目 ID 重发，result 为 exists。",
        "第 4 步同一操作 ID 配不同内容，属于客户端缺陷，不应重试。"])

    link = {"id": uid("article"), "text": "看看夜班能不能用 https://example.invalid/handover?utm_source=demo",
            "captured_at": "2026-12-19T02:24:00Z", "timezone": "Asia/Taipei"}
    dup = {"id": uid("article-duplicate"), "text": "", "url": "https://example.invalid/handover", "note": "Mac 上又看到了",
           "captured_at": "2026-12-19T02:30:00Z", "timezone": "Asia/Taipei"}
    save("03_duplicate_link", "两端收录同一链接，附言并入已有条目", [
        phone.call("POST", "/v1/items", link, "create-article")[0], mac.call("POST", "/v1/items", dup, "create-dup")[0]],
        ["第 2 步返回 200 且 result 为 duplicate，客户端以 item 替换本地的 merged_from。"])

    task = {"id": uid("task"), "text": "明天下午提醒我核对试产清单", "captured_at": "2035-12-19T01:15:00Z",
            "timezone": "Asia/Taipei"}
    tid = task["id"]
    s = [phone.call("POST", "/v1/items", task, "create-task")[0]]
    rec, rem = phone.call("PUT", f"/v1/items/{tid}/reminder", {
        "base_version": 0, "remind_at": "2035-12-20T07:00:00Z", "timezone": "Asia/Taipei"}, "confirm")
    s.append(rec)
    s.append(phone.call("POST", f"/v1/reminders/{rem['id']}/deliveries", {
        "plan_version": 1, "state": "registered", "detail": None, "occurred_at": "2026-12-19T02:36:03Z"}, "reg-1")[0])
    s.append(mac.call("PUT", f"/v1/items/{tid}/reminder", {
        "base_version": 1, "remind_at": "2035-12-20T08:00:00Z", "timezone": "Asia/Taipei"}, "mac-postpone")[0])
    s.append(phone.call("PUT", f"/v1/items/{tid}/reminder", {
        "base_version": 1, "remind_at": "2035-12-20T09:00:00Z", "timezone": "Asia/Taipei"}, "phone-stale-postpone")[0])
    s.append(phone.call("POST", f"/v1/reminders/{rem['id']}/deliveries", {
        "plan_version": 1, "state": "delivered", "detail": None, "occurred_at": "2026-12-19T02:40:00Z"}, "stale-delivery")[0])
    s.append(phone.call("POST", f"/v1/reminders/{rem['id']}/deliveries", {
        "plan_version": 2, "state": "registered", "detail": None, "occurred_at": "2026-12-19T02:41:00Z"}, "reg-2")[0])
    save("04_reminder_stale_postpone", "待办确认、登记、Mac 延期后手机用旧版本延期被拒，再按新计划登记", s, [
        "第 1 步只有 candidate，此时不得安排通知。",
        "第 5 步 409 version_conflict，details.current 是现行 Reminder。",
        "第 6 步 409 stale_plan，旧计划的送达回报不被接受。"])

    s = [phone.call("POST", f"/v1/items/{tid}/task-status", {"status": "done"}, "done")[0],
         mac.call("PUT", f"/v1/items/{tid}/reminder", {
             "base_version": 2, "remind_at": "2035-12-21T08:00:00Z", "timezone": "Asia/Taipei"}, "late-postpone")[0],
         mac.call("GET", f"/v1/items/{tid}")[0]]
    save("05_done_wins", "完成优先：手机完成后，Mac 迟到的改期被拒，提醒不复活", s)

    iid = idea["id"]
    s = [phone.call("PATCH", f"/v1/items/{iid}", {"base_version": 1, "note": "手机写的补充"}, "note-phone")[0],
         mac.call("PATCH", f"/v1/items/{iid}", {"base_version": 1, "title": "用语音做夜班交接"}, "title-mac")[0],
         mac.call("PATCH", f"/v1/items/{iid}", {"base_version": 1, "note": "Mac 写的补充"}, "note-mac")[0]]
    cid = s[2]["response"]["body"]["error"]["details"]["conflict_ids"][0]
    s.append(mac.call("POST", f"/v1/items/{iid}/conflicts/{cid}/resolve", {
        "base_version": 3, "choice": "merged", "text": "手机写的补充\nMac 写的补充"}, "resolve")[0])
    save("06_edit_conflict", "不同字段自动合并，同一字段冲突保留两份后合并", s)

    data = "合成音频占位内容，仅用于验证上传".encode()
    aid = uid("voice-attachment")
    voice = {"id": uid("voice"), "text": "", "captured_at": "2026-12-19T01:50:00Z", "timezone": "Asia/Taipei",
             "attachments": [{"id": aid, "kind": "file", "filename": "sample.txt", "mime_type": "text/plain",
                              "byte_size": len(data), "sha256": hashlib.sha256(data).hexdigest(), "duration_ms": None}]}
    cut = len("合成音频".encode())
    path = f"/v1/attachments/{aid}/content"
    s = [phone.call("POST", "/v1/items", voice, "create-voice")[0],
         phone.call("PATCH", path, data=data[:cut], headers={"Upload-Offset": "0"})[0],
         phone.call("PATCH", path, data=data[:cut], headers={"Upload-Offset": "0"})[0],
         phone.call("GET", f"/v1/attachments/{aid}")[0],
         phone.call("PATCH", path, data=data[cut:], headers={"Upload-Offset": str(cut)})[0]]
    save("07_resumable_upload", "附件分块上传，中断后按 uploaded_bytes 续传", s,
         ["用文本文件代替录音，避免样例携带二进制。", "第 3 步重复发送首块，返回 409 offset_mismatch 和应续传的位置。"])

    vid = voice["id"]
    s = [mac.call("DELETE", f"/v1/items/{vid}", op="delete")[0],
         mac.call("DELETE", f"/v1/items/{vid}", op="delete")[0],
         phone.call("PATCH", f"/v1/items/{vid}", {"base_version": 1, "title": "离线改的标题"}, "edit-deleted")[0],
         phone.call("POST", "/v1/items", voice, "recreate-deleted")[0],
         phone.call("GET", "/v1/sync/changes?cursor=&limit=200")[0]]
    save("08_delete_tombstone", "Mac 删除后，手机迟到的修改与重建都被拒，同步流给出墓碑", s)

    s, cur = [], ""
    for _ in range(20):
        rec, out = phone.call("GET", f"/v1/sync/changes?cursor={cur}&limit=2")
        s.append(rec)
        cur = out["next_cursor"]
        if not out["has_more"]:
            break
    s.append(phone.call("GET", f"/v1/sync/changes?cursor={cur}&limit=2")[0])
    s.append(phone.call("GET", "/v1/sync/changes?cursor=oldepoch.5&limit=2")[0])
    save("09_sync_pagination", "空游标全量翻页，拉平后无变更，失效游标返回 410", s)

    base = phone.call("GET", "/v1/sync/changes?cursor=&limit=200")[0]
    body = base["response"]["body"]
    first = next(c for c in body["changes"] if c["entity_type"] == "item" and c["op"] == "upsert")
    first["future_change_field"] = {"nested": [1, 2, 3]}
    first["data"]["future_item_field"] = "客户端应忽略"
    first["data"]["source"]["kind"] = "future_source"
    first["data"]["processing"]["state"] = "future_state"
    body["changes"].insert(0, {"entity_type": "future_entity", "entity_id": uid("future"), "op": "upsert", "version": 1,
                               "data": {"anything": True}, "merged_into": None, "changed_at": "2026-12-19T03:00:00Z"})
    body["future_top_level_field"] = None
    save("10_unknown_fields", "向前兼容：未知字段、未知枚举值和未知实体类型", [base],
         ["本文件由真实响应人工加入未来字段得到，解码必须成功，未知实体跳过但游标照常前进。"])

    agent_record(mac)

    s = [phone.call("DELETE", f"/v1/devices/{mac.id}", op="revoke-mac")[0], mac.call("GET", "/v1/items")[0]]
    save("11_revoked_device", "撤销设备后立即失去访问权", s)


if __name__ == "__main__":
    main()
