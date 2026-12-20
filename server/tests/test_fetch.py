"""抓取：多地址连接回退，以及按页面结构区分正文、错误页和登录页。"""
import socket

import httpcore
import httpx
import pytest

from shiye import fetch
from shiye.jobs import JobError

PUBLIC = ["93.184.216.34", "1.1.1.1", "8.8.8.8", "9.9.9.9", "208.67.222.222"]


def _resolve(monkeypatch, *ips):
    monkeypatch.setattr(socket, "getaddrinfo", lambda *a, **k: [(2, 1, 6, "", (ip, 443)) for ip in ips])


class Inner:
    """按脚本应答的底层连接器，用假时钟记录每次尝试耗掉的时间。"""

    def __init__(self, monkeypatch, outcomes):
        self.outcomes, self.calls, self.now = outcomes, [], 0.0
        monkeypatch.setattr(fetch.time, "monotonic", lambda: self.now)

    def connect_tcp(self, ip, port, timeout=None, local_address=None, socket_options=None):
        self.calls.append((ip, timeout))
        outcome = self.outcomes.get(ip, httpcore.ConnectTimeout)
        if outcome == "ok":
            return ip
        if outcome is httpcore.ConnectTimeout:
            self.now += timeout
        raise outcome("synthetic")


def _backend(monkeypatch, outcomes):
    b = fetch._PinnedBackend()
    b.inner = Inner(monkeypatch, outcomes)
    return b


@pytest.mark.parametrize("error", [httpcore.ConnectTimeout, httpcore.ConnectError])
def test_connect_falls_back_to_next_address(monkeypatch, error):
    _resolve(monkeypatch, *PUBLIC[:2])
    b = _backend(monkeypatch, {PUBLIC[0]: error, PUBLIC[1]: "ok"})
    assert b.connect_tcp("example.com", 443, timeout=10) == PUBLIC[1]
    assert [ip for ip, _ in b.inner.calls] == PUBLIC[:2]


def test_connect_total_time_is_bounded(monkeypatch):
    _resolve(monkeypatch, *PUBLIC)
    b = _backend(monkeypatch, {})
    with pytest.raises(httpcore.ConnectTimeout):
        b.connect_tcp("example.com", 443, timeout=10)
    assert [ip for ip, _ in b.inner.calls] == PUBLIC[:4]
    assert b.inner.now <= 10.001 and all(t > 0 for _, t in b.inner.calls)


def test_connect_single_address_keeps_whole_timeout(monkeypatch):
    _resolve(monkeypatch, PUBLIC[0])
    b = _backend(monkeypatch, {PUBLIC[0]: "ok"})
    b.connect_tcp("example.com", 443, timeout=10)
    assert b.inner.calls == [(PUBLIC[0], 10)]


@pytest.mark.parametrize("bad", ["10.0.0.1", "127.0.0.1", "169.254.169.254", "::1", "::ffff:192.168.0.1"])
def test_connect_rejects_any_private_candidate_before_connecting(monkeypatch, bad):
    _resolve(monkeypatch, PUBLIC[0], bad)
    b = _backend(monkeypatch, {PUBLIC[0]: "ok"})
    with pytest.raises(JobError) as e:
        b.connect_tcp("example.com", 443, timeout=10)
    assert e.value.code == "blocked_address" and not b.inner.calls


def test_all_addresses_timing_out_is_reported_as_timeout(monkeypatch):
    _resolve(monkeypatch, *PUBLIC[:2])
    monkeypatch.setattr(httpcore.SyncBackend, "connect_tcp", lambda *a, **k: (_ for _ in ()).throw(httpcore.ConnectTimeout("x")))
    with pytest.raises(JobError) as e:
        fetch.get("http://example.com/")
    assert e.value.code == "timeout" and e.value.retryable


# ---------- 页面判断：verification/sources 的 10 个边界样本 ----------
def _page(title, *paragraphs, h1=None, extra=""):
    body = "".join(f"<p>{p}</p>" for p in paragraphs)
    return (f"<!doctype html><html><head><title>{title}</title></head><body><article><h1>{h1 or title}</h1>"
            f"{body}</article>{extra}</body></html>")


