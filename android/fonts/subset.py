"""把霞鹜文楷裁成安卓新界面要用的字：GB2312 全部汉字和符号、《通用规范汉字表》8105 字、
Big5 第一级常用繁体字，加拉丁字母、常用标点和几个口语字。

用法（在 android/ 下）：
    uvx --from fonttools python fonts/subset.py <LXGWWenKai 所在目录>

原字体按 SIL OFL 1.1 授权，保留字体名不能用在改动过的版本上，所以这里把内部名称改成 Shiye Kai，
版权和许可说明原样保留。许可全文见 app/src/sunset/assets/licenses/OFL-LXGWWenKai.txt。
"""
import pathlib
import sys

from fontTools.subset import Options, Subsetter
from fontTools.ttLib import TTFont


FONTS = pathlib.Path(__file__).resolve().parent
EXTRA = "™✓–嘅啲佢囧嘚卌"


def standard_characters() -> set[str]:
    lines = (FONTS / "tongyong-guifan-hanzi.txt").read_text(encoding="utf-8").splitlines()
    chars = "".join(line.strip() for line in lines if not line.startswith("#"))
    assert len(chars) == len(set(chars)) == 8105, f"通用规范汉字表应有 8105 字，读到 {len(chars)}"
    return set(chars)


def traditional_characters() -> set[str]:
    """Big5 第一级常用字，0xA440—0xC67E。"""
    chars = set()
    for code in range(0xA440, 0xC67F):
        try:
            chars.add(code.to_bytes(2, "big").decode("big5"))
        except UnicodeDecodeError:
            pass
    assert len(chars) == 5401, f"Big5 第一级应有 5401 字，读到 {len(chars)}"
    return chars


def characters() -> set[str]:
    chars = {chr(c) for c in range(0x20, 0x7F)} | {chr(c) for c in range(0xA0, 0x100)}
    for high in range(0xA1, 0xFF):
        for low in range(0xA1, 0xFF):
            try:
                chars.add(bytes([high, low]).decode("gb2312"))
            except UnicodeDecodeError:
                pass
    chars |= standard_characters() | traditional_characters() | set(EXTRA)
    return chars | set("“”‘’《》〈〉「」『』【】—…·•、。，！？；：（）％℃°×÷±→←↑↓①②③④⑤⑥⑦⑧⑨⑩€£¥")


def main() -> None:
    source = pathlib.Path(sys.argv[1]).expanduser()
    target = FONTS.parent / "app/src/sunset/res/font"
    target.mkdir(parents=True, exist_ok=True)
    for weight in ("Regular", "Medium"):
        font = TTFont(source / f"LXGWWenKai-{weight}.ttf")
        options = Options()
        options.hinting = False
        options.name_IDs = [0, 1, 2, 3, 4, 5, 6, 13, 14, 16, 17]
        options.name_languages = [0x409]
        subsetter = Subsetter(options)
        subsetter.populate(unicodes=[ord(c) for c in characters()])
        subsetter.subset(font)
        missing = sorted(characters() - {chr(c) for c in font.getBestCmap()})
        lost = [c for c in missing if c in EXTRA or "\u4e00" <= c <= "\u9fff"]
        assert not lost, f"源字体缺字：{''.join(lost)}"
        if missing:
            print(f"源字体没有的 {len(missing)} 个码位：" + " ".join(f"U+{ord(c):04X}" for c in missing))
        names = {1: "Shiye Kai" + ("" if weight == "Regular" else " Medium"), 2: "Regular", 3: f"Shiye Kai {weight}",
                 4: f"Shiye Kai {weight}", 6: f"ShiyeKai-{weight}", 16: "Shiye Kai", 17: weight}
        for record in list(font["name"].names):
            if record.nameID in names:
                record.string = names[record.nameID]
        path = target / f"shiye_kai_{weight.lower()}.ttf"
        font.save(path)
        print(path.name, path.stat().st_size)


main()
