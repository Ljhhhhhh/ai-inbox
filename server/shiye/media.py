"""附件内容处理：文档文本提取、图片缩略图与多模态识图预处理。"""
import io
import os
import xml.etree.ElementTree as ET
import zipfile
from pathlib import Path

from . import proc
from .util import clean

MAX_READ_BYTES = 2 * 1024 * 1024
MAX_EXTRACTED_CHARS = 100_000

TEXT_EXTENSIONS = {
    ".txt", ".md", ".markdown", ".rst", ".csv", ".tsv", ".json", ".jsonl", ".yaml", ".yml", ".toml", ".ini", ".cfg",
    ".xml", ".html", ".htm", ".css", ".js", ".mjs", ".cjs", ".ts", ".tsx", ".jsx", ".py", ".rb", ".go", ".rs",
    ".java", ".kt", ".kts", ".swift", ".c", ".cc", ".cpp", ".h", ".hpp", ".cs", ".php", ".sh", ".bash", ".zsh",
    ".sql", ".graphql", ".proto", ".log", ".env", ".gitignore", ".dockerfile",
}
TEXT_MIMES = {
    "application/json", "application/xml", "application/x-yaml", "application/yaml",
    "application/javascript", "application/x-javascript", "application/typescript",
    "application/csv", "text/csv", "application/sql", "application/x-sh",
}
SAFE_INLINE_MIMES = {
    "image/jpeg", "image/png", "image/webp", "image/gif", "image/heic", "image/heif",
    "application/pdf", "text/plain",
}


def is_safe_inline(mime_type: str) -> bool:
    base = (mime_type or "").split(";", 1)[0].strip().lower()
    return base in SAFE_INLINE_MIMES or base.startswith("audio/")


def _decode_text(raw: bytes) -> str | None:
    if b"\x00" in raw[:8192]:
        return None
    for enc in ("utf-8-sig", "utf-8", "gb18030", "latin-1"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            continue
    return None


def _extract_docx(path: Path) -> str:
    ns = {"w": "http://schemas.openxmlformats.org/wordprocessingml/2006/main"}
    lines: list[str] = []
    with zipfile.ZipFile(path) as zf:
        if "word/document.xml" not in zf.namelist():
            return ""
        root = ET.fromstring(zf.read("word/document.xml"))
    for p in root.findall(".//w:p", ns):
        runs = [t.text for t in p.findall(".//w:t", ns) if t.text]
        line = "".join(runs).strip()
        if line:
            lines.append(line)
    return "\n".join(lines)


def _extract_pdf(path: Path, cancelled=None) -> tuple[str, str | None, str | None]:
    try:
        import pypdf  # type: ignore
        reader = pypdf.PdfReader(str(path))
        text = "\n\n".join((page.extract_text() or "").strip() for page in reader.pages)
        text = clean(text).strip()[:MAX_EXTRACTED_CHARS]
        if not text:
            return "not_applicable", None, "PDF 中未检测到可提取文字。"
        return "succeeded", text, None
    except ImportError:
        pass
    except Exception:
        return "failed", None, "无法解析该 PDF 文件。"

    try:
        code, out, _ = proc.run(["pdftotext", "-enc", "UTF-8", str(path), "-"], timeout=30, cancelled=cancelled)
    except proc.ProcMissing:
        return "unavailable", None, "服务器未安装 PDF 提取工具（pdftotext 或 pypdf）。"
    except proc.ProcTimeout:
        return "failed", None, "PDF 文本提取超时。"
    if code != 0:
        return "failed", None, "无法解析该 PDF 文件。"
    text = clean(out).strip()[:MAX_EXTRACTED_CHARS]
    if not text:
        return "not_applicable", None, "PDF 中未检测到可提取文字。"
    return "succeeded", text, None


def extract_file_text(path: Path, mime_type: str, filename: str, cancelled=None) -> tuple[str, str | None, str | None]:
    """提取常见文档的纯文本。返回 (state, text, error_message)。"""
    ext = Path(filename or "").suffix.lower()
    base_mime = (mime_type or "").split(";", 1)[0].strip().lower()

    if ext == ".pdf" or base_mime == "application/pdf":
        return _extract_pdf(path, cancelled=cancelled)

    if ext == ".docx" or base_mime == "application/vnd.openxmlformats-officedocument.wordprocessingml.document":
        try:
            text = clean(_extract_docx(path)).strip()[:MAX_EXTRACTED_CHARS]
        except Exception:
            return "failed", None, "无法解析该 DOCX 文档。"
        if not text:
            return "not_applicable", None, None
        return "succeeded", text, None

    if base_mime.startswith("text/") or base_mime in TEXT_MIMES or ext in TEXT_EXTENSIONS:
        try:
            with open(path, "rb") as f:
                raw = f.read(MAX_READ_BYTES)
        except OSError:
            return "failed", None, "无法读取文件内容。"
        decoded = _decode_text(raw)
        if decoded is None:
            return "not_applicable", None, None
        text = clean(decoded).strip()[:MAX_EXTRACTED_CHARS]
        if not text:
            return "not_applicable", None, None
        return "succeeded", text, None

    return "not_applicable", None, None


def make_thumbnail(src: Path, dst: Path, max_px: int = 480) -> bool:
    """生成并原子落盘 JPEG 缩略图。"""
    try:
        from PIL import Image, ImageOps
    except ImportError:
        return False
    try:
        dst.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
        with Image.open(src) as img:
            img = ImageOps.exif_transpose(img)
            if img.mode in ("RGBA", "LA", "P"):
                bg = Image.new("RGB", img.size, (255, 255, 255))
                if img.mode == "P":
                    img = img.convert("RGBA")
                bg.paste(img, mask=img.split()[-1] if "A" in img.getbands() else None)
                img = bg
            elif img.mode != "RGB":
                img = img.convert("RGB")
            img.thumbnail((max_px, max_px), Image.Resampling.LANCZOS)
            tmp = dst.with_suffix(".tmp")
            img.save(tmp, format="JPEG", quality=82, optimize=True)
            os.replace(tmp, dst)
        return True
    except Exception:
        return False


def prepare_image_for_vision(path: Path, mime_type: str, max_px: int = 1536) -> tuple[str, bytes]:
    """将图片缩放到适合多模态模型读取的尺寸，返回 (mime_type, bytes)。"""
    try:
        from PIL import Image, ImageOps
        with Image.open(path) as img:
            img = ImageOps.exif_transpose(img)
            if img.mode in ("RGBA", "LA", "P"):
                bg = Image.new("RGB", img.size, (255, 255, 255))
                if img.mode == "P":
                    img = img.convert("RGBA")
                bg.paste(img, mask=img.split()[-1] if "A" in img.getbands() else None)
                img = bg
            elif img.mode != "RGB":
                img = img.convert("RGB")
            if max(img.size) > max_px:
                img.thumbnail((max_px, max_px), Image.Resampling.LANCZOS)
            buf = io.BytesIO()
            img.save(buf, format="JPEG", quality=85, optimize=True)
            return "image/jpeg", buf.getvalue()
    except Exception:
        return (mime_type or "image/jpeg").split(";", 1)[0].strip(), path.read_bytes()
