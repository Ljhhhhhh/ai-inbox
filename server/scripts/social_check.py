"""人工实测脚本：使用真实网络与已配置的 TikHub Key 校准 5 个社媒平台的解析字段。

本脚本会发起真实外网请求并消耗 TikHub 额度，仅限人工核对，不纳入 pytest 自动测试。

用法示例：
  cd server
  SHIYE_SOCIAL_PROVIDER=tikhub SHIYE_TIKHUB_API_KEY=... \
    .venv/bin/python scripts/social_check.py \
      https://x.com/user/status/123 \
      https://www.bilibili.com/video/BV1xx411c7mD \
      https://xhslink.com/a/xxx
"""
import argparse
import json
import sys

from shiye import config, fetch, social, urls
from shiye.jobs import JobError


def inspect_url(url: str, *, force_tikhub: bool = False, enrich: bool = False) -> dict:
    result: dict = {"input_url": url, "initial_kind": urls.source_kind(url), "short_link": urls.is_short_link(url)}
    try:
        final_url = fetch.expand_url(url) if urls.is_short_link(url) else url
        result["final_url"] = final_url
        result["canonical_url"] = urls.canonicalize(final_url)
        result["resolved_kind"] = urls.source_kind(final_url)
        if force_tikhub:
            fetched = social.fetch_via_provider(result["resolved_kind"], final_url)
        else:
            fetched = fetch.fetch(final_url)
        if enrich:
            fetched = social.enrich_fetched(fetched)
        result["ok"] = True
        result["provider"] = fetched.provider
        result["coverage"] = fetched.coverage
        result["note"] = fetched.note
        result["title"] = fetched.title
        result["author"] = fetched.author
        result["site_name"] = fetched.site_name
        result["published_at"] = fetched.published_at
        result["paragraph_count"] = len(fetched.paragraphs)
        result["text_chars"] = sum(len(p["text"]) for p in fetched.paragraphs)
        result["media_image_count"] = len(fetched.media_images)
        result["has_audio_or_video"] = bool(fetched.media_audio)
        result["duration_seconds"] = fetched.media_duration_seconds
        result["preview"] = [p["text"][:120] for p in fetched.paragraphs[:3]]
    except JobError as e:
        result["ok"] = False
        result["error_code"] = e.code
        result["error_message"] = e.message
        result["retryable"] = e.retryable
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description="实测社媒链接解析与字段映射（不写数据库条目）")
    parser.add_argument("urls", nargs="+", help="要测试的一个或多个社媒链接")
    parser.add_argument("--force-tikhub", action="store_true", help="跳过免费层，直接调用 TikHub 校准映射")
    parser.add_argument("--enrich", action="store_true", help="同时运行 Phase 3 多模态补全（Vision OCR / STT）")
    args = parser.parse_args()

    config.get_settings.cache_clear()
    ok, why, prov = social.provider_status()
    print(json.dumps({"social_provider": prov, "available": ok, "reason": why}, ensure_ascii=False))
    reports = [inspect_url(u, force_tikhub=args.force_tikhub, enrich=args.enrich) for u in args.urls]
    print(json.dumps(reports, ensure_ascii=False, indent=2))
    return 0 if all(r.get("ok") for r in reports) else 1


if __name__ == "__main__":
    sys.exit(main())