def _outcome(monkeypatch, markup):
    """返回 full / partial，或错误码。"""
    monkeypatch.setattr(fetch, "get", lambda url, headers=None: (
        200, httpx.Headers({"content-type": "text/html; charset=utf-8"}), markup.encode(), url))
    try:
        return fetch.fetch("https://example.com/p").coverage
    except JobError as e:
        return e.code


EN = ("Operators record the batch number and the material grade before the first part reaches the line.",
      "The quality technician compares each reading with the drawing and writes the result on the traveler.")
ACCOUNT = ("Enter the email address associated with your account to continue to the publishing dashboard and settings. "
           "Your account keeps your preferences, subscription information and notifications in one place.",
           "If you cannot access that address, contact customer support and include the approximate date you set up "
           "the account. We verify ownership before changing the address associated with your profile.",
           "New here? Creating an account takes a few minutes and you can change your preferences at any time. "
           "Check your spam folder if the confirmation message does not arrive.")
ACCOUNT_ZH = ("请输入注册时使用的邮箱地址和密码进入发布后台。账户中保存了您的偏好设置、订阅信息和通知记录，请妥善保管。" * 4,
              "如果忘记密码，请使用登录框下方的找回入口，系统会向注册邮箱发送重置说明，请同时检查垃圾邮件文件夹。" * 4)
PASSWORD = "<form><input type=password></form>"
EMAIL_FIRST = "<form><input type=email><button>Next</button></form>"


@pytest.mark.parametrize("markup", [
    _page("Maintenance mode: how we built the switch",
          "When the load balancer receives your request during a deploy, it reads a flag before choosing a backend.", *EN),
    _page("404 页面设计指南", "当用户访问的页面不存在时，应当说明原因并给出返回首页和搜索的入口，避免用户直接离开。" * 2),
    _page("Internal Server Error - what it means and how to debug it", *EN),
    _page("Forbidden - a short story about a locked workshop", *EN),
    _page("Login: how session cookies work", *EN, extra=PASSWORD),
], ids=["maintenance-mode", "404-guide", "error-explainer", "forbidden-story", "login-article"])
def test_article_with_error_words_is_kept(monkeypatch, markup):
    assert _outcome(monkeypatch, markup) in ("full", "partial")


@pytest.mark.parametrize("markup,code", [
    (_page("Acme Journal", "We'll be back soon. Our site is undergoing scheduled maintenance, please try again later.",
           h1="We'll be back soon"), "network_error"),
    (_page("Acme Journal | Service Unavailable",
           "The article cannot be displayed at this time. Please come back later once the work has finished.",
           h1="Acme Journal"), "network_error"),
    (_page("某某资讯 - 系统维护中", "当前内容暂时无法显示，请稍后再访问。给您带来的不便敬请谅解。", h1="某某资讯"), "network_error"),
    (_page("Sign in", *ACCOUNT, h1="Sign in to your account", extra=EMAIL_FIRST), "login_required"),
    (_page("某某网 - 用户登录", *ACCOUNT_ZH, h1="欢迎回来", extra=PASSWORD), "login_required"),
], ids=["generic-title", "site-first", "site-first-zh", "email-first", "site-first-login-zh"])
def test_shell_page_is_rejected(monkeypatch, markup, code):
    assert _outcome(monkeypatch, markup) == code


# 只凭一项信号拿不准时标为部分内容，不标完整
@pytest.mark.parametrize("markup", [
    _page("Welcome back", *ACCOUNT, extra=EMAIL_FIRST),
    _page("Acme", "The new dashboard is rolling out this week. Please try again later if a panel stays empty."),
    _page("Assembly notes", *EN, extra=PASSWORD),
], ids=["account-form-without-login-title", "single-notice-sentence", "short-page-with-password-box"])
def test_doubtful_page_is_partial(monkeypatch, markup):
    assert _outcome(monkeypatch, markup) == "partial"


