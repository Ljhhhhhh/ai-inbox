"""Loopback fault proxy: one port per client so each device's network can be cut on its own.

Control file (JSON, re-read on every request):
  {"mac": {"cut": false, "page_limit": null, "drop_once": [["POST", "/v1/items"]],
           "truncate_upload_once": null, "cut_on": null, "sync_502_once": true}, "android": {...}}
cut_on ([method, path regex]) takes this client offline just before the first matching request
reaches the server, and keeps it offline until the control file is rewritten.
pages_then_cut (N) lets N sync pages through and then takes the client offline.
drop_once forwards the request to the server and then loses the response.
truncate_upload_once forwards only N bytes of one attachment chunk and loses the response.
sync_502_once returns an HTML 502 for the next GET /v1/sync/changes without forwarding it.
The JSONL log never contains headers other than the operation ID and replay flag, or any body.
"""
import argparse
import hashlib
import http.client
import json
import re
import socket
import threading
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlsplit

LOCK = threading.Lock()


def make_handler(name, upstream_port, control, log):
    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.0"

        def log_message(self, *_):
            pass

        def rules(self):
            try:
                return json.loads(control.read_text()).get(name, {})
            except (OSError, ValueError):
                return {}

        def consume(self, key, match=None):
            with LOCK:
                try:
                    state = json.loads(control.read_text())
                except (OSError, ValueError):
                    return None
                value = state.get(name, {}).get(key)
                if key == "drop_once":
                    for rule in value or []:
                        if rule[0] == self.command and re.search(rule[1], self.path):
                            value.remove(rule)
                            control.write_text(json.dumps(state))
                            return rule
                    return None
                if value is not None and match:
                    state[name][key] = None
                    control.write_text(json.dumps(state))
                    return value
                return None

        def record(self, **extra):
            entry = {"t": round(time.time(), 3), "client": name, "method": self.command, "path": self.path} | extra
            with LOCK, log.open("a") as out:
                out.write(json.dumps(entry, ensure_ascii=False) + "\n")

        def sever(self):
            self.close_connection = True
            try:
                self.connection.shutdown(socket.SHUT_RDWR)
            except OSError:
                pass

        def handle_any(self):
            rules = self.rules()
            body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
            operation = self.headers.get("Idempotency-Key")
            meta = {"operation": operation, "bytes": len(body),
                    "body_sha256": hashlib.sha256(body).hexdigest()[:16] if body else None}
            if self.headers.get("Upload-Offset") is not None:
                meta["upload_offset"] = int(self.headers["Upload-Offset"])
            gate = rules.get("cut_on")
            if gate and gate[0] == self.command and re.search(gate[1], self.path):
                with LOCK:
                    state = json.loads(control.read_text())
                    state[name].update(cut=True, cut_on=None)
                    control.write_text(json.dumps(state))
                rules["cut"] = True
            if rules.get("pages_then_cut") is not None and self.path.startswith("/v1/sync/changes"):
                with LOCK:
                    state = json.loads(control.read_text())
                    left = state[name]["pages_then_cut"]
                    state[name].update(pages_then_cut=left - 1 if left else None, cut=not left)
                    control.write_text(json.dumps(state))
                rules["cut"] = not left
            if rules.get("cut"):
                self.record(fault="cut", **meta)
                return self.sever()
            path = self.path
            if (self.command == "GET" and path.partition("?")[0] == "/v1/sync/changes"
                    and rules.get("sync_502_once") is True and self.consume("sync_502_once", match=True)):
                payload = b"<html><head><title>502 Bad Gateway</title></head><body><h1>502 Bad Gateway</h1></body></html>"
                cursor = parse_qs(urlsplit(path).query, keep_blank_values=True).get("cursor", [""])[0]
                self.record(status=502, cursor=cursor, fault="sync_502_once", **meta)
                self.send_response(502)
                self.send_header("Content-Type", "text/html")
                self.send_header("Content-Length", str(len(payload)))
                self.end_headers()
                try:
                    self.wfile.write(payload)
                except OSError:
                    pass
                return
            if rules.get("page_limit") and path.startswith("/v1/sync/changes"):
                path = re.sub(r"limit=\d+", f"limit={rules['page_limit']}", path)
            headers = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "connection", "content-length")}
            truncated = None
            if self.command == "PATCH" and "/content" in path:
                truncated = self.consume("truncate_upload_once", match=True)
                if truncated:
                    body = body[:truncated]
            if body:
                headers["Content-Length"] = str(len(body))
            upstream = http.client.HTTPConnection("127.0.0.1", upstream_port, timeout=45)
            try:
                upstream.request(self.command, path, body=body or None, headers=headers)
                response = upstream.getresponse()
                payload = response.read()
            except OSError:
                self.record(fault="upstream_unreachable", **meta)
                return self.sever()
            finally:
                upstream.close()
            meta.update(status=response.status, replay=response.getheader("Idempotent-Replay") == "true",
                        forwarded_path=path if path != self.path else None)
            if response.status >= 400:
                try:
                    meta["code"] = json.loads(payload)["error"]["code"]
                except (ValueError, KeyError, TypeError):
                    pass
            if path.startswith("/v1/sync/changes") and response.status == 200:
                page = json.loads(payload)
                meta.update(changes=len(page["changes"]), has_more=page["has_more"], next_cursor=page["next_cursor"])
            if truncated:
                self.record(fault="truncated_upload_response_lost", forwarded_bytes=len(body), **meta)
                return self.sever()
            if self.consume("drop_once"):
                self.record(fault="response_lost", **meta)
                return self.sever()
            self.record(**meta)
            self.send_response(response.status)
            for key, value in response.getheaders():
                if key.lower() not in ("content-length", "connection", "transfer-encoding", "server", "date"):
                    self.send_header(key, value)
            self.send_header("Content-Length", str(len(payload)))
            self.end_headers()
            try:
                self.wfile.write(payload)
            except OSError:
                pass

        do_GET = do_POST = do_PUT = do_PATCH = do_DELETE = handle_any

    return Handler


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--upstream", type=int, default=18791)
    parser.add_argument("--mac", type=int, default=18793)
    parser.add_argument("--android", type=int, default=18794)
    parser.add_argument("--run", type=Path, default=Path("/tmp/shiye-int-run"))
    args = parser.parse_args()
    args.run.mkdir(parents=True, exist_ok=True)
    control, log = args.run / "net.json", args.run / "net.jsonl"
    control.write_text(json.dumps({"mac": {}, "android": {}}))
    servers = [ThreadingHTTPServer(("127.0.0.1", port), make_handler(name, args.upstream, control, log))
               for name, port in (("mac", args.mac), ("android", args.android))]
    for server in servers[1:]:
        threading.Thread(target=server.serve_forever, daemon=True).start()
    servers[0].serve_forever()
