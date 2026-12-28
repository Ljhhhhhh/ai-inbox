"""浮标邮件的纯文本、HTML 与随信插图。"""

import re
from email.message import EmailMessage
from email.policy import SMTP
from email.utils import formataddr, formatdate, make_msgid
from functools import cache
from importlib.resources import files
from string import Template

_ASSETS = files("shiye").joinpath("mail_assets")


@cache
def _template(name: str) -> Template:
    return Template(_ASSETS.joinpath(name).read_text(encoding="utf-8"))


@cache
def _image(name: str) -> bytes:
    # 2026-12-27 品牌稿的海景以 PNG 随信发送，深色图沿用同一套景物。
    return _ASSETS.joinpath(name).read_bytes()


def _message(
    sender: str, recipient: str, subject: str, preheader: str, plain: str, content: str | None = None,
) -> EmailMessage:
    msg = EmailMessage(policy=SMTP)
    msg["From"] = formataddr(("浮标", sender))
    msg["To"] = recipient
    msg["Subject"] = subject
    msg["Date"] = formatdate(localtime=False)
    msg["Message-ID"] = make_msgid(domain=sender.rpartition("@")[2] or "localhost")
    msg.set_content(plain, cte="quoted-printable")
    if content is None:
        return msg
    # 预览文字之后填充无宽断字符号与空格，避免支持预览文案的客户端继续摘取正文。
    html = _template("base.html").substitute(
        subject=subject, preheader=preheader, preview_padding="&zwnj;&nbsp;" * 64, content=content,
    )
    msg.add_alternative(html, subtype="html", cte="quoted-printable")
    return msg


def login_message(
    sender: str, recipient: str, code: str, *, valid_minutes: int, plain_text: bool = False,
) -> EmailMessage:
    if not re.fullmatch(r"[0-9]{6}", code):
        raise ValueError("Invalid login code")
    subject = "浮标登录验证码"
    expiry = f"{valid_minutes} 分钟内有效"
    keep_private = "请勿与任何人分享验证码。"
    ignore_request = "如果不是你本人操作，请忽略这封邮件。"
    preheader = f"验证码 {expiry}，请勿分享给任何人。"
    plain = f"{preheader}\n{ignore_request}\n\n登录验证码\n{code}\n"
    if plain_text:
        return _message(sender, recipient, subject, preheader, plain)
    day_cid = make_msgid(domain="fubiao.local")
    night_cid = make_msgid(domain="fubiao.local")
    content = _template("login.html").substitute(
        code=code, expiry=expiry, keep_private=keep_private, ignore_request=ignore_request,
        day_cid=day_cid[1:-1], night_cid=night_cid[1:-1],
    )
    msg = _message(sender, recipient, subject, preheader, plain, content)
    related = msg.get_payload()[1]
    related.add_related(_image("sea-day.png"), maintype="image", subtype="png", cid=day_cid, disposition="inline")
    related.add_related(_image("sea-night.png"), maintype="image", subtype="png", cid=night_cid, disposition="inline")
    related.set_param("type", "text/html")
    return msg


def smtp_check_message(sender: str, recipient: str) -> EmailMessage:
    subject = "浮标发信自检"
    preheader = "这是一封 SMTP 测试邮件，无需操作。"
    heading = "SMTP 发信自检"
    delivered = "浮标服务端通过 SMTP 发送的测试邮件已送达。"
    no_action = "本次自检与账号登录无关，无需操作。"
    plain = f"浮标 {heading}\n\n{delivered}\n{no_action}\n"
    content = _template("ops.html").substitute(heading=heading, delivered=delivered, no_action=no_action)
    return _message(sender, recipient, subject, preheader, plain, content)
