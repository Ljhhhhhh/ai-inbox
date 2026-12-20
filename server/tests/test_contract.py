"""contracts/ 中交付给双端的文件必须与服务端一致。"""
import json
import re
from pathlib import Path

import pytest
from contract import spec, validate

CONTRACTS = Path(__file__).resolve().parents[2] / "contracts"
FIXTURES = sorted((CONTRACTS / "fixtures").glob("*.json"))


def test_openapi_is_current():
    assert json.loads((CONTRACTS / "openapi.json").read_text("utf-8")) == json.loads(json.dumps(spec())), \
        "接口已变，请执行 shiye openapi ../contracts/openapi.json"


def test_every_endpoint_is_documented():
    doc = re.sub(r"\{\w+\}", "{}", (CONTRACTS / "v1.md").read_text("utf-8"))
    missing = [p for p in spec()["paths"] if re.sub(r"\{\w+\}", "{}", p) not in doc]
    assert not missing


@pytest.mark.parametrize("path", FIXTURES, ids=lambda p: p.stem)
def test_fixture_matches_openapi(path):
    d = json.loads(path.read_text("utf-8"))
    assert d["name"] == path.stem and d["steps"]
    raw = path.read_text("utf-8")
    assert not re.search(r"shy_[A-Za-z0-9_-]{10,}|/Users/|/private/", raw), "样例不得含令牌或本机路径"
    if path.stem == "10_unknown_fields":  # 有意加入了未来字段，只供客户端解码
        return
    for s in d["steps"]:
        validate(s["request"]["method"], s["request"]["path"], s["response"]["status"], s["response"]["body"])
