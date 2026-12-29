from __future__ import annotations

import asyncio
import json
import logging
import re
from datetime import datetime, timedelta, timezone
from typing import Any
from zoneinfo import ZoneInfo

from sqlalchemy import select
from sqlalchemy.exc import IntegrityError
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import Briefing, StreamMessage
from app.llm.prompts import build_briefing_prompt
from app.llm.router import LLMRouter, llm_router
from app.schemas import (
    BriefingCard,
    BriefingCardBlock,
    BriefingOut,
    BriefingPeriodLiteral,
    DayBriefingsOut,
)
from app.services.apple_health_service import (
    format_apple_health_for_prompt,
    get_apple_health_state,
)
from app.services.calendar_service import format_schedule_for_prompt, list_upcoming_events
from app.services.email_service import format_emails_for_prompt, list_recent_emails
from app.services.location_service import format_location_for_prompt, get_latest_location
from app.services.memory_service import format_memories_for_prompt, list_memories
from app.services.push_service import send_push_webhook
from app.services.settings_service import get_preferences, resolve_provider_spec
from app.services.weather_service import fetch_weather_context_for_briefing

logger = logging.getLogger(__name__)

_VALID_TONES = {"warning", "neutral", "action", "highlight", "info"}
_VALID_ACCENTS = {"teal", "blue", "amber", "coral", "indigo", "green"}
_VALID_ACTIONS = {
    "none",
    "ask_nomi",
    "sync_calendar",
    "open_memories",
    "open_health",
    "open_settings",
}


def _normalize_period(raw: str | None) -> BriefingPeriodLiteral:
    return "evening" if raw == "evening" else "morning"


def _normalize_cards(raw_cards: Any) -> list[BriefingCard]:
    if not isinstance(raw_cards, list):
        return []
    cards: list[BriefingCard] = []
    for idx, item in enumerate(raw_cards[:6]):
        if not isinstance(item, dict):
            continue
        title = str(item.get("title") or "").strip()
        if not title:
            continue
        raw_blocks = item.get("blocks")
        blocks: list[BriefingCardBlock] = []
        if isinstance(raw_blocks, list):
            for b in raw_blocks[:4]:
                if not isinstance(b, dict):
                    continue
                content = str(b.get("content") or "").strip()
                if not content:
                    continue
                tone = str(b.get("tone") or "neutral").strip().lower()
                if tone not in _VALID_TONES:
                    tone = "neutral"
                blocks.append(
                    BriefingCardBlock(
                        tone=tone,  # type: ignore[arg-type]
                        icon=str(b.get("icon") or "info.circle").strip()[:48],
                        label=str(b.get("label") or "").strip()[:40],
                        content=content[:400],
                    )
                )
        accent = str(item.get("accent") or "teal").strip().lower()
        if accent not in _VALID_ACCENTS:
            accent = "teal"
        action_type = str(item.get("primary_action_type") or "none").strip().lower()
        if action_type not in _VALID_ACTIONS:
            action_type = "none"
        primary_label = str(item.get("primary_action_label") or "").strip()[:40]
        if not primary_label:
            action_type = "none"
        cards.append(
            BriefingCard(
                id=str(item.get("id") or f"card-{idx + 1}").strip()[:48],
                category=str(item.get("category") or "今日要点").strip()[:40],
                badge=str(item.get("badge") or "").strip()[:32],
                icon=str(item.get("icon") or "sparkles").strip()[:48],
                accent=accent,  # type: ignore[arg-type]
                title=title[:120],
                summary=str(item.get("summary") or "").strip()[:300],
                blocks=blocks,
                primary_action_label=primary_label,
                primary_action_type=action_type,  # type: ignore[arg-type]
                primary_action_prompt=str(item.get("primary_action_prompt") or "").strip()[:300],
                ask_prompt=str(item.get("ask_prompt") or f"关于「{title}」，帮我展开讲讲并给出下一步建议").strip()[:300],
            )
        )
    return cards


def briefing_to_out(b: Briefing) -> BriefingOut:
    try:
        highlights = json.loads(b.highlights_json)
        if not isinstance(highlights, list):
            highlights = []
    except Exception:
        highlights = []
    try:
        raw_cards = json.loads(b.cards_json) if b.cards_json else []
    except Exception:
        raw_cards = []
    cards = _normalize_cards(raw_cards)
    return BriefingOut(
        id=b.id,
        briefing_date=b.briefing_date,
        period=_normalize_period(getattr(b, "period", "morning")),
        title=b.title,
        summary_markdown=b.summary_markdown,
        highlights=[str(h) for h in highlights],
        cards=cards,
        is_read=b.is_read,
        generated_at=b.generated_at,
    )


