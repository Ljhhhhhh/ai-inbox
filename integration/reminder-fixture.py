"""Create one synthetic reminder on the isolated candidate service at real wall-clock time."""
from datetime import datetime, timedelta, timezone
import argparse
import json
import os
from pathlib import Path
import subprocess
from urllib.request import Request, urlopen
from uuid import uuid4

ROOT = Path(__file__).resolve().parent.parent
TITLE = "quartz isolated reminder 812"


def main(run, seconds):
    service = (run / "service.log").read_text().splitlines()[0].split()
    assert service[:2] == ["http://127.0.0.1:18941", "18942"]
    env = dict(PATH=os.environ["PATH"], HOME=str(run), SHIYE_RUN_DIR=str(run),
               SHIYE_DATA_DIR=str(run / "cli-data"), PYTHONDONTWRITEBYTECODE="1",
               SHIYE_DATABASE_URL="postgresql://shiye@127.0.0.1:18942/shiye")
    code = subprocess.check_output([ROOT / "server/.venv/bin/shiye", "pair-code"], cwd=ROOT / "server",
                                   env=env, text=True).splitlines()[0]
    token = None

    def send(path, body, method="POST"):
        headers = {"Idempotency-Key": str(uuid4()), "Content-Type": "application/json"}
        if token:
            headers["Authorization"] = "Bearer " + token
        req = Request(service[0] + "/v1" + path, data=json.dumps(body).encode(), headers=headers, method=method)
        with urlopen(req, timeout=8) as response:
            return json.load(response)

    token = send("/pairing/claim", {"code": code, "device_id": str(uuid4()), "device_name": "synthetic-reminder-fixture",
                                    "platform": "macos", "app_version": "1.0.0", "timezone": "Asia/Taipei"})["token"]
    item = str(uuid4())
    now = datetime.now(timezone.utc)
    send("/items", {"id": item, "type": "task", "text": TITLE, "captured_at": now.isoformat(), "timezone": "Asia/Taipei"})
    due = (now + timedelta(seconds=seconds)).isoformat()
    send(f"/items/{item}/reminder", {"base_version": 0, "remind_at": due, "timezone": "Asia/Taipei"}, "PUT")
    print(json.dumps({"title": TITLE, "item_id": item, "due_utc": due, "lead_seconds": seconds}, ensure_ascii=False))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("run", type=Path)
    parser.add_argument("--seconds", type=int, default=120)
    args = parser.parse_args()
    run = args.run.resolve()
    if run.parent != Path("/private/tmp") or not run.name.startswith("shiye-candidate.") or not 60 <= args.seconds <= 600:
        parser.error("Use the isolated candidate runtime and a real 60–600-second reminder")
    main(run, args.seconds)
