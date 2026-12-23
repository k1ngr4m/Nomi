"""Apple Photos (iPhone-only) metadata summary storage and prompt formatting for Nomi.

Only lightweight photo library metadata (album titles/counts, totals, date range,
and authorization scope) is synced from the user's iPhone via ``POST /api/photos/sync``.
Raw photos never leave the device unless the user explicitly sends an image in chat.
"""

from __future__ import annotations

import json
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import AppSetting
from app.schemas import PhotoAlbumSummary, PhotosStateOut, PhotosSyncRequest

PHOTOS_CONFIG_KEY = "photos_config"
PHOTOS_SNAPSHOT_KEY = "photos_snapshot"


async def _get_setting_json(
    db: AsyncSession, user_id: str, key: str
) -> dict | None:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == key,
        )
    )
    row = res.scalar_one_or_none()
    if row is None or not row.value_json:
        return None
    try:
        parsed = json.loads(row.value_json)
        return parsed if isinstance(parsed, dict) else None
    except Exception:
        return None


async def _set_setting_json(
    db: AsyncSession, user_id: str, key: str, value: dict
) -> None:
    payload = json.dumps(value, ensure_ascii=False, default=str)
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == key,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        db.add(AppSetting(user_id=user_id, key=key, value_json=payload))
    else:
        row.value_json = payload
    await db.commit()


def _parse_dt(raw: object) -> datetime | None:
    if isinstance(raw, datetime):
        return raw if raw.tzinfo else raw.replace(tzinfo=timezone.utc)
    if isinstance(raw, str) and raw.strip():
        try:
            text = raw.strip()
            if text.endswith("Z"):
                text = text[:-1] + "+00:00"
            dt = datetime.fromisoformat(text)
            return dt if dt.tzinfo else dt.replace(tzinfo=timezone.utc)
        except Exception:
            return None
    return None


def _build_state(config: dict | None, snapshot: dict | None) -> PhotosStateOut:
    is_enabled = bool((config or {}).get("is_enabled", False))
    if not snapshot:
        return PhotosStateOut(is_enabled=is_enabled, has_data=False)

    scope = str(snapshot.get("authorization_scope", "full"))
    if scope not in ("none", "full", "limited"):
        scope = "full"

    raw_albums = snapshot.get("albums") or []
    albums: list[PhotoAlbumSummary] = []
    if isinstance(raw_albums, list):
        for item in raw_albums[:60]:
            if isinstance(item, dict) and str(item.get("title", "")).strip():
                albums.append(
                    PhotoAlbumSummary(
                        id=str(item.get("id", "")),
                        title=str(item.get("title", "")).strip()[:120],
                        asset_count=max(0, int(item.get("asset_count", 0) or 0)),
                        album_type=str(item.get("album_type", "user"))[:32],
                    )
                )

    return PhotosStateOut(
        is_enabled=is_enabled,
        has_data=True,
        authorization_scope=scope,  # type: ignore[arg-type]
        device_id=str(snapshot.get("device_id", "")),
        device_name=str(snapshot.get("device_name", "")),
        os_version=str(snapshot.get("os_version", "")),
        total_photos=max(0, int(snapshot.get("total_photos", 0) or 0)),
        total_videos=max(0, int(snapshot.get("total_videos", 0) or 0)),
        favorites_count=max(0, int(snapshot.get("favorites_count", 0) or 0)),
        screenshots_count=max(0, int(snapshot.get("screenshots_count", 0) or 0)),
        albums=albums,
        earliest_date=_parse_dt(snapshot.get("earliest_date")),
        latest_date=_parse_dt(snapshot.get("latest_date")),
        synced_at=_parse_dt(snapshot.get("synced_at")),
    )


async def get_photos_state(db: AsyncSession, user_id: str) -> PhotosStateOut:
    config = await _get_setting_json(db, user_id, PHOTOS_CONFIG_KEY)
    snapshot = await _get_setting_json(db, user_id, PHOTOS_SNAPSHOT_KEY)
    return _build_state(config, snapshot)


