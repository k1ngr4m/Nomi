from __future__ import annotations

import asyncio
import json
import logging
import re
import time
from datetime import datetime, timezone
from typing import Any
from urllib.parse import quote, urljoin, urlparse

import httpx
from fastapi import HTTPException
from sqlalchemy import func, select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import VodSource, VodWatchHistory
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import (
    VodAlternateSourceOut,
    VodDetailResponse,
    VodEpisodeOut,
    VodMediaCard,
    VodPlayLineOut,
    VodSearchResponse,
    VodSourceCreateIn,
    VodSourceOut,
    VodSourcesStateOut,
    VodSourceTestResponse,
    VodSourceUpdateIn,
    VodWatchHistoryOut,
    VodWatchHistoryUpsertIn,
)
from app.services.http_client import safe_http_get, validate_public_url_static

logger = logging.getLogger(__name__)

_DEFAULT_UA = (
    "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
    "AppleWebKit/537.36 (KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
)

_DIRECT_STREAM_EXT_RE = re.compile(
    r"\.(m3u8|mp4|mov|m4v|mp3|aac|m4a|flv)(\?.*)?$", re.IGNORECASE
)
_M3U8_URI_ATTR_RE = re.compile(r'(URI=")([^"]+)(")')
_HTML_TAG_RE = re.compile(r"<[^>]+>")


def _utcnow() -> datetime:
    return datetime.now(timezone.utc)


def normalize_vod_base_url(raw_url: str) -> str:
    url = (raw_url or "").strip()
    if not url:
        raise HTTPException(status_code=400, detail="VOD 源地址不能为空")
    try:
        validate_public_url_static(url, allow_http=True)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=f"VOD 源地址无效：{exc}") from exc
    # Strip trailing slash unless path is empty
    cleaned = url.rstrip("/")
    return cleaned


def _parse_headers_json(raw: str | None) -> dict[str, str]:
    if not raw:
        return {}
    try:
        parsed = json.loads(raw)
        if isinstance(parsed, dict):
            return {
                str(k).strip(): str(v).strip()
                for k, v in parsed.items()
                if str(k).strip() and str(v).strip()
            }
    except Exception:
        pass
    return {}


def _source_to_out(row: VodSource) -> VodSourceOut:
    return VodSourceOut(
        id=row.id,
        name=row.name,
        base_url=row.base_url,
        protocol=row.protocol or "maccms_json",
        is_enabled=bool(row.is_enabled),
        sort_order=int(row.sort_order or 0),
        custom_headers=_parse_headers_json(row.custom_headers_json),
        last_tested_at=row.last_tested_at,
        last_test_ok=row.last_test_ok,
        last_test_message=row.last_test_message or "",
        created_at=row.created_at,
        updated_at=row.updated_at,
    )


def _history_to_out(row: VodWatchHistory) -> VodWatchHistoryOut:
    return VodWatchHistoryOut(
        id=row.id,
        source_id=row.source_id,
        source_name=row.source_name or "",
        vod_id=row.vod_id,
        vod_name=row.vod_name,
        vod_pic=row.vod_pic or "",
        line_name=row.line_name or "",
        episode_name=row.episode_name or "",
        episode_index=int(row.episode_index or 0),
        episode_url=row.episode_url or "",
        position_seconds=float(row.position_seconds or 0.0),
        duration_seconds=float(row.duration_seconds or 0.0),
        updated_at=row.updated_at,
    )


def _clean_text(value: Any, max_len: int = 400) -> str:
    if value is None:
        return ""
    text = _HTML_TAG_RE.sub("", str(value))
    text = re.sub(r"\s+", " ", text).strip()
    if len(text) > max_len:
        return text[: max_len - 1].rstrip() + "…"
    return text


def _is_direct_stream_url(url: str) -> bool:
    u = (url or "").strip()
    if not u.startswith(("http://", "https://")):
        return False
    if _DIRECT_STREAM_EXT_RE.search(u):
        return True
    if ".m3u8" in u.lower():
        return True
    return False


def parse_maccms_play_lines(
    play_from: str | None,
    play_url: str | None,
    play_note: str | None = "$$$",
) -> list[VodPlayLineOut]:
    """Parse MacCMS v10 vod_play_from + vod_play_url into structured play lines.

    Direct HLS/MP4 lines (e.g. hhm3u8 / bfzym3u8) are automatically sorted before
    web-embed lines (e.g. hhyun).
    """
    sep = (play_note or "").strip() or "$$$"
    raw_froms = [s.strip() for s in (play_from or "").split(sep)] if play_from else []
    raw_groups = (play_url or "").split(sep) if play_url else []

    if not raw_groups:
        return []

    lines: list[VodPlayLineOut] = []
    for idx, group in enumerate(raw_groups):
        group_str = group.strip()
        if not group_str:
            continue
        line_name = (
            raw_froms[idx]
            if idx < len(raw_froms) and raw_froms[idx]
            else f"线路 {idx + 1}"
        )
        episodes: list[VodEpisodeOut] = []
        direct_hits = 0
        for ep_idx, raw_ep in enumerate(group_str.split("#")):
            chunk = raw_ep.strip()
            if not chunk:
                continue
            if "$" in chunk:
                ep_name, ep_url = chunk.split("$", 1)
                ep_name = ep_name.strip() or f"第{ep_idx + 1}集"
                ep_url = ep_url.strip()
            else:
                ep_name = "正片" if len(group_str.split("#")) == 1 else f"第{ep_idx + 1}集"
                ep_url = chunk
            if not ep_url.startswith(("http://", "https://")):
                continue
            if _is_direct_stream_url(ep_url):
                direct_hits += 1
            episodes.append(
                VodEpisodeOut(index=len(episodes), name=ep_name, url=ep_url)
            )
        if not episodes:
            continue
        is_direct = direct_hits > 0
        lines.append(
            VodPlayLineOut(
                name=line_name,
                is_direct_stream=is_direct,
                episodes=episodes,
            )
        )

    # Sort direct stream lines first, preferring explicit m3u8 lines
    def _line_rank(line: VodPlayLineOut) -> tuple[int, int, int]:
        name_l = line.name.lower()
        is_m3u8 = 1 if ("m3u8" in name_l or any(".m3u8" in e.url.lower() for e in line.episodes[:2])) else 0
        return (
            0 if line.is_direct_stream else 1,
            0 if is_m3u8 else 1,
            -len(line.episodes),
        )

    lines.sort(key=_line_rank)
    return lines


