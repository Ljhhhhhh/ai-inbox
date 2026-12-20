"""Record only synthetic operation outcomes and the Mac deletion cache state."""
import argparse
import json
from pathlib import Path
from urllib.parse import parse_qs, urlsplit


def collect(run, marker):
    allowed_paths = ("/v1/items", "/v1/reminders", "/v1/sync/changes", "/v1/attachments", "/v1/questions", "/v1/knowledge/drafts")
    events = []
    for line in (run / "net.jsonl").read_text().splitlines():
        event = json.loads(line)
        url = urlsplit(event["path"])
        if not url.path.startswith(allowed_paths):
            continue
        if url.path.endswith("sync/changes") and not (event.get("changes") or event.get("fault")):
            continue
        if url.path.endswith("sync/changes"):
            details = {"cursor": parse_qs(url.query).get("cursor", [None])[0],
                       "forwarded_limit": parse_qs(urlsplit(event.get("forwarded_path") or "").query).get("limit", [None])[0]}
        else:
            if event["method"] == "GET":
                continue
            details = {}
        fields = ("t", "client", "method", "operation", "bytes", "status", "replay", "fault", "code", "changes", "has_more", "next_cursor")
        events.append({k: event[k] for k in fields if k in event and event[k] is not None} | {"path": url.path} | details)
    data = json.loads((run / "mac-library/library.json").read_text())
    mac = {"visible_marker_count": sum(marker in row.get("originalText", "") for row in data.get("entries", [])),
           "deleted_entries": sum(bool(row.get("deleted")) for row in data.get("entries", [])),
           "deleted_body_nonempty": sum(bool(row.get("deleted") and row.get("originalText")) for row in data.get("entries", [])),
           "active_cache_entries": len(data.get("remoteEntries", []))}
    return {"events": events, "mac_cache": mac}


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("run", type=Path)
    parser.add_argument("marker")
    args = parser.parse_args()
    path = args.run.resolve()
    if path.parent != Path("/private/tmp") or not path.name.startswith("shiye-candidate."):
        parser.error("Only the isolated candidate runtime directory may be read")
    print(json.dumps(collect(path, args.marker), ensure_ascii=False, indent=2))