async def set_photos_enabled(
    db: AsyncSession, user_id: str, is_enabled: bool
) -> PhotosStateOut:
    await _set_setting_json(
        db, user_id, PHOTOS_CONFIG_KEY, {"is_enabled": bool(is_enabled)}
    )
    snapshot = await _get_setting_json(db, user_id, PHOTOS_SNAPSHOT_KEY)
    return _build_state({"is_enabled": bool(is_enabled)}, snapshot)


async def sync_photos_snapshot(
    db: AsyncSession, user_id: str, payload: PhotosSyncRequest
) -> PhotosStateOut:
    now = datetime.now(timezone.utc)
    synced_at = payload.synced_at or now
    if synced_at.tzinfo is None:
        synced_at = synced_at.replace(tzinfo=timezone.utc)

    cleaned_albums = [
        {
            "id": a.id.strip()[:120],
            "title": a.title.strip()[:120],
            "asset_count": max(0, int(a.asset_count)),
            "album_type": (a.album_type or "user").strip()[:32],
        }
        for a in payload.albums[:60]
        if a.title.strip()
    ]

    snapshot = {
        "device_id": payload.device_id.strip()[:80],
        "device_name": payload.device_name.strip()[:120],
        "os_version": payload.os_version.strip()[:32],
        "authorization_scope": payload.authorization_scope,
        "total_photos": max(0, int(payload.total_photos)),
        "total_videos": max(0, int(payload.total_videos)),
        "favorites_count": max(0, int(payload.favorites_count)),
        "screenshots_count": max(0, int(payload.screenshots_count)),
        "albums": cleaned_albums,
        "earliest_date": payload.earliest_date.isoformat() if payload.earliest_date else None,
        "latest_date": payload.latest_date.isoformat() if payload.latest_date else None,
        "synced_at": synced_at.isoformat(),
    }
    config = {"is_enabled": True}
    await _set_setting_json(db, user_id, PHOTOS_CONFIG_KEY, config)
    await _set_setting_json(db, user_id, PHOTOS_SNAPSHOT_KEY, snapshot)
    return _build_state(config, snapshot)


async def clear_photos_data(db: AsyncSession, user_id: str) -> PhotosStateOut:
    await _set_setting_json(db, user_id, PHOTOS_CONFIG_KEY, {"is_enabled": False})
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == PHOTOS_SNAPSHOT_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is not None:
        await db.delete(row)
        await db.commit()
    return PhotosStateOut(is_enabled=False, has_data=False)


def format_photos_for_prompt(
    state: PhotosStateOut, tz_name: str = "Asia/Shanghai"
) -> str:
    if not state.is_enabled:
        return ""
    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc

    scope_label = (
        "仅限用户选定的部分照片"
        if state.authorization_scope == "limited"
        else "完全访问"
    )
    device_label = state.device_name or "iPhone"
    if state.os_version:
        device_label = f"{device_label} (iOS {state.os_version})"

    lines = [
        f"- 状态：已在 {device_label} 连接 Apple Photos（授权范围：{scope_label}）",
    ]
    if state.has_data:
        counts = [
            f"照片 {state.total_photos} 张",
            f"视频 {state.total_videos} 个",
        ]
        if state.favorites_count > 0:
            counts.append(f"个人收藏 {state.favorites_count} 项")
        if state.screenshots_count > 0:
            counts.append(f"截屏 {state.screenshots_count} 张")
        lines.append(f"- 已授权媒体统计：{'、'.join(counts)}")

        if state.earliest_date or state.latest_date:
            start_s = (
                state.earliest_date.astimezone(tz).strftime("%Y-%m-%d")
                if state.earliest_date
                else "未知"
            )
            end_s = (
                state.latest_date.astimezone(tz).strftime("%Y-%m-%d")
                if state.latest_date
                else "未知"
            )
            lines.append(f"- 时间范围：{start_s} 至 {end_s}")

        if state.albums:
            album_bits = [
                f"{a.title}({a.asset_count})" for a in state.albums[:25]
            ]
            lines.append(f"- 可用相册：{'、'.join(album_bits)}")

        if state.synced_at:
            lines.append(
                f"- 最近同步时间：{state.synced_at.astimezone(tz).strftime('%Y-%m-%d %H:%M')}"
            )

    return "\n".join(lines)
