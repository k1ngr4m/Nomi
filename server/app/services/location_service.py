"""User location ingestion and prompt formatting.

Location snapshots are pushed from the user's Apple device (CoreLocation) or
iOS Shortcuts via ``POST /api/location/update``. Nomi stores the latest and
recent history so both continuous chat and morning briefings can offer
location-aware suggestions (commute, nearby context, local weather reminders).
"""

from __future__ import annotations

from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import LocationSnapshot
from app.schemas import LocationSnapshotOut, LocationUpdateRequest

# Snapshots older than this are flagged as potentially stale in prompts.
STALE_AFTER_HOURS = 6


def location_to_out(item: LocationSnapshot) -> LocationSnapshotOut:
    return LocationSnapshotOut(
        id=item.id,
        latitude=item.latitude,
        longitude=item.longitude,
        horizontal_accuracy=item.horizontal_accuracy,
        altitude=item.altitude,
        place_name=item.place_name,
        locality=item.locality,
        administrative_area=item.administrative_area,
        country=item.country,
        formatted_address=item.formatted_address,
        device_name=item.device_name,
        source=item.source,
        recorded_at=item.recorded_at,
        created_at=item.created_at,
    )


async def _latest_row(db: AsyncSession, user_id: str) -> LocationSnapshot | None:
    res = await db.execute(
        select(LocationSnapshot)
        .where(LocationSnapshot.user_id == user_id)
        .order_by(LocationSnapshot.recorded_at.desc())
        .limit(1)
    )
    return res.scalar_one_or_none()


async def ingest_location(
    db: AsyncSession, user_id: str, payload: LocationUpdateRequest
) -> LocationSnapshotOut:
    now = datetime.now(timezone.utc)
    recorded_at = payload.recorded_at or now
    if recorded_at.tzinfo is None:
        recorded_at = recorded_at.replace(tzinfo=timezone.utc)

    item = LocationSnapshot(
        user_id=user_id,
        latitude=payload.latitude,
        longitude=payload.longitude,
        horizontal_accuracy=payload.horizontal_accuracy,
        altitude=payload.altitude,
        place_name=payload.place_name.strip()[:160],
        locality=payload.locality.strip()[:120],
        administrative_area=payload.administrative_area.strip()[:120],
        country=payload.country.strip()[:120],
        formatted_address=payload.formatted_address.strip()[:320],
        device_name=payload.device_name.strip()[:120],
        source=payload.source.strip()[:40] or "apple_app",
        recorded_at=recorded_at,
        created_at=now,
    )
    db.add(item)
    await db.commit()
    await db.refresh(item)
    return location_to_out(item)


async def get_latest_location(db: AsyncSession, user_id: str) -> LocationSnapshotOut | None:
    row = await _latest_row(db, user_id)
    return location_to_out(row) if row is not None else None


async def list_location_history(
    db: AsyncSession, user_id: str, limit: int = 30
) -> list[LocationSnapshotOut]:
    res = await db.execute(
        select(LocationSnapshot)
        .where(LocationSnapshot.user_id == user_id)
        .order_by(LocationSnapshot.recorded_at.desc())
        .limit(limit)
    )
    return [location_to_out(r) for r in res.scalars().all()]


async def delete_location_snapshot(
    db: AsyncSession, user_id: str, snapshot_id: str
) -> bool:
    res = await db.execute(
        select(LocationSnapshot).where(
            LocationSnapshot.id == snapshot_id,
            LocationSnapshot.user_id == user_id,
        )
    )
    item = res.scalar_one_or_none()
    if item is None:
        return False
    await db.delete(item)
    await db.commit()
    return True


def _compose_readable_place(snapshot: LocationSnapshotOut) -> str:
    if snapshot.formatted_address:
        if snapshot.place_name and snapshot.place_name not in snapshot.formatted_address:
            return f"{snapshot.formatted_address}（{snapshot.place_name}）"
        return snapshot.formatted_address
    parts: list[str] = []
    for part in (
        snapshot.country,
        snapshot.administrative_area,
        snapshot.locality,
        snapshot.place_name,
    ):
        cleaned = part.strip()
        if cleaned and cleaned not in parts:
            parts.append(cleaned)
    return "".join(parts)


def format_location_for_prompt(
    snapshot: LocationSnapshotOut | None,
    tz_name: str = "Asia/Shanghai",
    now: datetime | None = None,
) -> str:
    if snapshot is None:
        return ""
    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc
    now = now or datetime.now(timezone.utc)
    recorded = (
        snapshot.recorded_at
        if snapshot.recorded_at.tzinfo
        else snapshot.recorded_at.replace(tzinfo=timezone.utc)
    )
    age_hours = (now - recorded).total_seconds() / 3600

    place = _compose_readable_place(snapshot)
    coord_text = f"坐标 {snapshot.latitude:.4f}, {snapshot.longitude:.4f}"
    if snapshot.horizontal_accuracy is not None:
        coord_text += f"，精度约 {snapshot.horizontal_accuracy:.0f}m"

    source_desc = f"来自 {snapshot.device_name}" if snapshot.device_name else f"来源 {snapshot.source}"
    time_str = recorded.astimezone(tz).strftime("%m-%d %H:%M")

    if place:
        line = f"- 最近位置（{time_str} 上报，{source_desc}）：{place}（{coord_text}）"
    else:
        line = f"- 最近位置（{time_str} 上报，{source_desc}）：{coord_text}"

    lines = [line]
    if age_hours > STALE_AFTER_HOURS:
        lines.append(f"- 注意：该位置已是约 {age_hours:.0f} 小时前上报，可能不是当前实时位置。")
    return "\n".join(lines)