@pytest.mark.parametrize("extra", [
    "<header><form><input name=u><input type=password></form></header>",
    "<aside><form><input type=email><button>Subscribe</button></form></aside>",
])
def test_long_article_about_accounts_with_side_form_is_full(monkeypatch, extra):
    ps = [f"Rule {i}: a password manager stores a different password for every account, so one leaked login "
          "cannot open the others, and the email account deserves the longest one." for i in range(6)]
    assert _outcome(monkeypatch, _page("How we handle passwords", *ps, extra=extra)) == "full"


def test_header_login_box_alone_does_not_reject_a_short_article(monkeypatch):
    ps = ["Show a reveal toggle beside the password field, because a mistyped password costs more than a glance.",
          "Let the email field autofill, and say which of the two fields was wrong instead of a generic failure."]
    header = "<header><form><input name=user><input type=password></form></header>"
    assert _outcome(monkeypatch, _page("Ten details of a good sign-in form", *ps, extra=header)) == "partial"
    assert _outcome(monkeypatch, _page("Members", "Members only.", extra=header)) == "login_required"


@pytest.mark.parametrize("container", [
    "<header><form><input name=u><input type=password><button>Go</button></form></header>",
    "<div class=modal style=display:none><form><input name=u><input type=password></form></div>",
    "<dialog><form><input name=u><input type=password></form></dialog>",
    "<div role=dialog><form><input name=u><input type=password></form></div>",
    "<div hidden><form><input name=u><input type=password></form></div>",
    "<aside><form><input name=u><input type=password></form></aside>",
    "<div class=right-sidebar><form><input name=u><input type=password></form></div>",
], ids=["header", "hidden-modal", "dialog", "role-dialog", "hidden-attr", "aside", "sidebar-class"])
def test_chrome_login_box_keeps_short_independent_article(monkeypatch, container):
    one_zh = ("城南社区图书馆从下月起周末闭馆时间推迟到晚上九点，新增时段内自习区照常开放，儿童阅览室仍按原时间关闭，借阅规则没有变化。",)
    short_zh = ("一般装配工作用预置式扳手就够了，操作者不必一边拧紧一边盯着表盘读数。",
                "选量程时让常用扭矩落在刻度中段，靠近两端时误差会明显变大。",
                "用完后把刻度退到最低位置存放，每年送检一次，和标准器比对后记录偏差。")
    assert _outcome(monkeypatch, _page("图书馆周末延长开放", *one_zh, extra=container)) == "full"
    assert _outcome(monkeypatch, _page("扭矩扳手怎么选", *short_zh, extra=container)) == "full"


def test_layout_wrapper_class_and_newsletter_do_not_misclassify_chrome(monkeypatch):
    markup = (
        "<!doctype html><html><head><title>社区通知</title></head><body>"
        "<div class='site has-sidebar with-header'>"
        "<header><form><input name=u><input type=password></form></header>"
        "<main><article><h1>社区图书馆延长开放</h1>"
        "<p>城南社区图书馆从下月起周末闭馆时间推迟到晚上九点，新增时段内自习区照常开放，儿童阅览室仍按原时间关闭，借阅规则没有变化。</p>"
        "</article><form><input type=email><button>订阅</button></form></main>"
        "</div></body></html>"
    )
    assert _outcome(monkeypatch, markup) == "full"


