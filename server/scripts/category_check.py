"""人工实测脚本：用当前配置的模型给固定样例分类，输出对错和准确率。

会真实调用模型并计入每日上限，需要已迁移的数据库（读取当前分类设置），不纳入 pytest。样例均为自拟内容。

用法：
  cd server && uv run python scripts/category_check.py [样例文件]
"""
import argparse
import json
import sys
from pathlib import Path
from uuid import uuid4

SAMPLES = Path(__file__).with_name("category_samples.json")


def load_samples(path: Path = SAMPLES) -> list[dict]:
    samples = json.loads(path.read_text("utf-8"))
    ids = set()
    for s in samples:
        if missing := [k for k in ("id", "title", "text", "expected") if not str(s.get(k) or "").strip()]:
            raise ValueError(f"样例缺少字段：{'、'.join(missing)}")
        if s["id"] in ids:
            raise ValueError(f"样例 id 重复：{s['id']}")
        ids.add(s["id"])
    return samples


def score(results: list[dict]) -> tuple[list[str], int, int]:
    """results 中 got 为 None 表示调用失败，计为错误；skipped 的样例不计入分母。返回 (输出行, 答对数, 计分数)。"""
    lines, right, total = [], 0, 0
    for r in results:
        if r.get("skipped"):
            lines.append(f"跳过  {r['id']}：当前设置里没有分类“{r['expected']}”")
            continue
        total += 1
        ok = r["got"] == r["expected"]
        right += ok
        got = r["got"] or f"调用失败（{r.get('error') or '未知'}）"
        lines.append(f"{'正确' if ok else '错误'}  {r['id']}：期望 {r['expected']}，得到 {got}")
    rate = f"{right / total:.0%}" if total else "无可计分样例"
    lines.append(f"准确率：{right}/{total}（{rate}）")
    return lines, right, total


def classify(sample: dict, prefs: dict) -> str:
    """与正式提炼用同一套提示词和分类匹配规则。"""
    from shiye import llm, processing

    dims, cats = processing.judgment_config(prefs)
    nonce = uuid4().hex[:12]
    parts = [llm.wrap("来源", f"标题：{sample['title']}\n类型：web\n正文范围：完整", nonce),
             llm.wrap("正文", f"[p1 section=1 text] {sample['text']}", nonce),
             llm.wrap("判断标准", processing.judgment_prompt(dims, cats, prefs["category_notes"]), nonce)]
    r, _ = llm.complete(processing.ArticleOut, processing.ARTICLE, "\n\n".join(parts), purpose="category_check",
                        version=processing.ARTICLE_VERSION)
    return processing.match_category(r.category.strip(), cats)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("samples", nargs="?", type=Path, default=SAMPLES)
    samples = load_samples(ap.parse_args().samples)

    from shiye import db
    from shiye.jobs import JobError
    from shiye.store import settings_row

    with db.tx() as conn:
        prefs = settings_row(conn)
    results = []
    for s in samples:
        if s["expected"] not in prefs["categories"]:
            results.append(s | {"got": None, "skipped": True})
            continue
        try:
            results.append(s | {"got": classify(s, prefs)})
        except JobError as e:
            results.append(s | {"got": None, "error": e.code})
    db.close_pool()
    lines, right, total = score(results)
    print("\n".join(lines))
    return 0 if total and right == total else 1


if __name__ == "__main__":
    sys.exit(main())
