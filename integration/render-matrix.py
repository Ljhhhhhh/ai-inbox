"""Attach one concrete local disposition to each original QA matrix ID."""
from collections import Counter
from html.parser import HTMLParser
from pathlib import Path

HERE = Path(__file__).resolve().parent


class Matrix(HTMLParser):
    def __init__(self):
        super().__init__()
        self.rows = []
        self.row = None

    def handle_starttag(self, tag, attrs):
        if tag == "tr" and "data-id" in dict(attrs):
            self.row = []
            self.rows.append(self.row)
        if tag == "td" and self.row is not None:
            self.row.append("")

    def handle_endtag(self, tag):
        if tag == "tr":
            self.row = None

    def handle_data(self, data):
        if self.row:
            self.row[-1] += data


def main():
    matrix = Matrix()
    matrix.feed((HERE.parent / "qa/acceptance-matrix.html").read_text(encoding="utf-8"))
    results = {}
    for line in (HERE / "matrix-results.tsv").read_text(encoding="utf-8").splitlines():
        if not line or line.startswith("#"):
            continue
        keys, status, detail = line.split("\t")
        for key in keys.split():
            assert key not in results, key
            results[key] = (status, detail)
    assert len(matrix.rows) == len(results) and {r[0] for r in matrix.rows} == set(results)
    counts = Counter(value[0] for value in results.values())
    print("# 拾页 V1 本地验收矩阵\n")
    print("，".join(f"{status} {n} 项" for status, n in counts.items()) + "。逐项以本轮记录为准。\n")
    print("| 编号 | 原验收项 | 本地结果 | 证据与缺口 |\n|---|---|---|---|")
    for key, title, *_ in matrix.rows:
        status, detail = results[key]
        print(f"| {key} | {title} | {status} | {detail} |")


if __name__ == "__main__":
    main()
