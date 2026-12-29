from __future__ import annotations

import json
from datetime import datetime, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo
from sqlalchemy import and_, delete, func, or_, select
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


def _to_utc(dt: datetime | None) -> datetime | None:
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _normalize_dt_for_compare(dt: datetime | None) -> datetime | None:
    utc_dt = _to_utc(dt)
    if utc_dt is None:
        return None
    return utc_dt.replace(microsecond=0)


def _event_fields_changed(existing: SyncedEvent, ev_in: Any) -> bool:
    return (
        existing.kind != ev_in.kind
        or existing.title != ev_in.title
        or (existing.notes or "") != (ev_in.notes or "")
        or (existing.location or "") != (ev_in.location or "")
        or _normalize_dt_for_compare(existing.start_at) != _normalize_dt_for_compare(ev_in.start_at)
        or _normalize_dt_for_compare(existing.end_at) != _normalize_dt_for_compare(ev_in.end_at)
        or bool(existing.is_all_day) != bool(ev_in.is_all_day)
        or bool(existing.is_completed) != bool(ev_in.is_completed)
        or (existing.calendar_name or "") != (ev_in.calendar_name or "")
    )


async def sync_events(
    db: AsyncSession, user_id: str, payload: CalendarSyncRequest
) -> CalendarSyncResponse:
    now = datetime.now(timezone.utc)
    existing_res = await db.execute(
        select(SyncedEvent).where(SyncedEvent.user_id == user_id)
    )
    existing_by_ext_id: dict[str, SyncedEvent] = {
        ev.external_id: ev for ev in existing_res.scalars().all()
    }

    incoming_by_ext_id = {ev_in.external_id: ev_in for ev_in in payload.events}
    incoming_ids = set(incoming_by_ext_id.keys())

    created_count = 0
    updated_count = 0
    deleted_count = 0
    calendar_changed_count = 0
    reminder_changed_count = 0

    for ext_id, ev_in in incoming_by_ext_id.items():
        start_utc = _to_utc(ev_in.start_at)
        end_utc = _to_utc(ev_in.end_at)
        existing = existing_by_ext_id.get(ext_id)
        if existing is None:
            existing = SyncedEvent(
                user_id=user_id,
                external_id=ev_in.external_id,
                kind=ev_in.kind,
                title=ev_in.title,
                notes=ev_in.notes,
                location=ev_in.location,
                start_at=start_utc,
                end_at=end_utc,
                is_all_day=ev_in.is_all_day,
                is_completed=ev_in.is_completed,
                calendar_name=ev_in.calendar_name,
                synced_at=now,
            )
            db.add(existing)
            created_count += 1
            if ev_in.kind == "calendar":
                calendar_changed_count += 1
            else:
                reminder_changed_count += 1
        else:
            if _event_fields_changed(existing, ev_in):
                updated_count += 1
                if existing.kind == ev_in.kind:
                    if ev_in.kind == "calendar":
                        calendar_changed_count += 1
                    else:
                        reminder_changed_count += 1
                else:
                    calendar_changed_count += 1
                    reminder_changed_count += 1
                existing.kind = ev_in.kind
                existing.title = ev_in.title
                existing.notes = ev_in.notes
                existing.location = ev_in.location
                existing.start_at = start_utc
                existing.end_at = end_utc
                existing.is_all_day = ev_in.is_all_day
                existing.is_completed = ev_in.is_completed
                existing.calendar_name = ev_in.calendar_name
            existing.synced_at = now

    if payload.replace_missing:
        missing_rows = [
            ev for ext_id, ev in existing_by_ext_id.items() if ext_id not in incoming_ids
        ]
        deleted_count = len(missing_rows)
        for ev in missing_rows:
            if ev.kind == "calendar":
                calendar_changed_count += 1
            else:
                reminder_changed_count += 1
        if deleted_count > 0:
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

    changed_count = created_count + updated_count + deleted_count
    if changed_count > 0:
        from app.services.memory_synthesis_service import schedule_background_source_synthesis

        schedule_background_source_synthesis(user_id, "calendar-and-reminders")

    total_res = await db.execute(
        select(func.count()).select_from(SyncedEvent).where(SyncedEvent.user_id == user_id)
    )
    total_active = int(total_res.scalar_one() or 0)
    return CalendarSyncResponse(
        synced_count=len(incoming_by_ext_id),
        total_active=total_active,
        created_count=created_count,
        updated_count=updated_count,
        deleted_count=deleted_count,
        changed_count=changed_count,
        calendar_changed_count=calendar_changed_count,
        reminder_changed_count=reminder_changed_count,
    )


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
        .where(
            SyncedEvent.user_id == user_id,
            or_(
                and_(SyncedEvent.kind == "reminder", SyncedEvent.is_completed.is_(False)),
                and_(
                    SyncedEvent.kind != "reminder",
                    or_(
                        SyncedEvent.start_at.is_(None),
                        and_(
                            SyncedEvent.start_at <= window_end,
                            func.coalesce(SyncedEvent.end_at, SyncedEvent.start_at) >= window_start,
                        ),
                    ),
                ),
            ),
        )
        .order_by(SyncedEvent.start_at.asc().nulls_last(), SyncedEvent.title.asc())
    )
    return [event_to_out(ev) for ev in res.scalars().all()]


def format_writable_calendars_for_prompt(meta: dict[str, Any]) -> str:
    calendar_lists = meta.get("calendar_lists")
    if not isinstance(calendar_lists, list) or not calendar_lists:
        return ""
    seen: set[str] = set()
    labels: list[str] = []
    for item in calendar_lists:
        if not isinstance(item, dict) or not item.get("is_writable"):
            continue
        title = str(item.get("title") or "").strip()
        if not title:
            continue
        source = str(item.get("source_title") or "").strip()
        key = f"{title.lower()}::{source.lower()}"
        if key in seen:
            continue
        seen.add(key)
        labels.append(f"{title}（{source}）" if source else title)
    if not labels:
        return ""
    return "可写入的系统日历分组：" + "、".join(labels[:20])


def format_schedule_for_prompt(
    events: list[SyncedEventOut],
    tz_name: str = "Asia/Shanghai",
    calendar_meta: dict[str, Any] | None = None,
) -> str:
    sections: list[str] = []
    writable_line = (
        format_writable_calendars_for_prompt(calendar_meta)
        if calendar_meta
        else ""
    )
    if writable_line:
        sections.append(writable_line)

    if events:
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
            cal = f" [{ev.calendar_name}]" if ev.calendar_name else ""
            lines.append(f"- [{tag}] {time_str} {ev.title}{loc}{cal}")
        sections.append("\n".join(lines))

    return "\n".join(sections)
