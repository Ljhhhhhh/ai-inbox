"""中文检索分词。PostgreSQL 没有内置中文分词，这里用汉字二元组加拉丁词，索引与查询共用。"""
import re

TOKEN = re.compile(r"[㐀-鿿豈-﫿]+|[a-z0-9_]+", re.I)
STOP = {"什么", "怎么", "哪些", "哪个", "如何", "可以", "我们", "你们", "他们", "这个", "那个", "一个", "是否", "需要",
        "the", "a", "an", "is", "of", "to", "and", "in", "what", "how", "for", "on", "are", "do", "does"}

WEAK = set("的了么吗呢吧啊该怎是在和与或及被把")


def tokens(text: str) -> list[str]:
    out: list[str] = []
    for m in TOKEN.finditer(text.lower()):
        t = m.group(0)
        if ord(t[0]) < 0x3400:
            out.append(t)
        elif len(t) == 1:
            out.append(t)
        else:
            out += [t[i:i + 2] for i in range(len(t) - 1)]
            out += list(t)  # 单字入索引，供单字查询
    return out


def query_tokens(text: str) -> list[str]:
    seen: dict[str, None] = {}
    for m in TOKEN.finditer(text.lower()):
        t = m.group(0)
        parts = [t] if ord(t[0]) < 0x3400 or len(t) == 1 else [t[i:i + 2] for i in range(len(t) - 1)]
        for p in parts:
            if p not in STOP:
                seen[p] = None
    return list(seen)


def term_weight(t: str) -> float:
    """含虚词的二元组多半是跨词切出来的，不应和实词同等影响覆盖率。"""
    return 0.3 if len(t) == 2 and set(t) & WEAK else 1.0


def tsv_input(text: str) -> str:
    return " ".join(tokens(text))