_briefing_gen_locks: dict[tuple[str, str, str], asyncio.Lock] = {}


def _get_briefing_lock(user_id: str, day_str: str, period: str) -> asyncio.Lock:
    if len(_briefing_gen_locks) > 512:
        for k in list(_briefing_gen_locks.keys()):
            if not _briefing_gen_locks[k].locked():
                _briefing_gen_locks.pop(k, None)
    key = (user_id, day_str, period)
    lock = _briefing_gen_locks.get(key)
    if lock is None:
        lock = asyncio.Lock()
        _briefing_gen_locks[key] = lock
    return lock


def _event_local_dt(dt: datetime | None, tz: ZoneInfo | timezone) -> datetime | None:
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc).astimezone(tz)
    return dt.astimezone(tz)


def _local_now(tz_name: str) -> datetime:
    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc
    return datetime.now(tz)


def _local_today_str(tz_name: str) -> str:
    return _local_now(tz_name).strftime("%Y-%m-%d")


async def get_today_briefing(
    db: AsyncSession,
    user_id: str,
    period: BriefingPeriodLiteral | None = None,
) -> BriefingOut | None:
    prefs = await get_preferences(db, user_id)
    today = _local_today_str(prefs.timezone)

    if period is not None:
        res = await db.execute(
            select(Briefing).where(
                Briefing.user_id == user_id,
                Briefing.briefing_date == today,
                Briefing.period == period,
            )
        )
        row = res.scalar_one_or_none()
        return briefing_to_out(row) if row else None

    res = await db.execute(
        select(Briefing)
        .where(
            Briefing.user_id == user_id,
            Briefing.briefing_date == today,
        )
        .order_by(Briefing.generated_at.desc())
        .limit(1)
    )
    row = res.scalar_one_or_none()
    if row is not None:
        return briefing_to_out(row)

    latest_res = await db.execute(
        select(Briefing)
        .where(Briefing.user_id == user_id)
        .order_by(Briefing.briefing_date.desc(), Briefing.generated_at.desc())
        .limit(1)
    )
    latest = latest_res.scalar_one_or_none()
    return briefing_to_out(latest) if latest else None


async def get_day_briefings(
    db: AsyncSession,
    user_id: str,
    target_date: str | None = None,
) -> DayBriefingsOut:
    prefs = await get_preferences(db, user_id)
    day_str = target_date or _local_today_str(prefs.timezone)
    res = await db.execute(
        select(Briefing).where(
            Briefing.user_id == user_id,
            Briefing.briefing_date == day_str,
        )
    )
    rows = list(res.scalars().all())
    morning: BriefingOut | None = None
    evening: BriefingOut | None = None
    for r in rows:
        out = briefing_to_out(r)
        if out.period == "evening":
            evening = out
        else:
            morning = out
    return DayBriefingsOut(date=day_str, morning=morning, evening=evening)


async def get_today_briefings_context_text(db: AsyncSession, user_id: str) -> str:
    bundle = await get_day_briefings(db, user_id)
    sections: list[str] = []
    if bundle.morning:
        sections.append(
            f"### 早间简报（{bundle.morning.title}）\n{bundle.morning.summary_markdown}"
        )
    if bundle.evening:
        sections.append(
            f"### 晚间简报（{bundle.evening.title}）\n{bundle.evening.summary_markdown}"
        )
    if sections:
        return "\n\n".join(sections)
    latest = await get_today_briefing(db, user_id)
    return latest.summary_markdown if latest else ""


async def list_briefings(
    db: AsyncSession,
    user_id: str,
    limit: int = 30,
    period: BriefingPeriodLiteral | None = None,
) -> list[BriefingOut]:
    stmt = select(Briefing).where(Briefing.user_id == user_id)
    if period is not None:
        stmt = stmt.where(Briefing.period == period)
    stmt = stmt.order_by(Briefing.briefing_date.desc(), Briefing.generated_at.desc()).limit(limit)
    res = await db.execute(stmt)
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