def _build_media_card(source: VodSource, raw: dict[str, Any]) -> VodMediaCard | None:
    vod_id = str(raw.get("vod_id") or "").strip()
    title = _clean_text(raw.get("vod_name"), max_len=160)
    if not vod_id or not title:
        return None

    lines = parse_maccms_play_lines(
        play_from=raw.get("vod_play_from"),
        play_url=raw.get("vod_play_url"),
        play_note=raw.get("vod_play_note"),
    )
    direct_lines = [l for l in lines if l.is_direct_stream]
    selected_lines = direct_lines if direct_lines else lines

    primary_line = selected_lines[0] if selected_lines else None
    first_ep = primary_line.episodes[0] if (primary_line and primary_line.episodes) else None

    return VodMediaCard(
        id=f"{source.id}:{vod_id}",
        source_id=source.id,
        source_name=source.name,
        vod_id=vod_id,
        title=title,
        cover_url=str(raw.get("vod_pic") or "").strip(),
        type_name=_clean_text(raw.get("type_name"), max_len=40),
        year=_clean_text(raw.get("vod_year"), max_len=16),
        area=_clean_text(raw.get("vod_area"), max_len=40),
        remarks=_clean_text(raw.get("vod_remarks"), max_len=60),
        actor=_clean_text(raw.get("vod_actor"), max_len=120),
        director=_clean_text(raw.get("vod_director"), max_len=80),
        blurb=_clean_text(raw.get("vod_blurb") or raw.get("vod_content"), max_len=280),
        playable_line_name=primary_line.name if primary_line else "",
        episode_count=len(primary_line.episodes) if primary_line else 0,
        first_episode_name=first_ep.name if first_ep else "",
        first_episode_url=first_ep.url if first_ep else "",
        play_lines=selected_lines,
        alternate_sources=[],
    )


_CN_SEASON_MAP = {
    "一": "1",
    "二": "2",
    "三": "3",
    "四": "4",
    "五": "5",
    "六": "6",
    "七": "7",
    "八": "8",
    "九": "9",
    "十": "10",
}
_SEASON_RE = re.compile(r"第([一二三四五六七八九十\d]+)季")


def _normalize_title_key(title: str) -> str:
    s = title.lower()
    s = _SEASON_RE.sub(lambda m: _CN_SEASON_MAP.get(m.group(1), m.group(1)), s)
    return re.sub(r"[\s:：·\-—_()（）\[\]【】'\"“”《》,，.。!！?？]+", "", s)


def _build_api_url(base_url: str, params: dict[str, str]) -> str:
    sep = "&" if "?" in base_url else "?"
    qs = "&".join(f"{k}={quote(str(v), safe='')}" for k, v in params.items())
    return f"{base_url}{sep}{qs}"


async def _fetch_maccms_json(
    base_url: str,
    params: dict[str, str],
    custom_headers: dict[str, str] | None = None,
    timeout: float = 10.0,
) -> dict[str, Any]:
    headers = {"User-Agent": _DEFAULT_UA, "Accept": "application/json, text/plain, */*"}
    if custom_headers:
        headers.update(custom_headers)
    url = _build_api_url(base_url, params)
    _, _, raw_bytes = await safe_http_get(
        url,
        timeout=timeout,
        max_bytes=4 * 1024 * 1024,
        max_redirects=3,
        headers=headers,
    )
    text = raw_bytes.decode("utf-8", errors="replace").strip()
    if not text:
        raise ValueError("接口返回空内容")
    data = json.loads(text)
    if not isinstance(data, dict):
        raise ValueError("接口返回格式不是标准 JSON 对象")
    return data


# ---------------------------------------------------------------------------
# Source CRUD & Testing
# ---------------------------------------------------------------------------


async def list_vod_sources(db: AsyncSession, user_id: str) -> VodSourcesStateOut:
    res = await db.execute(
        select(VodSource)
        .where(VodSource.user_id == user_id)
        .order_by(VodSource.sort_order.asc(), VodSource.created_at.asc())
    )
    rows = list(res.scalars().all())
    outs = [_source_to_out(r) for r in rows]
    enabled_count = sum(1 for r in outs if r.is_enabled)
    return VodSourcesStateOut(sources=outs, enabled_count=enabled_count)


