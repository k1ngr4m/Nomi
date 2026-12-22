from __future__ import annotations

import json
import logging
import re
from collections.abc import AsyncGenerator
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import StreamMessage
from app.llm.prompts import build_stream_system_prompt
from app.llm.router import LLMRouter, llm_router
from app.schemas import StreamMessageOut
from app.services.briefing_service import get_today_briefing
from app.services.calendar_service import format_schedule_for_prompt, list_upcoming_events
from app.services.email_service import format_emails_for_prompt, list_recent_emails
from app.services.sms_service import format_sms_for_prompt, list_recent_sms
from app.services.memory_service import (
    extract_memories_from_turn,
    format_memories_for_prompt,
    search_memories,
)
from app.services.settings_service import get_preferences, resolve_provider_spec
from app.services.location_service import format_location_for_prompt, get_latest_location

logger = logging.getLogger(__name__)
ACTION_BLOCK_RE = re.compile(r"```nomi_action\s*([\s\S]*?)```", re.MULTILINE)


def message_to_out(msg: StreamMessage) -> StreamMessageOut:
    try:
        meta = json.loads(msg.metadata_json)
        if not isinstance(meta, dict):
            meta = {}
    except Exception:
        meta = {}
    return StreamMessageOut(
        id=msg.id,
        role=msg.role,  # type: ignore[arg-type]
        content=msg.content,
        metadata=meta,
        created_at=msg.created_at,
    )


async def list_stream_messages(
    db: AsyncSession,
    user_id: str,
    limit: int = 50,
    before_id: str | None = None,
) -> list[StreamMessageOut]:
    stmt = select(StreamMessage).where(StreamMessage.user_id == user_id)
    if before_id:
        ref_res = await db.execute(
            select(StreamMessage).where(
                StreamMessage.id == before_id,
                StreamMessage.user_id == user_id,
            )
        )
        ref_msg = ref_res.scalar_one_or_none()
        if ref_msg is not None:
            stmt = stmt.where(StreamMessage.created_at < ref_msg.created_at)

    stmt = stmt.order_by(StreamMessage.created_at.desc()).limit(limit)
    res = await db.execute(stmt)
    rows = list(reversed(res.scalars().all()))
    return [message_to_out(r) for r in rows]


def _extract_client_actions(text: str) -> tuple[str, list[dict]]:
    actions: list[dict] = []

    def _collect(match: re.Match[str]) -> str:
        raw_json = match.group(1).strip()
        try:
            parsed = json.loads(raw_json)
            if isinstance(parsed, dict) and "action" in parsed:
                actions.append(parsed)
        except json.JSONDecodeError:
            pass
        return ""

    cleaned = ACTION_BLOCK_RE.sub(_collect, text).strip()
    return cleaned, actions


def _sse_event(event_type: str, data: dict) -> str:
    payload = json.dumps(data, ensure_ascii=False, default=str)
    return f"event: {event_type}\ndata: {payload}\n\n"


async def stream_user_turn(
    db: AsyncSession,
    user_id: str,
    content: str,
    provider_id: str | None = None,
    client_timezone: str | None = None,
    router: LLMRouter = llm_router,
) -> AsyncGenerator[str, None]:
    # 1. Persist user message
    user_msg = StreamMessage(
        user_id=user_id,
        role="user",
        content=content.strip(),
        metadata_json="{}",
    )
    db.add(user_msg)
    await db.commit()
    await db.refresh(user_msg)

    yield _sse_event("user_message", message_to_out(user_msg).model_dump(mode="json"))

    # 2. Assemble context (preferences, memories, schedule, today's briefing, recent stream)
    prefs = await get_preferences(db, user_id)
    tz_name = client_timezone or prefs.timezone
    try:
        now_local = datetime.now(ZoneInfo(tz_name))
    except Exception:
        now_local = datetime.now(timezone.utc)

    provider = await resolve_provider_spec(db, user_id, provider_id=provider_id)
    relevant_memories = await search_memories(
        db, user_id=user_id, query=content, limit=8, provider=provider, router=router
    )
    upcoming_events = await list_upcoming_events(db, user_id, days_ahead=7)
    recent_emails = await list_recent_emails(db, user_id, limit=12)
    recent_sms = await list_recent_sms(db, user_id, limit=12)
    today_briefing = await get_today_briefing(db, user_id)
    latest_location = await get_latest_location(db, user_id)

    system_prompt = build_stream_system_prompt(
        user_name=prefs.user_name,
        now_local=now_local,
        memories_text=format_memories_for_prompt(relevant_memories),
        schedule_text=format_schedule_for_prompt(upcoming_events, tz_name=tz_name),
        briefing_text=today_briefing.summary_markdown if today_briefing else "",
        emails_text=format_emails_for_prompt(recent_emails, tz_name=tz_name),
        sms_text=format_sms_for_prompt(recent_sms, tz_name=tz_name),
        location_text=format_location_for_prompt(latest_location, tz_name=tz_name),
    )

    recent_res = await db.execute(
        select(StreamMessage)
        .where(
            StreamMessage.user_id == user_id,
            StreamMessage.id != user_msg.id,
        )
        .order_by(StreamMessage.created_at.desc())
        .limit(18)
    )
    history_rows = list(reversed(recent_res.scalars().all()))

    llm_messages: list[dict[str, str]] = [{"role": "system", "content": system_prompt}]
    for row in history_rows:
        if row.role in ("user", "assistant") and row.content.strip():
            llm_messages.append({"role": row.role, "content": row.content})
    llm_messages.append({"role": "user", "content": user_msg.content})

    # 3. Stream tokens from LLM
    accumulated: list[str] = []
    try:
        async for token in router.stream_chat(provider, llm_messages, temperature=0.6):
            accumulated.append(token)
            yield _sse_event("delta", {"text": token})
    except Exception as exc:
        logger.exception("LLM streaming error")
        err_text = f"抱歉，调用大模型时出现错误：{exc}"
        accumulated.append(err_text)
        yield _sse_event("delta", {"text": err_text})

    full_raw = "".join(accumulated)
    cleaned_text, actions = _extract_client_actions(full_raw)

    metadata = {
        "client_actions": actions,
        "memory_ids": [m.id for m in relevant_memories],
    }

    assistant_msg = StreamMessage(
        user_id=user_id,
        role="assistant",
        content=cleaned_text or full_raw,
        metadata_json=json.dumps(metadata, ensure_ascii=False),
    )
    db.add(assistant_msg)
    await db.commit()
    await db.refresh(assistant_msg)

    # 4. Extract new long-term memories from this turn
    extracted = await extract_memories_from_turn(
        db=db,
        user_id=user_id,
        user_text=user_msg.content,
        assistant_text=assistant_msg.content,
        source_message_id=user_msg.id,
        provider=provider,
        router=router,
    )
    if extracted:
        yield _sse_event(
            "memories_extracted",
            {"memories": [m.model_dump(mode="json") for m in extracted]},
        )

    yield _sse_event("done", message_to_out(assistant_msg).model_dump(mode="json"))