def _build_fallback_cards(
    *,
    period: BriefingPeriodLiteral,
    day_str: str,
    now_local: datetime,
    events: list[Any],
    recent_emails: list[Any],
    weather_text: str,
    health_text: str,
    memories: list[Any],
    recent_msgs: list[Any],
) -> list[BriefingCard]:
    is_evening = period == "evening"
    cards: list[BriefingCard] = []

    calendar_events = [ev for ev in events if ev.kind == "calendar"]
    reminders = [ev for ev in events if ev.kind == "reminder" and not ev.is_completed]

    tomorrow_str = (now_local + timedelta(days=1)).strftime("%Y-%m-%d")

    if is_evening:
        # Card 1: Today recap & pending reminders
        recap_blocks: list[BriefingCardBlock] = []
        if reminders:
            rem_lines = "、".join(r.title for r in reminders[:3])
            recap_blocks.append(
                BriefingCardBlock(
                    tone="warning",
                    icon="clock.badge.exclamationmark",
                    label="待收尾提醒",
                    content=f"还有 {len(reminders)} 项未完成待办：{rem_lines}",
                )
            )
        if recent_msgs:
            user_msgs = [m for m in recent_msgs if m.role == "user"]
            if user_msgs:
                latest_topic = user_msgs[-1].content.strip().replace("\n", " ")[:64]
                recap_blocks.append(
                    BriefingCardBlock(
                        tone="neutral",
                        icon="bubble.left.and.bubble.right",
                        label="今日对话焦点",
                        content=f"今天共进行了 {len(user_msgs)} 轮交流，最近关注：「{latest_topic}」",
                    )
                )
        recap_blocks.append(
            BriefingCardBlock(
                tone="action",
                icon="moon.stars",
                label="今晚一步",
                content=(
                    "花 3 分钟确认未完成事项是否顺延到明天，让大脑安心下班。"
                    if reminders
                    else "今天节奏已经收拢，可以轻松收尾，准备明天的安排。"
                ),
            )
        )
        cards.append(
            BriefingCard(
                id="evening-recap",
                category="今日复盘",
                badge="待收尾" if reminders else "已收拢",
                icon="moon.stars",
                accent="indigo",
                title=(
                    f"还有 {len(reminders)} 项待办待收尾，睡前快速确认"
                    if reminders
                    else f"{day_str} 今日节奏复盘"
                ),
                summary="汇总今天的提醒状态与近期关注重点，帮你平静结束这一天。",
                blocks=recap_blocks,
                primary_action_label="同步系统日历" if reminders else "复盘今天",
                primary_action_type="sync_calendar" if reminders else "ask_nomi",
                primary_action_prompt="帮我一起复盘今天的进展，并整理明天最重要的 3 件事",
                ask_prompt="帮我复盘今天还没收尾的事项，决定哪些明天优先做",
            )
        )

        # Card 2: Tomorrow schedule preview
        tz = now_local.tzinfo or timezone.utc
        tomorrow_events = [
            ev
            for ev in calendar_events
            if ev.start_at is not None
            and (_event_local_dt(ev.start_at, tz).strftime("%Y-%m-%d") == tomorrow_str)  # type: ignore[union-attr]
        ]
        if tomorrow_events or calendar_events:
            target_list = tomorrow_events or calendar_events[:3]
            preview_lines = "\n".join(
                f"· {_event_local_dt(ev.start_at, tz).strftime('%H:%M') + ' ' if ev.start_at else ''}{ev.title}"  # type: ignore[union-attr]
                for ev in target_list[:4]
            )
            cards.append(
                BriefingCard(
                    id="evening-tomorrow",
                    category="明日预告",
                    badge=f"{len(target_list)} 项安排",
                    icon="calendar",
                    accent="teal",
                    title=f"明天有 {len(target_list)} 项重点日程，提前留好余量",
                    summary="",
                    blocks=[
                        BriefingCardBlock(
                            tone="highlight",
                            icon="calendar.badge.clock",
                            label="即将到来",
                            content=preview_lines,
                        ),
                        BriefingCardBlock(
                            tone="action",
                            icon="sparkles",
                            label="明早准备",
                            content="提前确认第一场安排的时间与所需资料，明早开局更从容。",
                        ),
                    ],
                    primary_action_label="梳理明日计划",
                    primary_action_type="ask_nomi",
                    primary_action_prompt="结合我明天的日程和待办，帮我规划一下明日时间块",
                    ask_prompt="帮我看看明天的日程有没有冲突或需要提前准备的地方",
                )
            )
    else:
        # Morning Card 1: Schedule & Reminders
        tz = now_local.tzinfo or timezone.utc
        if events:
            cal_lines = "、".join(
                f"{_event_local_dt(ev.start_at, tz).strftime('%H:%M') + ' ' if ev.start_at else ''}{ev.title}"  # type: ignore[union-attr]
                for ev in calendar_events[:3]
            )
            rem_lines = "、".join(r.title for r in reminders[:3])
            blocks: list[BriefingCardBlock] = []
            if calendar_events:
                blocks.append(
                    BriefingCardBlock(
                        tone="highlight",
                        icon="calendar",
                        label=f"近期日程（{len(calendar_events)}）",
                        content=cal_lines,
                    )
                )
            if reminders:
                blocks.append(
                    BriefingCardBlock(
                        tone="warning",
                        icon="checklist",
                        label=f"待办提醒（{len(reminders)}）",
                        content=rem_lines,
                    )
                )
            blocks.append(
                BriefingCardBlock(
                    tone="action",
                    icon="sparkles",
                    label="今天一步",
                    content="先锁定上午最核心的一件事，其余琐事集中处理。",
                )
            )
            cards.append(
                BriefingCard(
                    id="morning-schedule",
                    category="日程与待办",
                    badge=f"共 {len(events)} 项",
                    icon="calendar",
                    accent="teal",
                    title=f"今天有 {len(events)} 项日程与待办，先抓住核心节点",
                    summary="",
                    blocks=blocks,
                    primary_action_label="同步系统日历",
                    primary_action_type="sync_calendar",
                    primary_action_prompt="",
                    ask_prompt="帮我结合今天的日程和待办，排出优先顺序并给一个时间节奏建议",
                )
            )
        else:
            cards.append(
                BriefingCard(
                    id="morning-schedule-empty",
                    category="日程同步",
                    badge="暂无安排",
                    icon="calendar",
                    accent="blue",
                    title="今天暂未同步到日历日程，随时可以安排重点",
                    summary="开启系统日历或提醒事项同步后，Nomi 会在每天清晨自动为你梳理时间节奏。",
                    blocks=[
                        BriefingCardBlock(
                            tone="neutral",
                            icon="calendar.badge.plus",
                            label="当前状态",
                            content="未检测到未来 48 小时内的已同步日程或未完成提醒。",
                        ),
                        BriefingCardBlock(
                            tone="action",
                            icon="sparkles",
                            label="今天一步",
                            content="点击下方同步日历，或直接告诉 Nomi 你今天最想推进的 1~3 件事。",
                        ),
                    ],
                    primary_action_label="同步系统日历",
                    primary_action_type="sync_calendar",
                    primary_action_prompt="",
                    ask_prompt="今天暂时没有日程安排，帮我梳理一下今天可以优先推进的重点吧",
                )
            )

    # Weather card if available
    if weather_text:
        short_weather = weather_text.strip().splitlines()[0][:140]
        cards.append(
            BriefingCard(
                id=f"{period}-weather",
                category="天气与出行",
                badge="实时气象",
                icon="sun.max" if not is_evening else "cloud.moon",
                accent="blue",
                title="出门前留意今日天气与温差变化" if not is_evening else "今晚与明日天气参考",
                summary=short_weather,
                blocks=[
                    BriefingCardBlock(
                        tone="info",
                        icon="thermometer.medium",
                        label="气象概览",
                        content=weather_text.strip()[:220],
                    )
                ],
                primary_action_label="",
                primary_action_type="none",
                ask_prompt="结合今天的天气情况，给我具体的穿衣和出行建议",
            )
        )

    # Health card if available
    if health_text:
        health_snippet = "\n".join(health_text.strip().splitlines()[:3])[:220]
        cards.append(
            BriefingCard(
                id=f"{period}-health",
                category="Apple 健康",
                badge="昨晚睡眠" if not is_evening else "今日活动",
                icon="heart.fill",
                accent="coral",
                title="关注身体恢复与今日精力节奏" if not is_evening else "今日身体活动与晚间放松建议",
                summary="",
                blocks=[
                    BriefingCardBlock(
                        tone="action",
                        icon="figure.walk",
                        label="健康摘要",
                        content=health_snippet,
                    )
                ],
                primary_action_label="查看健康记忆",
                primary_action_type="open_health",
                ask_prompt="结合我最近的 Apple 健康和睡眠数据，分析一下我的身体恢复状态",
            )
        )

    # Unread emails card if available
    unread_emails = [m for m in recent_emails if m.is_unread]
    if unread_emails:
        top_subjects = "\n".join(f"· {m.subject or '(无主题)'}" for m in unread_emails[:3])
        cards.append(
            BriefingCard(
                id=f"{period}-emails",
                category="收件箱动态",
                badge=f"{len(unread_emails)} 封未读",
                icon="envelope.badge",
                accent="amber",
                title=f"有 {len(unread_emails)} 封未读邮件待过目",
                summary="",
                blocks=[
                    BriefingCardBlock(
                        tone="warning",
                        icon="envelope.open",
                        label="近期未读",
                        content=top_subjects,
                    )
                ],
                primary_action_label="总结重要邮件",
                primary_action_type="ask_nomi",
                primary_action_prompt="帮我梳理一下最近的未读邮件，挑出最需要优先回复的",
                ask_prompt="帮我看看最近未读邮件里有哪些重要事项需要处理",
            )
        )

    # Memory / Focus card when we still have fewer than 2 cards
    if len(cards) < 2 and memories:
        mem_lines = "\n".join(
            f"· {m.title or m.content[:36]}" for m in memories[:3]
        )
        cards.append(
            BriefingCard(
                id=f"{period}-focus",
                category="近期关注",
                badge="长期记忆",
                icon="sparkles",
                accent="green",
                title="结合你的长期关注保持节奏",
                summary="",
                blocks=[
                    BriefingCardBlock(
                        tone="neutral",
                        icon="brain",
                        label="记忆锚点",
                        content=mem_lines,
                    )
                ],
                primary_action_label="查看长期记忆",
                primary_action_type="open_memories",
                ask_prompt="结合你记住的我的近期项目和偏好，给我今天的一条重点建议",
            )
        )

    return cards


