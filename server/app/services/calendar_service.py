from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo
from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import AppSetting, SyncedEvent
from app.schemas import CalendarSyncRequest, CalendarSyncResponse, SyncedEventOut

CALENDAR_META_SETTING_KEY = "calendar_structure_meta"


def event_to_out(ev: SyncedEvent) -> SyncedEventOut:
    return SyncedEventOut(
        id=ev.id,
        external_id=ev.external_id,
        kind=ev.kind,  # type: ignore[arg-type]
        title=ev.title,
        notes=ev.notes,
        location=ev.location,
        start_at=ev.start_at,
        end_at=ev.end_at,
        is_all_day=ev.is_all_day,
        is_completed=ev.is_completed,
        calendar_name=ev.calendar_name,
        synced_at=ev.synced_at,
    )


async def sync_events(
    db: AsyncSession, user_id: str, payload: CalendarSyncRequest
) -> CalendarSyncResponse:
    now = datetime.now(timezone.utc)
    incoming_ids: set[str] = set()

    for ev_in in payload.events:
        incoming_ids.add(ev_in.external_id)
        res = await db.execute(
            select(SyncedEvent).where(
                SyncedEvent.user_id == user_id,
                SyncedEvent.external_id == ev_in.external_id,
            )
        )
        existing = res.scalar_one_or_none()
        if existing is None:
            existing = SyncedEvent(
                user_id=user_id,
                external_id=ev_in.external_id,
                kind=ev_in.kind,
                title=ev_in.title,
                notes=ev_in.notes,
                location=ev_in.location,
                start_at=ev_in.start_at,
                end_at=ev_in.end_at,
                is_all_day=ev_in.is_all_day,
                is_completed=ev_in.is_completed,
                calendar_name=ev_in.calendar_name,
                synced_at=now,
            )
            db.add(existing)
        else:
            existing.kind = ev_in.kind
            existing.title = ev_in.title
            existing.notes = ev_in.notes
            existing.location = ev_in.location
            existing.start_at = ev_in.start_at
            existing.end_at = ev_in.end_at
            existing.is_all_day = ev_in.is_all_day
            existing.is_completed = ev_in.is_completed
            existing.calendar_name = ev_in.calendar_name
            existing.synced_at = now

    if payload.replace_missing:
        if incoming_ids:
            await db.execute(
                delete(SyncedEvent).where(
                    SyncedEvent.user_id == user_id,
                    SyncedEvent.external_id.not_in(incoming_ids),
                )
            )
        else:
            await db.execute(
                delete(SyncedEvent).where(SyncedEvent.user_id == user_id)
            )

    if payload.metadata is not None:
        meta_dict = payload.metadata.model_dump(mode="json")
        meta_dict["synced_at"] = now.isoformat()
        meta_res = await db.execute(
            select(AppSetting).where(
                AppSetting.user_id == user_id,
                AppSetting.key == CALENDAR_META_SETTING_KEY,
            )
        )
        meta_row = meta_res.scalar_one_or_none()
        encoded = json.dumps(meta_dict, ensure_ascii=False)
        if meta_row is None:
            db.add(AppSetting(user_id=user_id, key=CALENDAR_META_SETTING_KEY, value_json=encoded))
        else:
            meta_row.value_json = encoded

    await db.commit()

    if payload.metadata is not None:
        from app.services.memory_synthesis_service import schedule_background_source_synthesis

        schedule_background_source_synthesis(user_id, "calendar-and-reminders")

    total_res = await db.execute(
        select(SyncedEvent).where(SyncedEvent.user_id == user_id)
    )
    total_active = len(total_res.scalars().all())
    return CalendarSyncResponse(synced_count=len(payload.events), total_active=total_active)


async def get_calendar_structure_meta(
    db: AsyncSession, user_id: str
) -> dict[str, Any]:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == CALENDAR_META_SETTING_KEY,
        )
    )
    row = res.scalar_one_or_none()
    if row is None or not row.value_json:
        return {}
    try:
        parsed = json.loads(row.value_json)
        return parsed if isinstance(parsed, dict) else {}
    except Exception:
        return {}


async def list_upcoming_events(
    db: AsyncSession, user_id: str, days_ahead: int = 7
) -> list[SyncedEventOut]:
    now = datetime.now(timezone.utc)
    window_start = now - timedelta(hours=12)
    window_end = now + timedelta(days=days_ahead)

    res = await db.execute(
        select(SyncedEvent)
        .where(SyncedEvent.user_id == user_id)
        .order_by(SyncedEvent.start_at.asc().nulls_last(), SyncedEvent.title.asc())
    )
    items: list[SyncedEventOut] = []
    for ev in res.scalars().all():
        if ev.kind == "reminder":
            if not ev.is_completed:
                items.append(event_to_out(ev))
        else:
            if ev.start_at is None:
                items.append(event_to_out(ev))
            else:
                start = ev.start_at if ev.start_at.tzinfo else ev.start_at.replace(tzinfo=timezone.utc)
                if window_start <= start <= window_end:
                    items.append(event_to_out(ev))
    return items


def format_schedule_for_prompt(
    events: list[SyncedEventOut], tz_name: str = "Asia/Shanghai"
) -> str:
    if not events:
        return ""
    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc
    lines: list[str] = []
    for ev in events[:20]:
        tag = "待办" if ev.kind == "reminder" else "日程"
        if ev.start_at:
            dt = ev.start_at if ev.start_at.tzinfo else ev.start_at.replace(tzinfo=timezone.utc)
            time_str = dt.astimezone(tz).strftime("%m-%d %H:%M")
        else:
            time_str = "未设时间"
        loc = f" @ {ev.location}" if ev.location else ""
        lines.append(f"- [{tag}] {time_str} {ev.title}{loc}")
    return "\n".join(lines)
