from __future__ import annotations

import json
import logging
import re
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import Briefing, StreamMessage
from app.llm.prompts import build_briefing_prompt
from app.llm.router import LLMRouter, llm_router
from app.schemas import BriefingOut
from app.services.calendar_service import format_schedule_for_prompt, list_upcoming_events
from app.services.email_service import format_emails_for_prompt, list_recent_emails
from app.services.memory_service import format_memories_for_prompt, list_memories
from app.services.push_service import send_push_webhook
from app.services.settings_service import get_preferences, resolve_provider_spec
from app.services.location_service import format_location_for_prompt, get_latest_location
from app.services.weather_service import fetch_weather_context_for_briefing
from app.services.apple_health_service import (
    format_apple_health_for_prompt,
    get_apple_health_state,
)

logger = logging.getLogger(__name__)


def briefing_to_out(b: Briefing) -> BriefingOut:
    try:
        highlights = json.loads(b.highlights_json)
        if not isinstance(highlights, list):
            highlights = []
    except Exception:
        highlights = []
    return BriefingOut(
        id=b.id,
        briefing_date=b.briefing_date,
        title=b.title,
        summary_markdown=b.summary_markdown,
        highlights=[str(h) for h in highlights],
        is_read=b.is_read,
        generated_at=b.generated_at,
    )


def _local_today_str(tz_name: str) -> str:
    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc
    return datetime.now(tz).strftime("%Y-%m-%d")


async def get_today_briefing(db: AsyncSession, user_id: str) -> BriefingOut | None:
    prefs = await get_preferences(db, user_id)
    today = _local_today_str(prefs.timezone)
    res = await db.execute(
        select(Briefing).where(
            Briefing.user_id == user_id,
            Briefing.briefing_date == today,
        )
    )
    row = res.scalar_one_or_none()
    if row is not None:
        return briefing_to_out(row)
    # Fallback to latest briefing if none generated today yet
    latest_res = await db.execute(
        select(Briefing)
        .where(Briefing.user_id == user_id)
        .order_by(Briefing.briefing_date.desc())
        .limit(1)
    )
    latest = latest_res.scalar_one_or_none()
    return briefing_to_out(latest) if latest else None


async def list_briefings(
    db: AsyncSession, user_id: str, limit: int = 14
) -> list[BriefingOut]:
    res = await db.execute(
        select(Briefing)
        .where(Briefing.user_id == user_id)
        .order_by(Briefing.briefing_date.desc())
        .limit(limit)
    )
    return [briefing_to_out(b) for b in res.scalars().all()]