async def create_vod_source(
    db: AsyncSession, user_id: str, payload: VodSourceCreateIn
) -> VodSourceOut:
    norm_url = normalize_vod_base_url(payload.base_url)
    existing = await db.execute(
        select(VodSource).where(
            VodSource.user_id == user_id, VodSource.base_url == norm_url
        )
    )
    if existing.scalar_one_or_none() is not None:
        raise HTTPException(status_code=409, detail="该 VOD 源地址已存在")

    max_order_res = await db.execute(
        select(func.coalesce(func.max(VodSource.sort_order), -1)).where(
            VodSource.user_id == user_id
        )
    )
    next_sort_order = int(max_order_res.scalar_one()) + 1

    row = VodSource(
        user_id=user_id,
        name=payload.name.strip(),
        base_url=norm_url,
        protocol=(payload.protocol or "maccms_json").strip(),
        is_enabled=bool(payload.is_enabled),
        sort_order=next_sort_order,
        custom_headers_json=json.dumps(payload.custom_headers or {}, ensure_ascii=False),
    )
    db.add(row)
    await db.commit()
    await db.refresh(row)
    return _source_to_out(row)


async def update_vod_source(
    db: AsyncSession, user_id: str, source_id: str, payload: VodSourceUpdateIn
) -> VodSourceOut:
    res = await db.execute(
        select(VodSource).where(
            VodSource.id == source_id, VodSource.user_id == user_id
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        raise HTTPException(status_code=404, detail="未找到该 VOD 源")

    if payload.name is not None:
        row.name = payload.name.strip()
    if payload.base_url is not None:
        norm_url = normalize_vod_base_url(payload.base_url)
        if norm_url != row.base_url:
            dup = await db.execute(
                select(VodSource).where(
                    VodSource.user_id == user_id,
                    VodSource.base_url == norm_url,
                    VodSource.id != source_id,
                )
            )
            if dup.scalar_one_or_none() is not None:
                raise HTTPException(status_code=409, detail="该 VOD 源地址已存在")
            row.base_url = norm_url
    if payload.is_enabled is not None:
        row.is_enabled = bool(payload.is_enabled)
    if payload.sort_order is not None:
        row.sort_order = int(payload.sort_order)
    if payload.custom_headers is not None:
        row.custom_headers_json = json.dumps(payload.custom_headers, ensure_ascii=False)

    row.updated_at = _utcnow()
    await db.commit()
    await db.refresh(row)
    return _source_to_out(row)


async def delete_vod_source(db: AsyncSession, user_id: str, source_id: str) -> None:
    res = await db.execute(
        select(VodSource).where(
            VodSource.id == source_id, VodSource.user_id == user_id
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        raise HTTPException(status_code=404, detail="未找到该 VOD 源")
    await db.delete(row)
    await db.commit()


async def test_vod_source(
    db: AsyncSession,
    user_id: str,
    base_url: str,
    source_id: str | None = None,
    custom_headers: dict[str, str] | None = None,
) -> VodSourceTestResponse:
    norm_url = normalize_vod_base_url(base_url)
    started = time.perf_counter()
    ok = False
    message = ""
    total_items = 0
    sample_title = ""
    has_direct_m3u8 = False

    try:
        data = await _fetch_maccms_json(
            norm_url,
            {"ac": "detail", "pg": "1"},
            custom_headers=custom_headers,
            timeout=10.0,
        )
        items = data.get("list") or []
        try:
            total_items = int(data.get("total") or len(items) or 0)
        except (TypeError, ValueError):
            total_items = len(items) if isinstance(items, list) else 0
        if items and isinstance(items, list):
            first = items[0]
            sample_title = _clean_text(first.get("vod_name"), max_len=80)
            lines = parse_maccms_play_lines(
                first.get("vod_play_from"),
                first.get("vod_play_url"),
                first.get("vod_play_note"),
            )
            has_direct_m3u8 = any(l.is_direct_stream for l in lines)
            ok = True
            stream_hint = "含直链 m3u8" if has_direct_m3u8 else "仅检测到网页线路"
            message = f"连接正常 · 共 {total_items} 条内容（{stream_hint}）"
        else:
            ok = False
            message = "接口可访问，但未返回任何片源数据"
    except Exception as exc:
        ok = False
        message = f"连接失败：{str(exc)[:140]}"

    latency_ms = int((time.perf_counter() - started) * 1000)

    if source_id:
        res = await db.execute(
            select(VodSource).where(
                VodSource.id == source_id, VodSource.user_id == user_id
            )
        )
        row = res.scalar_one_or_none()
        if row is not None:
            row.last_tested_at = _utcnow()
            row.last_test_ok = ok
            row.last_test_message = message[:240]
            await db.commit()

    return VodSourceTestResponse(
        ok=ok,
        message=message,
        total_items=total_items,
        sample_title=sample_title,
        latency_ms=latency_ms,
        has_direct_m3u8=has_direct_m3u8,
    )


# ---------------------------------------------------------------------------
# Aggregated Search & Detail
# ---------------------------------------------------------------------------


async def _search_single_source(
    source: VodSource, query: str, limit: int = 12
) -> tuple[str, list[VodMediaCard], str | None]:
    headers = _parse_headers_json(source.custom_headers_json)
    try:
        data = await _fetch_maccms_json(
            source.base_url,
            {"ac": "detail", "wd": query, "pg": "1"},
            custom_headers=headers,
            timeout=10.0,
        )
        raw_items = data.get("list") or []
        cards: list[VodMediaCard] = []
        for raw in raw_items[:limit]:
            if not isinstance(raw, dict):
                continue
            card = _build_media_card(source, raw)
            if card is not None:
                cards.append(card)
        return source.name, cards, None
    except Exception as exc:
        logger.warning("VOD search failed on source %s: %s", source.name, exc)
        return source.name, [], str(exc)[:140]


def _merge_search_cards(cards: list[VodMediaCard], max_items: int) -> list[VodMediaCard]:
    """Group identical titles across multiple sources so the player can switch sources."""
    grouped: dict[str, list[VodMediaCard]] = {}
    order: list[str] = []

    for card in cards:
        key = _normalize_title_key(card.title) or card.id
        if key not in grouped:
            grouped[key] = []
            order.append(key)
        grouped[key].append(card)

    def _card_quality(c: VodMediaCard) -> tuple[int, int, int]:
        has_direct = 1 if any(l.is_direct_stream for l in c.play_lines) else 0
        has_cover = 1 if c.cover_url else 0
        return (has_direct, min(c.episode_count, 500), has_cover)

    merged: list[VodMediaCard] = []
    for key in order:
        bucket = grouped[key]
        bucket.sort(key=_card_quality, reverse=True)
        primary = bucket[0]
        alternates: list[VodAlternateSourceOut] = []
        seen_source_ids = {primary.source_id}
        for alt in bucket[1:]:
            if alt.source_id in seen_source_ids:
                continue
            seen_source_ids.add(alt.source_id)
            alternates.append(
                VodAlternateSourceOut(
                    source_id=alt.source_id,
                    source_name=alt.source_name,
                    vod_id=alt.vod_id,
                    remarks=alt.remarks,
                    playable_line_name=alt.playable_line_name,
                    episode_count=alt.episode_count,
                    play_lines=alt.play_lines,
                )
            )
        merged.append(primary.model_copy(update={"alternate_sources": alternates}))
        if len(merged) >= max_items:
            break

    return merged


async def search_vod_across_sources(
    db: AsyncSession,
    user_id: str,
    query: str,
    source_id: str | None = None,
    limit: int = 20,
) -> VodSearchResponse:
    q = (query or "").strip()
    if not q:
        return VodSearchResponse(query="", items=[], source_errors={})

    stmt = (
        select(VodSource)
        .where(VodSource.user_id == user_id, VodSource.is_enabled == True)  # noqa: E712
        .order_by(VodSource.sort_order.asc(), VodSource.created_at.asc())
    )
    if source_id:
        stmt = stmt.where(VodSource.id == source_id)

    res = await db.execute(stmt)
    sources = list(res.scalars().all())
    if not sources:
        return VodSearchResponse(query=q, items=[], source_errors={})

    sem = asyncio.Semaphore(6)

    async def _bounded_search(src: VodSource):
        async with sem:
            return src.id, await _search_single_source(src, q, limit=min(limit, 15))

    results = await asyncio.gather(*(_bounded_search(src) for src in sources))

    all_cards: list[VodMediaCard] = []
    source_errors: dict[str, str] = {}
    for src_id, (src_name, cards, err) in results:
        if err:
            err_key = src_name if src_name not in source_errors else f"{src_name} ({src_id[:6]})"
            source_errors[err_key] = err
        all_cards.extend(cards)

    merged = _merge_search_cards(all_cards, max_items=limit)
    return VodSearchResponse(query=q, items=merged, source_errors=source_errors)


async def fetch_vod_detail(
    db: AsyncSession, user_id: str, source_id: str, vod_id: str
) -> VodDetailResponse:
    res = await db.execute(
        select(VodSource).where(
            VodSource.id == source_id, VodSource.user_id == user_id
        )
    )
    source = res.scalar_one_or_none()
    if source is None:
        raise HTTPException(status_code=404, detail="未找到对应的 VOD 源")

    headers = _parse_headers_json(source.custom_headers_json)
    try:
        data = await _fetch_maccms_json(
            source.base_url,
            {"ac": "detail", "ids": vod_id},
            custom_headers=headers,
            timeout=10.0,
        )
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"获取影片详情失败：{exc}") from exc

    raw_items = data.get("list") or []
    if not raw_items:
        raise HTTPException(status_code=404, detail="未找到该影片详情")

    card = _build_media_card(source, raw_items[0])
    if card is None:
        raise HTTPException(status_code=404, detail="影片数据解析失败")
    return VodDetailResponse(item=card)


# ---------------------------------------------------------------------------
# Lightweight M3U8 Index Rewriter (optional ad-strip + absolute URI fix)
# ---------------------------------------------------------------------------


def rewrite_m3u8_content(
    content: str,
    base_url: str,
    strip_ads: bool = True,
    proxy_prefix: str | None = None,
) -> str:
    """Rewrite relative URIs in an M3U8 playlist to absolute URLs, re-proxy master playlist
    variants when `proxy_prefix` is supplied, and optionally strip short discontinuity-bounded
    ad segments while preserving active EXT-X-KEY / EXT-X-MAP tags."""
    raw_lines = content.splitlines()
    resolved_lines: list[str] = []
    is_master = any(l.strip().startswith("#EXT-X-STREAM-INF") for l in raw_lines)

    for line in raw_lines:
        stripped = line.strip()
        if not stripped:
            continue
        if stripped.startswith("#"):
            # Rewrite URI="..." attributes (e.g. #EXT-X-KEY:METHOD=AES-128,URI="enc.key")
            rewritten = _M3U8_URI_ATTR_RE.sub(
                lambda m: f'{m.group(1)}{urljoin(base_url, m.group(2))}{m.group(3)}',
                stripped,
            )
            resolved_lines.append(rewritten)
        else:
            abs_url = urljoin(base_url, stripped)
            if is_master and proxy_prefix and ".m3u8" in abs_url.lower():
                abs_url = f"{proxy_prefix}?url={quote(abs_url, safe='')}&strip_ads={'true' if strip_ads else 'false'}"
            resolved_lines.append(abs_url)

    if is_master or not strip_ads or "#EXT-X-DISCONTINUITY" not in resolved_lines:
        return "\n".join(resolved_lines) + "\n"

    # Skip ad stripping if AES-128 key omits explicit IV= (dropping segments breaks implicit sequence IV)
    for line in resolved_lines:
        if line.startswith("#EXT-X-KEY:") and "METHOD=AES-128" in line.upper() and "IV=" not in line.upper():
            return "\n".join(resolved_lines) + "\n"

    # Split into blocks separated by #EXT-X-DISCONTINUITY after header
    header: list[str] = []
    blocks: list[list[str]] = []
    current_block: list[str] = []
    in_segments = False

    for line in resolved_lines:
        if line == "#EXT-X-DISCONTINUITY":
            if current_block:
                blocks.append(current_block)
                current_block = []
            in_segments = True
            continue
        if not in_segments and (
            line.startswith("#EXTM3U")
            or line.startswith("#EXT-X-VERSION")
            or line.startswith("#EXT-X-TARGETDURATION")
            or line.startswith("#EXT-X-MEDIA-SEQUENCE")
            or line.startswith("#EXT-X-PLAYLIST-TYPE")
        ):
            header.append(line)
            continue
        in_segments = True
        current_block.append(line)

    if current_block:
        blocks.append(current_block)

    if len(blocks) <= 1:
        return "\n".join(resolved_lines) + "\n"

    def _block_segments(block: list[str]) -> list[str]:
        return [l for l in block if not l.startswith("#")]

    def _is_ad_segment_url(seg_url: str) -> bool:
        low = seg_url.lower()
        return any(
            token in low
            for token in ("/adjump/", "/ad/", "/ads/", "_ad_", "advert")
        )

    def _seg_dir(seg_url: str) -> str:
        p = urlparse(seg_url)
        path_dir = p.path.rsplit("/", 1)[0] if "/" in p.path else ""
        return f"{p.netloc}{path_dir}"

    all_segs = [_block_segments(b) for b in blocks]
    total_segs = sum(len(s) for s in all_segs)
    main_block_idx = max(range(len(all_segs)), key=lambda i: len(all_segs[i]))
    main_dir = _seg_dir(all_segs[main_block_idx][0]) if all_segs[main_block_idx] else ""

    kept_blocks: list[list[str]] = []
    active_key_line: str | None = None
    active_map_line: str | None = None
    carry_key_to_next = False
    carry_map_to_next = False

    for idx, block in enumerate(blocks):
        block_key = next((l for l in reversed(block) if l.startswith("#EXT-X-KEY:")), None)
        block_map = next((l for l in reversed(block) if l.startswith("#EXT-X-MAP:")), None)
        segs = all_segs[idx]

        if not segs:
            if block_key:
                active_key_line = block_key
            if block_map:
                active_map_line = block_map
            kept_blocks.append(block)
            continue

        has_ad_url = any(_is_ad_segment_url(u) for u in segs)
        is_foreign_short = (
            idx != main_block_idx
            and 0 < len(segs) <= 20
            and bool(main_dir)
            and _seg_dir(segs[0]) != main_dir
        )
        is_short_middle = (
            total_segs >= 20 and 0 < len(segs) <= 15 and 0 < idx < len(blocks) - 1
        )
        if has_ad_url or is_foreign_short or is_short_middle:
            if block_key:
                active_key_line = block_key
                carry_key_to_next = True
            if block_map:
                active_map_line = block_map
                carry_map_to_next = True
            continue

        adjusted = list(block)
        prefix: list[str] = []
        if carry_key_to_next and active_key_line and not any(l.startswith("#EXT-X-KEY:") for l in adjusted):
            prefix.append(active_key_line)
            carry_key_to_next = False
        if carry_map_to_next and active_map_line and not any(l.startswith("#EXT-X-MAP:") for l in adjusted):
            prefix.append(active_map_line)
            carry_map_to_next = False
        if prefix:
            adjusted = prefix + adjusted
        if block_key:
            active_key_line = block_key
        if block_map:
            active_map_line = block_map
        kept_blocks.append(adjusted)

    if not kept_blocks:
        return "\n".join(resolved_lines) + "\n"

    out_lines = list(header)
    for b_idx, block in enumerate(kept_blocks):
        if b_idx > 0:
            out_lines.append("#EXT-X-DISCONTINUITY")
        out_lines.extend(block)
    if "#EXT-X-ENDLIST" not in out_lines and "#EXT-X-ENDLIST" in resolved_lines:
        out_lines.append("#EXT-X-ENDLIST")
    return "\n".join(out_lines) + "\n"


async def proxy_m3u8_playlist(url: str, strip_ads: bool = True) -> str:
    try:
        validate_public_url_static(url, allow_http=True)
    except ValueError as exc:
        raise HTTPException(status_code=400, detail=f"无效的 M3U8 地址：{exc}") from exc

    headers = {"User-Agent": _DEFAULT_UA, "Accept": "*/*"}
    try:
        final_url, _, raw_bytes = await safe_http_get(
            url,
            timeout=12.0,
            max_bytes=2 * 1024 * 1024,
            max_redirects=3,
            headers=headers,
        )
        text = raw_bytes.decode("utf-8", errors="replace")
    except ValueError as exc:
        detail = str(exc)
        status_code = 400 if ("不允许" in detail or "仅支持" in detail or "域名" in detail) else 502
        raise HTTPException(status_code=status_code, detail=f"拉取 M3U8 失败：{detail}") from exc
    except Exception as exc:
        raise HTTPException(status_code=502, detail=f"拉取 M3U8 失败：{exc}") from exc

    if "#EXTM3U" not in text:
        raise HTTPException(status_code=502, detail="目标地址不是有效的 M3U8 播放列表")

    return rewrite_m3u8_content(
        text,
        base_url=final_url,
        strip_ads=strip_ads,
        proxy_prefix="/api/vod/proxy/m3u8",
    )


# ---------------------------------------------------------------------------
# Watch History
# ---------------------------------------------------------------------------


async def list_watch_history(
    db: AsyncSession, user_id: str, limit: int = 30
) -> list[VodWatchHistoryOut]:
    res = await db.execute(
        select(VodWatchHistory)
        .where(VodWatchHistory.user_id == user_id)
        .order_by(VodWatchHistory.updated_at.desc())
        .limit(limit)
    )
    return [_history_to_out(r) for r in res.scalars().all()]


async def upsert_watch_history(
    db: AsyncSession, user_id: str, payload: VodWatchHistoryUpsertIn
) -> VodWatchHistoryOut:
    res = await db.execute(
        select(VodWatchHistory).where(
            VodWatchHistory.user_id == user_id,
            VodWatchHistory.source_id == payload.source_id,
            VodWatchHistory.vod_id == payload.vod_id,
        )
    )
    row = res.scalar_one_or_none()
    now = _utcnow()
    if row is None:
        row = VodWatchHistory(
            user_id=user_id,
            source_id=payload.source_id,
            source_name=payload.source_name,
            vod_id=payload.vod_id,
            vod_name=payload.vod_name,
            vod_pic=payload.vod_pic,
            line_name=payload.line_name,
            episode_name=payload.episode_name,
            episode_index=payload.episode_index,
            episode_url=payload.episode_url,
            position_seconds=payload.position_seconds,
            duration_seconds=payload.duration_seconds,
            updated_at=now,
        )
        db.add(row)
    else:
        row.source_name = payload.source_name or row.source_name
        row.vod_name = payload.vod_name or row.vod_name
        if payload.vod_pic:
            row.vod_pic = payload.vod_pic
        row.line_name = payload.line_name
        row.episode_name = payload.episode_name
        row.episode_index = payload.episode_index
        row.episode_url = payload.episode_url
        row.position_seconds = payload.position_seconds
        row.duration_seconds = payload.duration_seconds
        row.updated_at = now

    try:
        await db.commit()
    except IntegrityError:
        await db.rollback()
        retry_res = await db.execute(
            select(VodWatchHistory).where(
                VodWatchHistory.user_id == user_id,
                VodWatchHistory.source_id == payload.source_id,
                VodWatchHistory.vod_id == payload.vod_id,
            )
        )
        row = retry_res.scalar_one()
        row.source_name = payload.source_name or row.source_name
        row.vod_name = payload.vod_name or row.vod_name
        if payload.vod_pic:
            row.vod_pic = payload.vod_pic
        row.line_name = payload.line_name
        row.episode_name = payload.episode_name
        row.episode_index = payload.episode_index
        row.episode_url = payload.episode_url
        row.position_seconds = payload.position_seconds
        row.duration_seconds = payload.duration_seconds
        row.updated_at = now
        await db.commit()
    await db.refresh(row)
    return _history_to_out(row)


async def delete_watch_history(
    db: AsyncSession, user_id: str, history_id: str
) -> None:
    res = await db.execute(
        select(VodWatchHistory).where(
            VodWatchHistory.id == history_id, VodWatchHistory.user_id == user_id
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        raise HTTPException(status_code=404, detail="未找到该观看记录")
    await db.delete(row)
    await db.commit()


# ---------------------------------------------------------------------------
# Chat Intent Detection & Context Injection
# ---------------------------------------------------------------------------

_STRONG_VOD_NOUN_RE = re.compile(
    r"(看电影|看剧|追剧|点播|影视|电影|电视剧|剧集|连续剧|"
    r"动漫|番剧|综艺|纪录片|影片|美剧|韩剧|日剧|英剧|港剧|台剧|泰剧|国产剧|"
    r"剧场版|院线|大片|片源|在线看|在线播放|vod)",
    re.IGNORECASE,
)

_SOFT_VOD_WATCH_RE = re.compile(
    r"(想看|要看|给我看|全集|第[一二三四五六七八九十\d]+季)",
    re.IGNORECASE,
)

_EXPLICIT_VOD_RE = re.compile(
    r"(想看|要看|给我看|看电影|看剧|追剧|点播|影视|电影|电视剧|剧集|连续剧|"
    r"动漫|番剧|综艺|纪录片|影片|美剧|韩剧|日剧|英剧|港剧|台剧|泰剧|国产剧|"
    r"剧场版|院线|大片|全集|片源|在线看|在线播放|第[一二三四五六七八九十\d]+季|vod)",
    re.IGNORECASE,
)

# Generic verbs ("帮我找/搜一下/播放") may only trigger VOD when the message has no
# non-VOD indicators and looks like a media title (never bare "查一下" or "资源").
_GENERIC_VOD_TRIGGER_RE = re.compile(
    r"(帮我找|帮我搜|搜一下|搜一搜|搜索|找一下|播放|放一下)",
    re.IGNORECASE,
)

_VOD_TRIGGER_RE = re.compile(
    r"(想看|要看|给我看|看电影|看剧|追剧|点播|影视|电影|电视剧|剧集|连续剧|"
    r"动漫|番剧|综艺|纪录片|影片|美剧|韩剧|日剧|英剧|港剧|台剧|泰剧|国产剧|"
    r"剧场版|院线|大片|全集|片源|在线看|在线播放|vod|"
    r"帮我找|帮我搜|搜一下|搜一搜|搜索|找一下|播放|放一下)",
    re.IGNORECASE,
)

_MUSIC_EXCLUDE_RE = re.compile(
    r"(听歌|听音乐|放首歌|放一首|播一首|来一首|一首歌|单曲|专辑|歌手|歌词|歌单|曲库|"
    r"网易云|QQ音乐|QQ\s*音乐|酷狗|酷我|汽水音乐|BGM|试听)",
    re.IGNORECASE,
)

_QUOTED_TITLE_RE = re.compile(r"[《「“\"']([^《》「」“”\"']{1,40})[》」”\"']")
_BOOK_TITLE_RE = re.compile(r"《([^《》]{1,32})》")

_STRIP_PREFIX_RE = re.compile(
    r"^(请问|麻烦|帮我|给我|请|我想|我要|可以|能不能|顺便|再|重新|去)?\s*"
    r"(在\s*vod\s*里?|从影视源|用影视源|在影视里?)?\s*"
    r"(搜索|搜一下|搜一搜|搜|查找|找一下|找一找|找|播放|放一下|看|点播|追)?\s*"
    r"(一下|一搜|一部|个|点|看看)?\s*"
    r"(电影|电视剧|剧集|连续剧|动漫|番剧|综艺|纪录片|影片|视频|资源|vod)?\s*",
    re.IGNORECASE,
)

_STRIP_SUFFIX_RE = re.compile(
    r"\s*(电影|电视剧|剧集|连续剧|动漫|番剧|综艺|纪录片|影片|视频|资源|片源|"
    r"在线看|在线播放|播放|能看吗|有吗|有没有|吗|吧|呢|啊|呀|\?|？|!|！|。)+$",
    re.IGNORECASE,
)

_NON_VOD_EXCLUDE_RE = re.compile(
    r"(天气|气温|下雨|降雨|台风|空气质量|雾霾|日出|日落|"
    r"邮件|邮箱|收件箱|日程|日历|提醒事项|提醒|待办|会议|"
    r"账单|记账|花销|花费|消费|支出|收入|预算|iCost|"
    r"地图|导航|路线|怎么去|打车|地铁|公交|周边|附近|"
    r"文档|表格|Excel|CSV|PDF|PPT|网盘|百度网盘|企业微信|企微|"
    r"麦当劳|优惠券|汉堡|点餐|外卖|"
    r"快递|物流|顺丰|运单|单号|包裹|寄件|收件|派送|签收|运费|时效|"
    r"中通|圆通|韵达|申通|极兔|邮政|EMS|"
    r"航班|机票|高铁|火车|车次|酒店|门票|景点|医院|挂号|"
    r"健康|睡眠|步数|心率|运动|跑步|体重|血压|"
    r"相册|照片|截图|自拍|图片|录音|语音|音频|"
    r"股票|基金|汇率|新闻|翻译|代码|报错|bug|"
    r"合同|发票|报销|简历|密码|账号|手机号|电话|地址|官网|链接|"
    r"攻略|教程|菜谱|做法|价格|多少钱|资料|文件|附件|纪要|报告)",
    re.IGNORECASE,
)

# Tracking numbers, order IDs, phone numbers, long numeric/alphanumeric codes
_NON_VOD_CODE_RE = re.compile(r"(?:[A-Za-z]{1,4}\d{6,}|\d{7,})")

# Conversational / non-title phrases that should not pass as a bare unquoted movie title
_NON_TITLE_PHRASE_RE = re.compile(
    r"(我的|最新|进度|状态|情况|详情|信息|记录|历史|通知|消息|"
    r"今天|明天|昨天|上周|下周|这个月|上个月|最近|刚刚|"
    r"怎么|为什么|多少|哪里|几点|什么|是否|有没有|能不能|可以吗|"
    r"[，,。！？?!；;：:])"
)

_VOD_JSON_FENCE_RE = re.compile(r"```(?:json)?\s*([\s\S]*?)```", re.IGNORECASE)


def has_explicit_vod_intent(user_text: str) -> bool:
    """Return True only when user_text explicitly expresses video/VOD intent."""
    text = (user_text or "").strip()
    if not text or _MUSIC_EXCLUDE_RE.search(text):
        return False
    if _STRONG_VOD_NOUN_RE.search(text):
        return True
    if _SOFT_VOD_WATCH_RE.search(text) and not _NON_VOD_EXCLUDE_RE.search(text) and not _NON_VOD_CODE_RE.search(text):
        return True
    return False


def _is_vod_card_relevant(query: str, card: VodMediaCard) -> bool:
    """Filter out unrelated MacCMS fallback results whose title does not match query."""
    q_norm = _normalize_title_key(query)
    t_norm = _normalize_title_key(card.title)
    if not q_norm or not t_norm:
        return False
    if q_norm in t_norm:
        return True
    if len(t_norm) >= 2 and t_norm in q_norm:
        return True

    # Character / alphanumeric token overlap check
    q_chars = [ch for ch in q_norm if ch.isalnum()]
    if not q_chars:
        return False
    t_set = set(t_norm)
    matched = sum(1 for ch in q_chars if ch in t_set)
    ratio = matched / len(q_chars)
    return matched >= 2 and ratio >= 0.6


def extract_vod_search_query(user_text: str) -> str | None:
    text = (user_text or "").strip()
    if not text or len(text) > 120:
        return None
    if _MUSIC_EXCLUDE_RE.search(text):
        return None

    explicit = has_explicit_vod_intent(text)
    if not explicit:
        if not _GENERIC_VOD_TRIGGER_RE.search(text):
            return None
        if _NON_VOD_EXCLUDE_RE.search(text) or _NON_VOD_CODE_RE.search(text):
            return None

    quoted = _QUOTED_TITLE_RE.search(text)
    has_book_title = bool(_BOOK_TITLE_RE.search(text))
    if quoted:
        candidate = quoted.group(1).strip()
        if candidate and not _NON_VOD_CODE_RE.search(candidate):
            return candidate

    candidate = text
    for _ in range(3):
        next_c = _STRIP_PREFIX_RE.sub("", candidate).strip()
        if next_c == candidate:
            break
        candidate = next_c
    candidate = _STRIP_SUFFIX_RE.sub("", candidate).strip()
    candidate = candidate.strip("《》「」“”\"'()（）")

    if not candidate:
        return None
    if not explicit and not has_book_title:
        if len(candidate) < 2 or len(candidate) > 16:
            return None
        if _NON_TITLE_PHRASE_RE.search(candidate) or _NON_VOD_EXCLUDE_RE.search(candidate):
            return None
    elif len(candidate) > 40:
        return None

    return candidate


async def _confirm_ambiguous_vod_intent_with_llm(
    user_text: str,
    candidate_query: str,
    recent_messages: list[tuple[str, str]] | None,
    provider: ProviderSpec,
    router: LLMRouter,
) -> str | None:
    """Confirm via LLM whether an ambiguous search request is genuinely a VOD video query."""
    recent_ctx = ""
    if recent_messages:
        recent_ctx = "\n".join(
            f"{'用户' if role == 'user' else '助理'}：{msg[:160]}"
            for role, msg in recent_messages[-4:]
        )

    prompt = (
        "请判断用户的最新消息是否是在请求查找、观看或点播【电影、电视剧、动漫、综艺、纪录片等影视视频作品】。\n"
        "硬性规则：\n"
        "- 仅当用户明确想搜影视剧/电影/动漫/综艺/纪录片资源或播放影片时，返回 is_vod=true，并给出最简洁的片名 query。\n"
        "- 如果用户是在查快递/物流/单号、查天气/路线/日程/邮件/账单、找文件/文档/资料/书籍/文章/教程、"
        "听歌/找音乐、技术问答或日常闲聊，必须返回 {\"is_vod\": false, \"query\": \"\"}。\n"
        "仅输出纯 JSON，不要输出任何额外解释。\n"
        f"最近对话：\n{recent_ctx or '（无）'}\n"
        f"用户最新消息：{user_text}\n"
        f"候选关键词：{candidate_query}\n"
        '返回格式：{"is_vod": true, "query": "片名"}'
    )

    try:
        raw = await asyncio.wait_for(
            router.complete_chat(
                provider,
                [{"role": "user", "content": prompt}],
                temperature=0.0,
            ),
            timeout=6.0,
        )
        cleaned = (raw or "").strip()
        m = _VOD_JSON_FENCE_RE.search(cleaned)
        if m:
            cleaned = m.group(1).strip()
        start = cleaned.find("{")
        end = cleaned.rfind("}")
        if start >= 0 and end > start:
            cleaned = cleaned[start : end + 1]
        parsed = json.loads(cleaned)
        if not isinstance(parsed, dict) or not parsed.get("is_vod"):
            return None
        confirmed = str(parsed.get("query") or candidate_query).strip()
        return confirmed or None
    except Exception as exc:
        logger.warning("Ambiguous VOD intent confirmation failed: %s", exc)
        return None


async def fetch_vod_context_for_chat(
    db: AsyncSession,
    user_id: str,
    user_text: str,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_vod: bool = False,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> tuple[str, bool, list[VodMediaCard]]:
    """Detect VOD search intent in chat, query enabled sources, and return
    (prompt_context_text, vod_used, vod_cards)."""
    state = await list_vod_sources(db, user_id=user_id)
    if state.enabled_count == 0:
        return "", False, []

    query = extract_vod_search_query(user_text)
    if not query:
        return "", False, []

    explicit = has_explicit_vod_intent(user_text)
    if not explicit and not last_turn_used_vod:
        if provider is not None and provider.api_key.strip():
            confirmed = await _confirm_ambiguous_vod_intent_with_llm(
                user_text=user_text,
                candidate_query=query,
                recent_messages=recent_messages,
                provider=provider,
                router=router,
            )
            if not confirmed:
                return "", False, []
            query = confirmed

    search_res = await search_vod_across_sources(
        db=db,
        user_id=user_id,
        query=query,
        limit=6,
    )

    relevant_items = [
        item for item in search_res.items if _is_vod_card_relevant(query, item)
    ]

    if not relevant_items and not explicit and not last_turn_used_vod:
        return "", False, []

    lines: list[str] = [
        f"已为用户在 {state.enabled_count} 个已启用的 VOD 影视源中搜索「{query}」。"
    ]
    if relevant_items:
        lines.append(
            f"共匹配到 {len(relevant_items)} 部影片（客户端已同步渲染可点击播放的影视卡片，请简洁介绍结果并引导点击卡片直接播放/选集，不要罗列冗长的 m3u8 原始链接）："
        )
        for idx, item in enumerate(relevant_items, start=1):
            meta_parts = [p for p in [item.year, item.type_name, item.remarks] if p]
            meta_str = " · ".join(meta_parts) if meta_parts else "影视"
            alt_str = (
                f"（另有 {len(item.alternate_sources)} 个备用源可切换）"
                if item.alternate_sources
                else ""
            )
            lines.append(
                f"{idx}. 《{item.title}》 [{meta_str}] — 来源：{item.source_name}，共 {item.episode_count} 集{alt_str}"
            )
    else:
        lines.append(f"在当前已启用的 VOD 源中未搜索到与「{query}」匹配的影片。")
        if search_res.source_errors:
            err_summary = "; ".join(
                f"{k}: {v}" for k, v in list(search_res.source_errors.items())[:3]
            )
            lines.append(f"部分源请求异常：{err_summary}")

    return "\n".join(lines), True, relevant_items