@pytest.mark.parametrize("markup", [
    "<!doctype html><html><head><title>Sign in</title></head><body>"
    "<div class=login-modal><h1>Sign in</h1><p>Enter your password to continue.</p>"
    "<form><input type=email><input type=password></form></div></body></html>",
    "<!doctype html><html><head><title>Welcome</title></head><body>"
    "<dialog open><h1>Welcome back</h1>"
    + "".join(f"<p>{p}</p>" for p in ACCOUNT)
    + "<form><input type=email><input type=password></form></dialog></body></html>",
    "<!doctype html><html><head><title>Sign in</title></head><body>"
    "<div class=modal><h1>Sign in</h1>"
    + "".join(f"<p>{p}</p>" for p in ACCOUNT)
    + "<form><input type=email><button>Next</button></form></div></body></html>",
    "<!doctype html><html><head><title>Example Portal</title></head><body>"
    "<main><article><h1>Your session has expired</h1>"
    "<p>For your security we signed you out after a period of inactivity. Please sign in again to continue.</p></article>"
    "<form><input name=u><input type=password></form></main></body></html>",
    "<!doctype html><html><head><title>示例知识库</title></head><body>"
    "<main><article><h1>请登录后查看</h1>"
    "<p>该文档仅对本站注册成员开放，登录后即可阅读全部内容。没有账号的用户可以向管理员申请开通。</p></article>"
    "<form><input name=u><input type=password></form></main></body></html>",
    "<!doctype html><html><head><title>Workspace</title></head><body>"
    "<div class=login-modal><h1>Workspace</h1>"
    "<p>Organize daily shift handoffs, track inventory lots, and review quality inspection records in one shared board.</p>"
    "<form><input type=email><input type=password></form></div></body></html>",
], ids=["modal-only-login", "dialog-long-login", "modal-email-first", "session-expired", "zh-loginwall", "modal-only-marketing"])
def test_full_page_login_still_rejected(monkeypatch, markup):
    assert _outcome(monkeypatch, markup) == "login_required"


def test_verbose_hidden_modal_does_not_penalize_short_article(monkeypatch):
    modal = (
        "<div class=modal style='display: none'><h2>Sign in or create an account</h2>"
        "<p>Continue with email, passkey, or single sign-on. By signing in you agree to the terms of service "
        "and privacy policy. Need help? Contact support anytime.</p>"
        "<form><input type=email><input type=password><button>Sign in</button></form></div>"
    )
    one_zh = ("城南社区图书馆从下月起周末闭馆时间推迟到晚上九点，新增时段内自习区照常开放，儿童阅览室仍按原时间关闭，借阅规则没有变化。",)
    assert _outcome(monkeypatch, _page("图书馆周末延长开放", *one_zh, extra=modal)) == "full"


def test_header_login_short_account_topic_zh_is_partial_not_rejected(monkeypatch):
    header = "<header><nav><a href=/>首页</a></nav><form><input name=user><input type=password><button>Go</button></form></header>"
    ps = ("建议为常用账号设置独立的登录密码，不要在多个网站重复使用同一组口令。",
          "如果发现异常登录记录，请及时修改密码并检查账号绑定的邮箱和手机。")
    assert _outcome(monkeypatch, _page("登录与密码安全提示", *ps, extra=header)) == "partial"


def test_chinese_permission_troubleshooting_with_clean_paragraph_is_not_rejected(monkeypatch):
    ps = ("同事反馈打开报表页时提示没有访问权限，但他的账号明明在财务组里。",
          "排查后发现权限缓存在用户调组后没有失效，网关仍按旧的组别拒绝访问请求。",
          "修复方法是在组别变更时主动清除缓存，并给缓存设置最长一小时的有效期。")
    assert _outcome(monkeypatch, _page("无权访问：一次权限配置排查记录", *ps)) == "partial"


def test_sidebar_and_comment_cta_outside_body_keep_article_full(monkeypatch):
    markup = (
        "<!doctype html><html><head><title>雨季仓库防潮做法</title></head><body>"
        "<main><article><h1>雨季仓库防潮做法</h1>"
        "<p>入梅之前先检查屋面排水和墙脚渗水，把托盘离墙留出至少三十厘米的通风距离。</p>"
        "<p>每天上午和下午各记录一次温湿度，超过阈值时优先开启除湿机，不要在雨天开窗换气。</p>"
        "<p>纸箱包装的货物放在上层货架，金属件加防锈纸，并在出库前抽检外观。</p></article></main>"
        "<aside><ul><li>冷库节能改造 <a href=/a>阅读全文</a></li><li>叉车点检表 <a href=/b>阅读全文</a></li></ul></aside>"
        "</body></html>"
    )
    assert _outcome(monkeypatch, markup) == "full"


