"""Check full, partial and absent text from loopback-only source fixtures."""
from datetime import datetime, timezone
import json
from pathlib import Path
import time
from urllib.error import HTTPError
from urllib.request import Request, urlopen
from uuid import uuid4
from isolated_service import CLI, PROFILE, IntegrationFixtures, isolated


def probe(service):
    token = None

    def call(path, body=None, method=None):
        data = json.dumps(body).encode() if body is not None else None
        headers = {"Content-Type": "application/json", "Idempotency-Key": str(uuid4())}
        if token:
            headers["Authorization"] = "Bearer " + token
        with urlopen(Request(service.url + "/v1" + path, data, headers, method=method), timeout=12) as response:
            return json.load(response)

    code = service.cmd(CLI, "pair-code").splitlines()[0]
    token = call("/pairing/claim", {"code": code, "device_id": str(uuid4()), "device_name": "synthetic-probe",
                                    "platform": "macos", "app_version": "1.0.0", "timezone": "Asia/Taipei"})["token"]
    settings = call("/settings")
    call("/settings", {"base_version": settings["version"], "personal_context": PROFILE}, "PATCH")
    evidence = {}
    full_id = None
    for route, expected in (("article", "full"), ("partial", "partial"), ("missing", "none")):
        key = str(uuid4())
        call("/items", {"id": key, "url": f"{service.fixture_url}/{route}",
                        "captured_at": datetime.now(timezone.utc).isoformat(), "timezone": "Asia/Taipei"})
        for _ in range(60):
            item = call("/items/" + key)
            extraction = item["extraction"]
            analysis = item["analysis"]
            if extraction["state"] == "failed" or analysis:
                break
            time.sleep(.25)
        observed = extraction["coverage"]
        assert observed == expected, (route, observed, extraction["state"], extraction.get("error_code"))
        row = {"coverage": observed, "analysis": analysis is not None, "verdict": analysis and analysis["verdict"],
               "reason": analysis and analysis["reason"], "error_code": extraction.get("error_code")}
        if expected == "none":
            assert analysis is None
        else:
            snap = call("/items/" + key + "/snapshot")
            contents = {p["id"]: p["text"] for p in snap["paragraphs"]}
            assert analysis["evidence"] and all(x["quote"] in contents[x["paragraph_id"]] for x in analysis["evidence"])
            row["quotes"] = len(analysis["evidence"])
            assert (analysis["verdict"] is None) == (expected == "partial")
            if expected == "partial":
                assert "补" in analysis["reason"] or "补" in analysis.get("limitations", "")
        evidence[route] = row
        if expected == "full":
            full_id = key
    assert IntegrationFixtures.profile_seen, "Profile never arrived in the article model input"
    evidence["personal_context"] = {"included_in_article_provider_request": True, "provider": "synthetic"}
    assert full_id
    vault = service.path / "obsidian"
    files = lambda: list(vault.rglob("*.md"))

    def draft():
        key = str(uuid4())
        item = call("/knowledge/drafts", {"id": key, "title": "隔离验收摘录", "targets": ["obsidian"],
                    "source": {"item_id": full_id, "paragraph_ids": []}})
        return "/knowledge/drafts/" + key, item

    path, item = draft()
    assert item["previews"][0]["diff"] and item["sources"] and not files()
    assert call(path + "/cancel", {})["status"] == "cancelled" and not files()
    path, item = draft()
    config = {"base_version": item["version"], "content_hashes": {"obsidian": "0" * 64}}
    try:
        call(path + "/confirm", config)
    except HTTPError as error:
        assert error.code == 409 and not files(), error.code
    else:
        raise AssertionError("Incorrect content hash accepted")
    config["content_hashes"]["obsidian"] = item["previews"][0]["content_hash"]
    call(path + "/confirm", config)

    def wait_status(path, expected):
        for _ in range(60):
            item = call(path)
            if item["status"] == expected:
                return item
            time.sleep(.2)
        raise AssertionError((expected, item["status"]))

    wait_status(path, "synced")
    assert len(files()) == 1 and "拾页" in files()[0].read_text()
    call(path + "/withdraw", {})
    wait_status(path, "withdrawn")
    assert not files()
    evidence["memory"] = {"preview_files": 0, "cancel_files": 0, "wrong_hash": 409,
                          "confirmed_files": 1, "after_withdraw": 0, "scope": "temporary empty vault"}

    for number in range(4):
        call("/items", {"id": str(uuid4()), "type": "task", "text": f"验收无日期事项 {number}",
                        "captured_at": datetime.now(timezone.utc).isoformat(), "timezone": "Asia/Taipei"})
    review = call("/review/today?timezone=Asia%2FTaipei")
    assert len(review["cards"]) == 3
    card = review["cards"][0]
    result = call(f"/review/cards/{card['id']}/action", {"action": "snooze"})
    assert result["status"] == "snoozed"
    assert all(i["id"] != card["id"] for i in call("/review/today?timezone=Asia%2FTaipei")["cards"])
    evidence["review"] = {"candidates": 4, "shown": 3, "removed_for_today": True, "real_day_elapsed": False}
    return evidence


if __name__ == "__main__":
    with isolated(0, 0) as service:
        content = probe(service)
    print(json.dumps(content, indent=2, ensure_ascii=False))
