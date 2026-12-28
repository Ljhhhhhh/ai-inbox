#!/usr/bin/env python3
"""从安卓的 SeaPaths.kt 生成 macOS 的 SeaPaths.swift。用法：python3 macos/scripts/gen-sea-paths.py"""
import pathlib, re

root = pathlib.Path(__file__).resolve().parents[2]
source = root / "android/app/src/main/java/app/fubiao/mobile/sunset/SeaPaths.kt"
target = root / "macos/Sources/Shiye/SeaPaths.swift"

shape = re.compile(r'SeaShape\("([^"]*)", 0xFF([0-9A-F]{6})(?:, ([\d.]+)f)?(?:, ([\d.]+)f)?\),')
lines = ["// 由 macos/scripts/gen-sea-paths.py 从安卓 SeaPaths.kt 生成，不手改。", "",
         "struct SeaShape {", "    let d: String", "    let rgb: UInt32", "    var alpha: Double = 1",
         "    var stroke: Double = 0", "}", "", "enum SeaPaths {"]
text = source.read_text()
total = 0
for name, block in re.findall(r"val (\w+) = listOf\((.*?)\n    \)", text, re.S):
    found = shape.findall(block)
    assert len(found) == block.count("SeaShape("), name
    total += len(found)
    lines.append(f"    static let {name[0].lower() + name[1:]}: [SeaShape] = [")
    for d, rgb, alpha, stroke in found:
        extra = (f", alpha: {alpha}" if alpha and float(alpha) != 1 else "") + (f", stroke: {stroke}" if stroke else "")
        lines.append(f'        SeaShape(d: "{d}", rgb: 0x{rgb}{extra}),')
    lines.append("    ]")
assert total == text.count('SeaShape("'), total
lines.append("}")
target.write_text("\n".join(lines) + "\n")
print(f"{total} 个形状 → {target.relative_to(root)}")