@pytest.mark.parametrize("markup,code", [
    (_page("Too Many Requests",
           "You have sent too many requests in a given amount of time. Please wait a few minutes before you try again."),
     "rate_limited"),
    (_page("Just a moment...",
           "This process is automatic. Your browser will redirect to your requested content shortly.",
           "Please allow up to five seconds while we verify that you are not a robot.",
           h1="Checking your browser before accessing example.com"),
     "verification_required"),
    (_page("安全验证",
           "为了保护账号和数据安全，请拖动滑块完成验证后继续访问。",
           "如果长时间无法通过验证，请更换网络后重试。",
           extra="<header><nav><a href=/>首页</a> <a href=/archive>归档</a> <a href=/about>关于我们</a></nav></header>"),
     "verification_required"),
    (_page("Example Media",
           "Your browser is currently set to block cookies, so we cannot show this article.",
           "Enable cookies for this site in your browser settings and reload the page to continue.",
           h1="Please enable cookies"),
     "empty_content"),
    (_page("Something went wrong | Ledgerline",
           "An unexpected error occurred while loading this page. Our team has been notified.",
           "Please refresh in a moment. If the problem continues, contact support and mention the time it happened.",
           h1="Something went wrong"),
     "network_error"),
], ids=["http200-ratelimit", "browser-challenge", "zh-captcha", "cookies-required", "something-went-wrong"])
def test_interstitial_and_generic_error_shells_are_rejected(monkeypatch, markup, code):
    assert _outcome(monkeypatch, markup) == code


def test_soft404_with_related_posts_is_partial_not_full(monkeypatch):
    markup = _page(
        "面包日记",
        "它可能去别的地方玩了，也可能从来没有存在过。不如看看下面这些最近更新的内容。",
        "酸面团含水量笔记：提高含水量之后气孔变大，整形难度也跟着上升。",
        "黑麦周记：烫种让紧实的吐司多放了两天仍然柔软。",
        h1="啊哦，页面走丢了～",
    )
    assert _outcome(monkeypatch, markup) == "partial"


@pytest.mark.parametrize("markup", [
    _page("How to handle 429 Too Many Requests in HTTP clients",
          "When an API returns 429 Too Many Requests, inspect the Retry-After header and back off exponentially.",
          "Adding jitter prevents synchronized retries from overwhelming the upstream cluster after a reset.",
          "Record each throttled endpoint in metrics so you can adjust worker concurrency."),
    _page("Something went wrong: designing clearer error states",
          "Good error states explain what failed in plain language and tell the reader what they can do next.",
          "Avoid blaming the user when a timeout happens, and keep any typed form inputs intact on retry.",
          "Include a support reference only when it maps to a searchable server log entry."),
    _page("How to enable cookies in desktop browsers",
          "Open browser privacy settings and choose the site data section to manage cookie permissions.",
          "Most browsers let you allow cookies only for trusted domains while blocking third-party trackers.",
          "Clear stale site storage if a sign-in loop continues after changing the setting."),
], ids=["article-about-429", "article-about-errors", "article-about-cookies"])
def test_articles_discussing_errors_or_browser_settings_stay_full(monkeypatch, markup):
    assert _outcome(monkeypatch, markup) == "full"


def test_chinese_paragraphs_count_as_article(monkeypatch):
    ps = ["上周发布静态站点后，所有图片都返回拒绝访问，第一反应是对象存储的权限配错了。",
          "查了半天日志才发现，是防盗链规则只放行了旧域名，新域名的请求全部被网关挡在外面。",
          "把新域名加入白名单，并且清掉缓存节点上残留的旧响应之后，所有图片都恢复了正常。"]
    assert _outcome(monkeypatch, _page("403 错误排查手记", *ps)) in ("full", "partial")


@pytest.mark.parametrize("sentence,code", [
    ("系统正在升级维护中，感谢您的耐心。", "network_error"),
    ("The requested URL /docs/a.html was not found on this server.", "not_found"),
    ("页面不存在或已经下线。", "not_found"),
    ("Page not found.", "not_found"),
])
def test_plain_fault_sentences_confirm_an_error_title(monkeypatch, sentence, code):
    title = {"network_error": "Service unavailable while we upgrade", "not_found": "404 出错信息提示"}[code]
    assert _outcome(monkeypatch, _page(title, sentence)) == code