async def mark_briefing_read(
    db: AsyncSession, user_id: str, briefing_id: str
) -> BriefingOut | None:
    res = await db.execute(
        select(Briefing).where(
            Briefing.id == briefing_id,
            Briefing.user_id == user_id,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return None
    row.is_read = True
    await db.commit()
    await db.refresh(row)
    return briefing_to_out(row)


async def generate_today_briefing(
    db: AsyncSession,
    user_id: str,
    force: bool = True,
    provider_id: str | None = None,
    router: LLMRouter = llm_router,
) -> BriefingOut:
    prefs = await get_preferences(db, user_id)
    today = _local_today_str(prefs.timezone)

    existing_res = await db.execute(
        select(Briefing).where(
            Briefing.user_id == user_id,
            Briefing.briefing_date == today,
        )
    )
    existing = existing_res.scalar_one_or_none()
    if existing is not None and not force:
        return briefing_to_out(existing)

    events = await list_upcoming_events(db, user_id, days_ahead=2)
    recent_emails = await list_recent_emails(db, user_id, limit=10)
    memories = await list_memories(db, user_id, limit=12)
    latest_location = await get_latest_location(db, user_id)
    apple_health_state = await get_apple_health_state(db, user_id)
    recent_res = await db.execute(
        select(StreamMessage)
        .where(StreamMessage.user_id == user_id)
        .order_by(StreamMessage.created_at.desc())
        .limit(8)
    )
    recent_msgs = list(reversed(recent_res.scalars().all()))
    recent_chat_text = "\n".join(
        f"{'用户' if m.role == 'user' else 'Nomi'}：{m.content[:240]}"
        for m in recent_msgs
        if m.role in ("user", "assistant")
    )

    schedule_text = format_schedule_for_prompt(events, tz_name=prefs.timezone)
    emails_text = format_emails_for_prompt(recent_emails, tz_name=prefs.timezone)
    memories_text = format_memories_for_prompt(memories)
    location_text = format_location_for_prompt(latest_location, tz_name=prefs.timezone)
    try:
        now_local = datetime.now(ZoneInfo(prefs.timezone))
    except Exception:
        now_local = datetime.now(timezone.utc)
    weather_text = await fetch_weather_context_for_briefing(
        db=db,
        user_id=user_id,
        now_local=now_local,
        latest_location=latest_location,
    )
    health_text = format_apple_health_for_prompt(
        apple_health_state, tz_name=prefs.timezone, detailed=True
    )
    provider = await resolve_provider_spec(db, user_id, provider_id=provider_id)

    title = f"早安，{prefs.user_name}"
    highlights: list[str] = []
    summary_markdown = ""

    if provider is not None and provider.api_key.strip():
        prompt = build_briefing_prompt(
            user_name=prefs.user_name,
            date_str=today,
            schedule_text=schedule_text,
            memories_text=memories_text,
            recent_chat_text=recent_chat_text,
            emails_text=emails_text,
            location_text=location_text,
            weather_text=weather_text,
            health_text=health_text,
        )
        try:
            raw = await router.complete_chat(
                provider,
                [{"role": "user", "content": prompt}],
                temperature=0.4,
            )
            match = re.search(r"\{[\s\S]*\}", raw)
            parsed = json.loads(match.group(0)) if match else {}
            title = str(parsed.get("title") or title)
            raw_highlights = parsed.get("highlights")
            if isinstance(raw_highlights, list):
                highlights = [str(x) for x in raw_highlights[:5]]
            summary_markdown = str(parsed.get("summary_markdown") or raw)
        except Exception as exc:
            logger.warning("LLM briefing generation failed, using structured fallback: %s", exc)

    if not summary_markdown:
        weather_block = f"\n\n### 今日天气\n\n{weather_text}" if weather_text else ""
        health_block = f"\n\n### 健康与睡眠概览\n\n{health_text}" if health_text else ""
        if events:
            highlights = [
                f"{ev.start_at.strftime('%H:%M') + ' ' if ev.start_at else ''}{ev.title}"
                for ev in events[:3]
            ]
            summary_markdown = (
                f"### {today} 今日日程与待办\n\n"
                f"{schedule_text}\n\n"
                f"共有 **{len(events)}** 项近期安排。"
                "配置大模型 API Key 后，Nomi 将为你提供更深度的智能总结与主动准备建议。"
                f"{weather_block}{health_block}"
            )
        else:
            highlights = ["今日暂无已同步日程", "可随时在对话流中告诉我今天的重点计划"]
            summary_markdown = (
                f"### {today} 晨间概览\n\n"
                "今天暂时还没有同步到日历事件或提醒事项。你可以直接在下方对话流中告诉我今天的安排，"
                "或在设置中开启系统日历同步。"
                f"{weather_block}{health_block}"
            )

    now = datetime.now(timezone.utc)
    if existing is None:
        existing = Briefing(
            user_id=user_id,
            briefing_date=today,
            title=title,
            summary_markdown=summary_markdown,
            highlights_json=json.dumps(highlights, ensure_ascii=False),
            is_read=False,
            generated_at=now,
        )
        db.add(existing)
    else:
        existing.title = title
        existing.summary_markdown = summary_markdown
        existing.highlights_json = json.dumps(highlights, ensure_ascii=False)
        existing.is_read = False
        existing.generated_at = now

    await db.commit()
    await db.refresh(existing)

    if prefs.push_webhook_url:
        await send_push_webhook(
            prefs.push_webhook_url,
            title=title,
            body=" / ".join(highlights) if highlights else summary_markdown[:180],
        )

    return briefing_to_out(existing)
