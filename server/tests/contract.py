"""用导出的 OpenAPI 校验真实响应。"""
import re
from functools import lru_cache

from jsonschema import Draft202012Validator, FormatChecker

DATA = {"item": "Item", "message": "Message", "reminder": "Reminder", "question": "Question", "knowledge_draft": "Draft", "settings": "SettingsOut"}


@lru_cache
def spec():
    from shiye.main import app
    return app.openapi()


@lru_cache
def validator(name: str):
    return Draft202012Validator({"$ref": f"#/components/schemas/{name}", "components": spec()["components"]}, format_checker=FormatChecker())


def find(method: str, path: str):
    path = path.split("?")[0]
    best = [(p.count("{"), o) for p, o in spec()["paths"].items() if re.fullmatch(re.sub(r"\{\w+\}", "[^/]+", p), path) and method.lower() in o]
    return min(best, key=lambda x: x[0])[1][method.lower()] if best else None


def validate(method: str, path: str, status: int, body) -> None:
    op = find(method, path)
    if op is None:
        assert "error" in body
        return
    r = op["responses"].get(str(status))
    assert r, f"{method} {path} 未声明 {status}"
    ref = r["content"]["application/json"]["schema"]["$ref"].rsplit("/", 1)[1]
    validator(ref).validate(body)
    if ref == "Changes":
        for c in body["changes"]:
            if c["data"] is not None:
                validator(DATA[c["entity_type"]]).validate(c["data"])


def check(method, path, r) -> None:
    validate(method, path, r.status_code, r.json())
    assert not re.search(r'"\d{4}-\d\d-\d\dT[^"]*(?:\.\d+|\+00:00)', r.text), "时间须为秒级 UTC"
