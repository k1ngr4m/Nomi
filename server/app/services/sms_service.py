from __future__ import annotations

from datetime import datetime, timedelta, timezone
from zoneinfo import ZoneInfo

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import SyncedSMS
from app.schemas import SMSIngestRequest, SyncedSMSOut


def sms_to_out(item: SyncedSMS) -> SyncedSMSOut:
    return SyncedSMSOut(
        id=item.id,
        sender=item.sender,
        body=item.body,
        received_at=item.received_at,
        source=item.source,
        created_at=item.created_at,
    )


async def ingest_sms(
    db: AsyncSession, user_id: str, payload: SMSIngestRequest
) -> SyncedSMSOut:
    now = datetime.now(timezone.utc)
    sender = payload.sender.strip() or "未知发件人"
    body = payload.body.strip()
    received_at = payload.received_at or now
    if received_at.tzinfo is None:
        received_at = received_at.replace(tzinfo=timezone.utc)

    # Deduplicate identical sender + body within last 5 minutes for the same user
    cutoff = now - timedelta(minutes=5)
    dup_res = await db.execute(
        select(SyncedSMS)
        .where(
            SyncedSMS.user_id == user_id,
            SyncedSMS.sender == sender,
            SyncedSMS.body == body,
            SyncedSMS.created_at >= cutoff,
        )
        .order_by(SyncedSMS.created_at.desc())
        .limit(1)
    )
    existing = dup_res.scalar_one_or_none()
    if existing is not None:
        return sms_to_out(existing)

    item = SyncedSMS(
        user_id=user_id,
        sender=sender[:160],
        body=body,
        received_at=received_at,
        source=payload.source.strip() or "ios_shortcut",
        created_at=now,
    )
    db.add(item)
    await db.commit()
    await db.refresh(item)
    return sms_to_out(item)


async def list_recent_sms(
    db: AsyncSession, user_id: str, limit: int = 30
) -> list[SyncedSMSOut]:
    res = await db.execute(
        select(SyncedSMS)
        .where(SyncedSMS.user_id == user_id)
        .order_by(SyncedSMS.received_at.desc())
        .limit(limit)
    )
    return [sms_to_out(m) for m in res.scalars().all()]


async def delete_sms(db: AsyncSession, user_id: str, sms_id: str) -> bool:
    res = await db.execute(
        select(SyncedSMS).where(
            SyncedSMS.id == sms_id,
            SyncedSMS.user_id == user_id,
        )
    )
    item = res.scalar_one_or_none()
    if item is None:
        return False
    await db.delete(item)
    await db.commit()
    return True


def format_sms_for_prompt(
    messages: list[SyncedSMSOut], tz_name: str = "Asia/Shanghai"
) -> str:
    if not messages:
        return ""
    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc
    lines: list[str] = []
    for m in messages[:12]:
        dt = m.received_at if m.received_at.tzinfo else m.received_at.replace(tzinfo=timezone.utc)
        time_str = dt.astimezone(tz).strftime("%m-%d %H:%M")
        clean_body = m.body[:180].replace("\n", " ")
        lines.append(f"- [{time_str}] 来自 {m.sender}：{clean_body}")
    return "\n".join(lines)
