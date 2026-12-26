"""把 Inter 裁成只含数字和时间符号的两个字重，给界面里的 Num 用。

用法（在 android/ 下）：
    uvx --from fonttools python fonts/subset.py <Inter[opsz,wght].ttf>

原字体按 SIL OFL 1.1 授权，没有保留字体名。许可全文见 app/src/main/assets/licenses/OFL-Inter.txt。
"""
import pathlib
import sys

from fontTools.subset import Options, Subsetter
from fontTools.ttLib import TTFont
from fontTools.varLib.instancer import instantiateVariableFont

TARGET = pathlib.Path(__file__).resolve().parent.parent / "app/src/main/res/font"
CHARS = "0123456789:.,-–/+%× "

for name, weight in (("medium", 500), ("semibold", 600)):
    font = instantiateVariableFont(TTFont(sys.argv[1]), {"wght": weight, "opsz": 32})
    options = Options()
    options.hinting = False
    options.layout_features = ["kern", "tnum", "case", "calt"]
    subsetter = Subsetter(options)
    subsetter.populate(text=CHARS)
    subsetter.subset(font)
    font.save(TARGET / f"tide_num_{name}.ttf")
