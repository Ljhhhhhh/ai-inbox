"""Loopback-only deterministic provider and public-page fixture for Mac integration tests."""
import json
import re
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

QUOTE = "每条夜班交接异常都要注明负责人和复查时间"
KNOWLEDGE_QUOTE = "隔离知识查询使用铜制校验尺"
SPEECH_FIXTURE = "夜班交接，请核对负责人和复查时间。"


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def send_payload(self, payload, content_type):
        self.send_response(200)
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(payload)))
        self.end_headers()
        self.wfile.write(payload)

    def do_GET(self):
        if self.path.startswith("/article"):
            self.send_payload(
                ("<!doctype html><html lang=zh><title>夜班交接测试条目</title>"
                 "<article><h1>夜班交接测试条目</h1><p>" + QUOTE + "。"
                 "接班人逐项复述，发现责任人未定时应在交班前记录。"
                 "这篇文章仅用于孤立的 Mac 联调。内容来自测试夹具。"
                 "</p><p>原文记录、提炼与阅读建议需要分开保存。每个段落保留稳定标识。"
                 "团队可以按段核对哪些事项仍未闭环。</p></article></html>").encode(),
                "text/html; charset=utf-8",
            )
        else:
            self.send_error(404)

    def do_POST(self):
        if self.path == "/v1/audio/transcriptions":
            request = self.rfile.read(int(self.headers["Content-Length"]))
            # 服务端把录音压成 MP3 再上传
            if b'filename="' not in request or b"audio/mpeg" not in request:
                self.send_error(422)
                return
            self.send_payload(json.dumps({"text": SPEECH_FIXTURE}, ensure_ascii=False).encode(),
                              "application/json; charset=utf-8")
            return
        if self.path != "/v1/chat/completions":
            self.send_error(404)
            return
        request = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        fields = request["response_format"]["json_schema"]["schema"]["properties"]
        user = request["messages"][-1]["content"]
        if "key_points" in fields:
            line = next((x for x in user.splitlines() if QUOTE in x and x.startswith("[")), "")
            paragraph = re.match(r"\[([^ \]]+)", line)
            key = paragraph[1].rstrip(":") if paragraph else "p1"
            result = {"one_line": QUOTE, "summary": QUOTE + "。",
                      "key_points": [{"text": QUOTE + "。", "quotes": [{"paragraph_id": key, "quote": QUOTE}]}],
                      "category": "", "assessments": [], "relations": [],
                      "limitations": "合成验收样例。", "repository": None}
        elif "verdict_points" in fields:
            fine = {"supported": True, "problem": ""}
            result = {"verdict_one_line": fine, "verdict_summary": fine,
                      "verdict_points": [{"index": int(n), "supported": True} for n in re.findall(r"^要点 (\d+)：", user, re.M)],
                      "verdict_reasons": [{"dimension": x, "supported": True} for x in re.findall(r"^理由 ([^：]+)：", user, re.M)]}
        elif "answerable" in fields:
            number = None
            quote = KNOWLEDGE_QUOTE if KNOWLEDGE_QUOTE in user else QUOTE
            for marker, content in re.findall(r'name="片段 (\d+)">\n(.*?)</data-', user, re.S):
                if quote in content:
                    number = int(marker)
                    break
            if number is None:
                result = {"answerable": False, "answer": None, "points": [], "quotes": [], "gap": "没有找到相关依据。"}
            else:
                result = {"answerable": True, "answer": quote + f"。[{number}]",
                          "points": [{"text": quote, "kind": "source", "citations": [number]}],
                          "quotes": [{"n": number, "quote": quote}], "gap": None}
        elif "lead" in fields:
            rounds = user.count("夜班班长")
            result = {"lead": "继续核对这个使用场景。", "question": ("要先核对哪项字段？" if rounds else "谁负责核对？") + "第二个问题应被丢弃？",
                      "next_step": None}
        elif "value" in fields:
            result = {"value": "降低回拨次数", "cost": "每天记录一次", "feasibility": "先用单班试验",
                      "risks": ["转写有误"], "experiment": "先试一周", "next_question": "哪个班组先试？"}
        elif "hypothesis" in fields:
            result = {"hypothesis": "减少手动整理", "constraint": "人工复核", "question": "谁来核对？"}
        elif "text" in fields:
            result = {"text": "下一步可先核对负责人。", "citations": []}
        else:
            result = {name: None for name in fields}
        payload = {"choices": [{"message": {"content": json.dumps(result, ensure_ascii=False)}}],
                   "usage": {"prompt_tokens": 10, "completion_tokens": 10}}
        self.send_payload(json.dumps(payload, ensure_ascii=False).encode(), "application/json; charset=utf-8")


if __name__ == "__main__":
    import argparse
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=18763)
    args = parser.parse_args()
    ThreadingHTTPServer(("127.0.0.1", args.port), Handler).serve_forever()
