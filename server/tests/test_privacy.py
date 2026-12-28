"""隐私政策公开页面与合规文本校验。"""
from pathlib import Path

from shiye import privacy

FORBIDDEN = ("端到端加密", "只有你能看到", "只有你可见", "零知识")


def test_privacy_page_returns_clean_html(http):
    r = http.get("/privacy")
    assert r.status_code == 200
    assert "text/html" in r.headers.get("content-type", "")
    text = r.text
    for required in ("浮标隐私政策", "中华人民共和国境内", "schema", "已备案", "提炼成功后", "提炼未成功", "30 天", "彻底注销", "自托管"):
        assert required in text, required
    for bad in FORBIDDEN:
        assert bad not in text, bad
    assert "border-left" not in text
    assert "/privacy" not in http.get("/v1/openapi.json").json()["paths"]


def test_privacy_markdown_matches_docs_file():
    doc = Path(__file__).resolve().parents[2] / "docs/privacy-policy.md"
    assert doc.is_file()
    content = doc.read_text("utf-8").strip()
    assert content == privacy.PRIVACY_MARKDOWN.strip()
    for bad in FORBIDDEN:
        assert bad not in content, bad
