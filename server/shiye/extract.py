"""把网页转成纯文本段落。输入视为不可信数据，只产出文本，不保留 HTML。"""
import re


def numbered(blocks: list[tuple[str, str]]) -> list[dict]:
    out, section = [], 1
    for kind, text in blocks:
        text = text.replace("\x00", "").strip()
        if kind != "code":
            text = re.sub(r"[ \t\u00a0\u200b]+", " ", text).strip()
        if not text:
            continue
        if kind == "heading" and out:
            section += 1
        n = len(out) + 1
        out.append({"id": f"p{n}", "index": n, "section_index": section, "kind": kind, "text": text})
    # 没有小标题时逐段编号，“第 N 段”与读者看到的一致
    if not any(p["kind"] == "heading" for p in out):
        for p in out:
            p["section_index"] = p["index"]
    return out


def paragraphs_from_text(text: str) -> list[dict]:
    blocks: list[tuple[str, str]] = []
    text = text.replace("\r\n", "\n")
    for block in re.split(r"(```[\s\S]*?```)", text):
        if block.startswith("```"):
            blocks.append(("code", re.sub(r"^```[^\n]*\n?|```$", "", block)))
            continue
        for para in re.split(r"\n\s*\n" if "\n\n" in block or re.search(r"\n\s+\n", block) else r"\n", block):
            para = para.strip()
            if m := re.match(r"^#{1,6}\s+(.+)", para):
                blocks.append(("heading", m.group(1).strip("# ")))
                rest = para[m.end():].strip()
                if rest:
                    blocks.append(("text", rest))
            elif re.match(r"^\s*([-*+]|\d+[.)])\s", para):
                blocks.append(("list", para))
            elif para.startswith(">"):
                blocks.append(("quote", re.sub(r"(?m)^>\s?", "", para)))
            elif para:
                blocks.append(("text", para))
    return numbered(blocks)


BLOCK = {"p", "section", "div", "article", "main", "ab", "table", "row", "tr", "td", "th", "cell", "figure", "ul", "ol",
         "list", "blockquote", "header", "footer"}
HEAD = {"h1", "h2", "h3", "h4", "h5", "h6", "head"}
SKIP = {"script", "style", "noscript", "svg", "iframe", "form", "button", "template", "graphic", "img"}


def blocks_from_article(root) -> list[tuple[str, str]]:
    """按文档顺序切分块级内容，兼容 HTML 与 trafilatura 的 XML。"""
    out: list[tuple[str, str]] = []
    buf: list[str] = []
    state = {"kind": "text"}

    def flush():
        for line in "".join(buf).split("\n") if state["kind"] != "code" else ["".join(buf)]:
            line = line.strip("\n") if state["kind"] == "code" else " ".join(line.split())
            if line:
                out.append((state["kind"], line))
        buf.clear()

    def scoped(el, kind):
        flush()
        prev, state["kind"] = state["kind"], kind
        walk(el)
        flush()
        state["kind"] = prev

    def walk(el):
        if el.text:
            buf.append(el.text)
        for c in el:
            tag = c.tag if isinstance(c.tag, str) else ""
            tag = tag.rsplit("}", 1)[-1].lower()
            if not tag or tag in SKIP:
                pass
            elif tag in ("br", "lb"):
                buf.append("\n")
            elif tag in HEAD:
                scoped(c, "heading")
            elif tag in ("li", "item"):
                scoped(c, "list")
            elif tag in ("blockquote", "quote"):
                scoped(c, "quote")
            elif tag in ("pre", "code") and (tag == "pre" or "\n" in "".join(c.itertext())):
                scoped(c, "code")
            elif tag in BLOCK:
                scoped(c, state["kind"])
            else:
                walk(c)
            if c.tail:
                buf.append(c.tail)

    walk(root)
    flush()
    # 公众号常用短而独立的序号行，合并到下一行
    merged: list[tuple[str, str]] = []
    for kind, text in out:
        if merged and re.fullmatch(r"[\d一二三四五六七八九十]{1,3}[、.．]?", merged[-1][1]) and kind == merged[-1][0] != "code":
            merged[-1] = (kind, f"{merged[-1][1]} {text}")
        else:
            merged.append((kind, text))
    return merged