async def generate_today_briefing(
    db: AsyncSession,
    user_id: str,
    period: BriefingPeriodLiteral = "morning",
    force: bool = True,
    provider_id: str | None = None,
    target_date: str | None = None,
    router: LLMRouter = llm_router,
) -> BriefingOut:
    norm_period = _normalize_period(period)
    prefs = await get_preferences(db, user_id)
    now_local = _local_now(prefs.timezone)
    day_str = target_date or now_local.strftime("%Y-%m-%d")

    lock = _get_briefing_lock(user_id, day_str, norm_period)
    async with lock:
        return await _generate_today_briefing_locked(
            db=db,
            user_id=user_id,
            norm_period=norm_period,
            prefs=prefs,
            now_local=now_local,
            day_str=day_str,
            force=force,
            provider_id=provider_id,
            router=router,
        )


async def _generate_today_briefing_locked(
    db: AsyncSession,
    user_id: str,
    norm_period: BriefingPeriodLiteral,
    prefs: Any,
    now_local: datetime,
    day_str: str,
    force: bool,
    provider_id: str | None,
    router: LLMRouter,
) -> BriefingOut:

    existing_res = await db.execute(
        select(Briefing).where(
            Briefing.user_id == user_id,
            Briefing.briefing_date == day_str,
            Briefing.period == norm_period,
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
        .limit(10)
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

    is_evening = norm_period == "evening"
    title = f"晚安，{prefs.user_name}" if is_evening else f"早安，{prefs.user_name}"
    highlights: list[str] = []
    summary_markdown = ""
    cards: list[BriefingCard] = []

    if provider is not None and provider.api_key.strip():
        prompt = build_briefing_prompt(
            user_name=prefs.user_name,
            date_str=day_str,
            schedule_text=schedule_text,
            memories_text=memories_text,
            recent_chat_text=recent_chat_text,
            emails_text=emails_text,
            location_text=location_text,
            weather_text=weather_text,
            health_text=health_text,
            period=norm_period,
            briefing_preferences_prompt=prefs.briefing_preferences_prompt,
        )
        try:
            from app.services.connector_common import extract_json_value

            raw = await router.complete_chat(
                provider,
                [{"role": "user", "content": prompt}],
                temperature=0.4,
            )
            parsed = extract_json_value(raw, dict) or {}
            title = str(parsed.get("title") or title).strip()[:120]
            raw_highlights = parsed.get("highlights")
            if isinstance(raw_highlights, list):
                highlights = [str(x) for x in raw_highlights[:5]]
            summary_markdown = str(parsed.get("summary_markdown") or "").strip()
            cards = _normalize_cards(parsed.get("cards"))
        except Exception as exc:
            logger.warning("LLM briefing generation failed, using structured fallback: %s", exc)

    if not cards:
        cards = _build_fallback_cards(
            period=norm_period,
            day_str=day_str,
            now_local=now_local,
            events=events,
            recent_emails=recent_emails,
            weather_text=weather_text,
            health_text=health_text,
            memories=memories,
            recent_msgs=recent_msgs,
        )

    if not summary_markdown:
        weather_heading = "今晚与明日天气" if is_evening else "今日天气"
        weather_block = f"\n\n### {weather_heading}\n\n{weather_text}" if weather_text else ""
        health_block = f"\n\n### 健康与睡眠概览\n\n{health_text}" if health_text else ""
        if is_evening:
            if events:
                highlights = highlights or [
                    f"待关注：{ev.title}" for ev in events[:3]
                ]
                summary_markdown = (
                    f"### {day_str} 晚间复盘与明日预告\n\n"
                    f"{schedule_text}\n\n"
                    f"当前共有 **{len(events)}** 项近期安排与待办。睡前花几分钟确认明日优先项，可以让明天开局更轻松。"
                    f"{weather_block}{health_block}"
                )
            else:
                highlights = highlights or [
                    "今日日程已收拢，可安心休息",
                    "随时告诉我明天的重点计划，明早晨报将为你梳理",
                ]
                summary_markdown = (
                    f"### {day_str} 晚间简报\n\n"
                    "今天暂时没有未处理的已同步日程。你可以在对话中快速记下明天的想法，明早的早间简报会自动帮你接上节奏。"
                    f"{weather_block}{health_block}"
                )
        else:
            if events:
                tz = now_local.tzinfo or timezone.utc
                highlights = highlights or [
                    f"{_event_local_dt(ev.start_at, tz).strftime('%H:%M') + ' ' if ev.start_at else ''}{ev.title}"  # type: ignore[union-attr]
                    for ev in events[:3]
                ]
                summary_markdown = (
                    f"### {day_str} 今日日程与待办\n\n"
                    f"{schedule_text}\n\n"
                    f"共有 **{len(events)}** 项近期安排。"
                    "配置大模型 API Key 后，Nomi 将为你提供更深度的智能总结与主动准备建议。"
                    f"{weather_block}{health_block}"
                )
            else:
                highlights = highlights or [
                    "今日暂无已同步日程",
                    "可随时在对话流中告诉我今天的重点计划",
                ]
                summary_markdown = (
                    f"### {day_str} 晨间概览\n\n"
                    "今天暂时还没有同步到日历事件或提醒事项。你可以直接在对话中告诉我今天的安排，"
                    "或在设置中开启系统日历同步。"
                    f"{weather_block}{health_block}"
                )

    if not highlights and cards:
        highlights = [c.title for c in cards[:3]]

    cards_json_str = json.dumps(
        [c.model_dump(mode="json") for c in cards], ensure_ascii=False
    )
    now = datetime.now(timezone.utc)
    if existing is None:
        existing = Briefing(
            user_id=user_id,
            briefing_date=day_str,
            period=norm_period,
            title=title,
            summary_markdown=summary_markdown,
            highlights_json=json.dumps(highlights, ensure_ascii=False),
            cards_json=cards_json_str,
            is_read=False,
            generated_at=now,
        )
        db.add(existing)
    else:
        existing.title = title
        existing.summary_markdown = summary_markdown
        existing.highlights_json = json.dumps(highlights, ensure_ascii=False)
        existing.cards_json = cards_json_str
        existing.is_read = False
        existing.generated_at = now

    try:
        await db.commit()
    except IntegrityError:
        await db.rollback()
        retry_res = await db.execute(
            select(Briefing).where(
                Briefing.user_id == user_id,
                Briefing.briefing_date == day_str,
                Briefing.period == norm_period,
            )
        )
        existing = retry_res.scalar_one()
        existing.title = title
        existing.summary_markdown = summary_markdown
        existing.highlights_json = json.dumps(highlights, ensure_ascii=False)
        existing.cards_json = cards_json_str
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
