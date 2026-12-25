from __future__ import annotations

import base64
import json
import logging
import re
import uuid
from collections.abc import AsyncGenerator
from datetime import datetime, timezone
from typing import Any
from zoneinfo import ZoneInfo

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import StreamMessage
from app.llm.prompts import build_stream_system_prompt
from app.llm.router import LLMRouter, format_llm_error, llm_router
from app.schemas import StreamAttachmentIn, StreamMessageOut
from app.services.briefing_service import get_today_briefings_context_text
from app.services.calendar_service import format_schedule_for_prompt, list_upcoming_events
from app.services.email_service import format_emails_for_prompt, list_recent_emails
from app.services.memory_service import (
    extract_memories_from_turn,
    format_memories_for_prompt,
    get_profile_memory,
    search_memories,
)
from app.services.settings_service import get_preferences, resolve_provider_spec
from app.services.location_service import format_location_for_prompt, get_latest_location
from app.services.mcdonalds_service import fetch_mcdonalds_context_for_chat
from app.services.baidu_netdisk_service import fetch_baidu_netdisk_context_for_chat
from app.services.music_service import fetch_music_context_for_chat
from app.services.icost_service import fetch_icost_context_for_chat
from app.services.tencent_docs_service import fetch_tencent_docs_context_for_chat
from app.services.tencent_map_service import fetch_tencent_map_context_for_chat
from app.services.weather_service import fetch_weather_context_for_chat
from app.services.wecom_service import fetch_wecom_context_for_chat
from app.services.skill_router_service import (
    format_skills_for_prompt,
    resolve_skills_for_turn,
    run_skill_tools_if_needed,
)
from app.tools.artifact_service import attach_artifacts_to_message
from app.services.apple_health_service import (
    format_apple_health_for_prompt,
    get_apple_health_state,
    is_health_detailed_query,
)
from app.services.photos_service import (
    format_photos_for_prompt,
    get_photos_state,
)
from app.services.stream_events import stream_event_bus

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


async def delete_stream_message(
    db: AsyncSession,
    user_id: str,
    message_id: str,
    origin_client_id: str | None = None,
) -> bool:
    res = await db.execute(
        select(StreamMessage).where(
            StreamMessage.id == message_id,
            StreamMessage.user_id == user_id,
        )
    )
    msg = res.scalar_one_or_none()
    if msg is None:
        return False
    await db.delete(msg)
    await db.commit()
    stream_event_bus.publish(
        user_id,
        "message_deleted",
        {"id": message_id},
        exclude_client_id=origin_client_id,
    )
    return True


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


_TEXT_MIME_EXACT = {
    "application/json",
    "application/xml",
    "application/javascript",
    "application/x-yaml",
    "application/yaml",
    "application/toml",
    "application/sql",
    "application/x-sh",
    "application/csv",
}


def _decode_text_attachment(att: StreamAttachmentIn) -> str | None:
    if att.text_content is not None and att.text_content.strip():
        return att.text_content[:24000]
    mime = att.mime_type.lower()
    is_text_like = mime.startswith("text/") or mime in _TEXT_MIME_EXACT or mime.endswith("+json") or mime.endswith("+xml")
    if not is_text_like or not att.data_base64:
        return None
    try:
        raw = base64.b64decode(att.data_base64, validate=False)
        return raw.decode("utf-8", errors="replace")[:24000]
    except Exception:
        return None


def _build_user_llm_content(
    text: str,
    attachments: list[StreamAttachmentIn],
    reply_to_msg: StreamMessage | None = None,
) -> str | list[dict[str, Any]]:
    quoted_prefix = ""
    if reply_to_msg is not None and reply_to_msg.content.strip():
        sender_label = "用户之前发送" if reply_to_msg.role == "user" else "Nomi 之前回复"
        quoted_body = reply_to_msg.content.strip()[:1500]
        quoted_prefix = f"[引用回复 · {sender_label}]\n{quoted_body}\n[/引用回复]"

    if not attachments:
        if quoted_prefix and text:
            return f"{quoted_prefix}\n\n{text}"
        return quoted_prefix or text

    text_sections: list[str] = []
    if quoted_prefix:
        text_sections.append(quoted_prefix)
    if text:
        text_sections.append(text)

    media_parts: list[dict[str, Any]] = []
    for att in attachments:
        mime = (att.mime_type or "application/octet-stream").lower()
        is_image = att.kind == "image" or mime.startswith("image/")
        if is_image and att.data_base64:
            media_parts.append(
                {
                    "type": "image",
                    "mime_type": mime if mime.startswith("image/") else "image/jpeg",
                    "data_base64": att.data_base64,
                    "filename": att.filename,
                }
            )
            continue

        decoded_text = _decode_text_attachment(att)
        if decoded_text is not None:
            text_sections.append(f"[附件文件：{att.filename}]\n```\n{decoded_text}\n```")
        elif mime == "application/pdf" and att.data_base64:
            media_parts.append(
                {
                    "type": "document",
                    "mime_type": mime,
                    "data_base64": att.data_base64,
                    "filename": att.filename,
                }
            )
            text_sections.append(f"[附件 PDF：{att.filename}（{att.size_bytes} 字节）]")
        else:
            text_sections.append(
                f"[附件文件：{att.filename}（类型：{att.mime_type}，大小：{att.size_bytes} 字节）]"
            )

    combined_text = "\n\n".join(part for part in text_sections if part.strip())
    if not combined_text:
        combined_text = "请查看我发送的附件。"

    if not media_parts:
        return combined_text

    return [{"type": "text", "text": combined_text}, *media_parts]


async def stream_user_turn(
    db: AsyncSession,
    user_id: str,
    content: str,
    attachments: list[StreamAttachmentIn] | None = None,
    provider_id: str | None = None,
    client_timezone: str | None = None,
    explicit_skill_slugs: list[str] | None = None,
    reply_to_message_id: str | None = None,
    origin_client_id: str | None = None,
    router: LLMRouter = llm_router,
) -> AsyncGenerator[str, None]:
    turn_id = str(uuid.uuid4())
    try:
        async for chunk in _stream_user_turn_body(
            db=db,
            user_id=user_id,
            content=content,
            attachments=attachments,
            provider_id=provider_id,
            client_timezone=client_timezone,
            explicit_skill_slugs=explicit_skill_slugs,
            reply_to_message_id=reply_to_message_id,
            origin_client_id=origin_client_id,
            turn_id=turn_id,
            router=router,
        ):
            yield chunk
    finally:
        stream_event_bus.finish_turn(user_id, turn_id)


async def _stream_user_turn_body(
    db: AsyncSession,
    user_id: str,
    content: str,
    attachments: list[StreamAttachmentIn] | None = None,
    provider_id: str | None = None,
    client_timezone: str | None = None,
    explicit_skill_slugs: list[str] | None = None,
    reply_to_message_id: str | None = None,
    origin_client_id: str | None = None,
    turn_id: str = "",
    router: LLMRouter = llm_router,
) -> AsyncGenerator[str, None]:
    attachment_list = list(attachments or [])
    trimmed_content = content.strip()
    attachment_summaries = [
        {
            "id": str(uuid.uuid4()),
            "kind": att.kind,
            "filename": att.filename,
            "mime_type": att.mime_type,
            "size_bytes": att.size_bytes,
        }
        for att in attachment_list
    ]
    user_metadata: dict[str, Any] = {}
    if attachment_summaries:
        user_metadata["attachments"] = attachment_summaries

    reply_to_msg: StreamMessage | None = None
    if reply_to_message_id:
        ref_res = await db.execute(
            select(StreamMessage).where(
                StreamMessage.id == reply_to_message_id,
                StreamMessage.user_id == user_id,
            )
        )
        reply_to_msg = ref_res.scalar_one_or_none()
        if reply_to_msg is not None:
            user_metadata["reply_to"] = {
                "id": reply_to_msg.id,
                "role": reply_to_msg.role,
                "content": reply_to_msg.content[:400],
            }

    # 1. Persist user message
    user_msg = StreamMessage(
        user_id=user_id,
        role="user",
        content=trimmed_content,
        metadata_json=json.dumps(user_metadata, ensure_ascii=False),
    )
    db.add(user_msg)
    await db.commit()
    await db.refresh(user_msg)

    user_msg_payload = message_to_out(user_msg).model_dump(mode="json")
    yield _sse_event("user_message", user_msg_payload)

    turn_started_at = datetime.now(timezone.utc)
    stream_event_bus.publish(
        user_id,
        "user_message",
        user_msg_payload,
        exclude_client_id=origin_client_id,
    )
    stream_event_bus.start_turn(
        user_id,
        turn_id=turn_id,
        origin_client_id=origin_client_id,
        created_at=turn_started_at,
    )
    stream_event_bus.publish(
        user_id,
        "assistant_start",
        {"turn_id": turn_id, "created_at": turn_started_at.isoformat()},
        exclude_client_id=origin_client_id,
    )

    # 2. Assemble context (preferences, memories, schedule, today's briefing, recent stream)
    prefs = await get_preferences(db, user_id)
    tz_name = client_timezone or prefs.timezone
    try:
        now_local = datetime.now(ZoneInfo(tz_name))
    except Exception:
        now_local = datetime.now(timezone.utc)

    provider = await resolve_provider_spec(db, user_id, provider_id=provider_id)
    query_for_memory = trimmed_content or " ".join(att.filename for att in attachment_list)
    profile_memory = await get_profile_memory(db, user_id=user_id)
    raw_relevant_memories = await search_memories(
        db, user_id=user_id, query=query_for_memory, limit=8, provider=provider, router=router
    )
    relevant_memories = [
        m for m in raw_relevant_memories if m.doc_slug != "profile"
    ][:6]
    profile_text = ""
    if profile_memory is not None and profile_memory.content.strip():
        profile_text = profile_memory.content.strip()[:2800]
    upcoming_events = await list_upcoming_events(db, user_id, days_ahead=7)
    recent_emails = await list_recent_emails(db, user_id, limit=12)
    today_briefing_text = await get_today_briefings_context_text(db, user_id)
    latest_location = await get_latest_location(db, user_id)
    apple_health_state = await get_apple_health_state(db, user_id)
    photos_state = await get_photos_state(db, user_id)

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

    recent_pairs = [
        (row.role, row.content)
        for row in history_rows
        if row.role in ("user", "assistant") and row.content.strip()
    ]
    last_turn_used_weather = False
    last_turn_used_tencent_docs = False
    last_turn_used_tencent_map = False
    last_turn_used_wecom = False
    last_turn_used_mcdonalds = False
    last_turn_used_baidu_netdisk = False
    last_turn_used_music = False
    last_turn_used_icost = False
    last_turn_used_skills: list[str] = []
    for row in reversed(history_rows):
        if row.role == "assistant":
            try:
                prev_meta = json.loads(row.metadata_json)
                if isinstance(prev_meta, dict):
                    if prev_meta.get("weather_queried"):
                        last_turn_used_weather = True
                    if prev_meta.get("tencent_docs_used"):
                        last_turn_used_tencent_docs = True
                    if prev_meta.get("tencent_map_used"):
                        last_turn_used_tencent_map = True
                    if prev_meta.get("wecom_used"):
                        last_turn_used_wecom = True
                    if prev_meta.get("mcdonalds_used"):
                        last_turn_used_mcdonalds = True
                    if prev_meta.get("baidu_netdisk_used"):
                        last_turn_used_baidu_netdisk = True
                    if prev_meta.get("music_used"):
                        last_turn_used_music = True
                    if prev_meta.get("icost_used"):
                        last_turn_used_icost = True
                    raw_used_skills = prev_meta.get("used_skills")
                    if isinstance(raw_used_skills, list):
                        for item in raw_used_skills:
                            if isinstance(item, dict) and item.get("slug"):
                                last_turn_used_skills.append(str(item["slug"]))
            except Exception:
                pass
            break

    weather_text, weather_queried = await fetch_weather_context_for_chat(
        db=db,
        user_id=user_id,
        user_text=trimmed_content,
        now_local=now_local,
        latest_location=latest_location,
        recent_messages=recent_pairs,
        last_turn_used_weather=last_turn_used_weather,
        provider=provider,
        router=router,
    )

    tencent_docs_text, tencent_docs_used = await fetch_tencent_docs_context_for_chat(
        db=db,
        user_id=user_id,
        user_text=trimmed_content,
        now_local=now_local,
        recent_messages=recent_pairs,
        last_turn_used_docs=last_turn_used_tencent_docs,
        provider=provider,
        router=router,
    )

    tencent_map_text, tencent_map_used = await fetch_tencent_map_context_for_chat(
        db=db,
        user_id=user_id,
        user_text=trimmed_content,
        now_local=now_local,
        latest_location=latest_location,
        recent_messages=recent_pairs,
        last_turn_used_map=last_turn_used_tencent_map,
        allow_weather_fallback=not bool(weather_text),
        provider=provider,
        router=router,
    )

    wecom_text, wecom_used = await fetch_wecom_context_for_chat(
        db=db,
        user_id=user_id,
        user_text=trimmed_content,
        now_local=now_local,
        recent_messages=recent_pairs,
        last_turn_used_wecom=last_turn_used_wecom,
        provider=provider,
        router=router,
    )

    mcdonalds_text, mcdonalds_used = await fetch_mcdonalds_context_for_chat(
        db=db,
        user_id=user_id,
        user_text=trimmed_content,
        now_local=now_local,
        latest_location=latest_location,
        recent_messages=recent_pairs,
        last_turn_used_mcdonalds=last_turn_used_mcdonalds,
        provider=provider,
        router=router,
    )

    baidu_netdisk_text, baidu_netdisk_used = await fetch_baidu_netdisk_context_for_chat(
        db=db,
        user_id=user_id,
        user_text=trimmed_content,
        now_local=now_local,
        recent_messages=recent_pairs,
        last_turn_used_netdisk=last_turn_used_baidu_netdisk,
        provider=provider,
        router=router,
    )

    music_text, music_used, music_track_cards = await fetch_music_context_for_chat(
        db=db,
        user_id=user_id,
        user_text=trimmed_content,
        now_local=now_local,
        recent_messages=recent_pairs,
        last_turn_used_music=last_turn_used_music,
        provider=provider,
        router=router,
    )
    music_track_dicts = [card.model_dump(mode="json") for card in music_track_cards]
    if music_track_dicts:
        yield _sse_event("music_tracks", {"tracks": music_track_dicts})
        stream_event_bus.set_turn_music_tracks(user_id, turn_id, music_track_dicts)
        stream_event_bus.publish(
            user_id,
            "music_tracks",
            {"turn_id": turn_id, "tracks": music_track_dicts},
            exclude_client_id=origin_client_id,
        )

    icost_text, icost_used = await fetch_icost_context_for_chat(
        db=db,
        user_id=user_id,
        user_text=trimmed_content,
        now_local=now_local,
        tz_name=tz_name,
        recent_messages=recent_pairs,
        last_turn_used_icost=last_turn_used_icost,
    )

    # Skills Layer 1-3: Route skills (explicit /slug or auto), notify client, run whitelisted builtin tools
    activated_skills = await resolve_skills_for_turn(
        db=db,
        user_id=user_id,
        user_text=trimmed_content,
        attachments=attachment_list,
        explicit_skill_slugs=explicit_skill_slugs,
        recent_messages=recent_pairs,
        last_turn_used_skills=last_turn_used_skills,
        provider=provider,
        router=router,
    )
    used_skill_summaries = [a.to_summary().model_dump(mode="json") for a in activated_skills]
    if used_skill_summaries:
        yield _sse_event("skill_activated", {"skills": used_skill_summaries})
        stream_event_bus.set_turn_skills(user_id, turn_id, used_skill_summaries)
        stream_event_bus.publish(
            user_id,
            "skill_activated",
            {"turn_id": turn_id, "skills": used_skill_summaries},
            exclude_client_id=origin_client_id,
        )

    skill_tool_outcome = await run_skill_tools_if_needed(
        db=db,
        user_id=user_id,
        activated=activated_skills,
        user_text=trimmed_content,
        attachments=attachment_list,
        recent_messages=recent_pairs,
        provider=provider,
        router=router,
    )
    created_artifact_dicts = [
        art.model_dump(mode="json") for art in skill_tool_outcome.artifacts
    ]
    for art_dict in created_artifact_dicts:
        yield _sse_event("artifact_created", art_dict)
        stream_event_bus.add_turn_artifact(user_id, turn_id, art_dict)
        stream_event_bus.publish(
            user_id,
            "artifact_created",
            {"turn_id": turn_id, "artifact": art_dict},
            exclude_client_id=origin_client_id,
        )

    skills_prompt_text = format_skills_for_prompt(activated_skills)

    health_detailed = is_health_detailed_query(trimmed_content) or any(
        is_health_detailed_query(content) for _, content in recent_pairs[-2:]
    )
    health_text = format_apple_health_for_prompt(
        apple_health_state, tz_name=tz_name, detailed=health_detailed
    )
    photos_text = format_photos_for_prompt(photos_state, tz_name=tz_name)

    system_prompt = build_stream_system_prompt(
        user_name=prefs.user_name,
        now_local=now_local,
        memories_text=format_memories_for_prompt(relevant_memories),
        schedule_text=format_schedule_for_prompt(upcoming_events, tz_name=tz_name),
        briefing_text=today_briefing_text,
        emails_text=format_emails_for_prompt(recent_emails, tz_name=tz_name),
        location_text=format_location_for_prompt(latest_location, tz_name=tz_name),
        weather_text=weather_text,
        health_text=health_text,
        photos_text=photos_text,
        tencent_docs_text=tencent_docs_text,
        tencent_map_text=tencent_map_text,
        wecom_text=wecom_text,
        mcdonalds_text=mcdonalds_text,
        baidu_netdisk_text=baidu_netdisk_text,
        music_text=music_text,
        icost_text=icost_text,
        profile_text=profile_text,
        skills_text=skills_prompt_text,
        skill_tools_text=skill_tool_outcome.context_text,
    )

    llm_messages: list[dict[str, Any]] = [{"role": "system", "content": system_prompt}]
    for row in history_rows:
        if row.role in ("user", "assistant") and row.content.strip():
            llm_messages.append({"role": row.role, "content": row.content})
    llm_messages.append(
        {
            "role": "user",
            "content": _build_user_llm_content(
                user_msg.content, attachment_list, reply_to_msg=reply_to_msg
            ),
        }
    )

    # 3. Stream tokens from LLM
    accumulated: list[str] = []
    try:
        async for token in router.stream_chat(provider, llm_messages, temperature=0.6):
            accumulated.append(token)
            yield _sse_event("delta", {"text": token})
            stream_event_bus.append_turn_delta(user_id, turn_id, token)
            stream_event_bus.publish(
                user_id,
                "delta",
                {"turn_id": turn_id, "text": token},
                exclude_client_id=origin_client_id,
            )
    except Exception as exc:
        logger.exception("LLM streaming error")
        err_text = f"抱歉，调用大模型时出现错误：{format_llm_error(exc)}"
        accumulated.append(err_text)
        yield _sse_event("delta", {"text": err_text})
        stream_event_bus.append_turn_delta(user_id, turn_id, err_text)
        stream_event_bus.publish(
            user_id,
            "delta",
            {"turn_id": turn_id, "text": err_text},
            exclude_client_id=origin_client_id,
        )

    full_raw = "".join(accumulated)
    cleaned_text, actions = _extract_client_actions(full_raw)

    metadata: dict[str, Any] = {
        "client_actions": actions,
        "memory_ids": [m.id for m in relevant_memories],
    }
    if weather_queried:
        metadata["weather_queried"] = weather_queried
    if tencent_docs_used:
        metadata["tencent_docs_used"] = tencent_docs_used
    if tencent_map_used:
        metadata["tencent_map_used"] = tencent_map_used
    if wecom_used:
        metadata["wecom_used"] = wecom_used
    if mcdonalds_used:
        metadata["mcdonalds_used"] = mcdonalds_used
    if baidu_netdisk_used:
        metadata["baidu_netdisk_used"] = baidu_netdisk_used
    if music_used:
        metadata["music_used"] = music_used
    if music_track_dicts:
        metadata["music_tracks"] = music_track_dicts
    if icost_used:
        metadata["icost_used"] = icost_used
    if used_skill_summaries:
        metadata["used_skills"] = used_skill_summaries
    if created_artifact_dicts:
        metadata["artifacts"] = created_artifact_dicts

    assistant_msg = StreamMessage(
        user_id=user_id,
        role="assistant",
        content=cleaned_text or full_raw,
        metadata_json=json.dumps(metadata, ensure_ascii=False),
    )
    db.add(assistant_msg)
    await db.commit()
    await db.refresh(assistant_msg)

    if skill_tool_outcome.artifacts:
        await attach_artifacts_to_message(
            db,
            user_id=user_id,
            artifact_ids=[a.id for a in skill_tool_outcome.artifacts],
            message_id=assistant_msg.id,
        )

    # 4. Extract new long-term memories from this turn
    extracted = await extract_memories_from_turn(
        db=db,
        user_id=user_id,
        user_text=user_msg.content or query_for_memory,
        assistant_text=assistant_msg.content,
        source_message_id=user_msg.id,
        provider=provider,
        router=router,
    )
    if extracted:
        extracted_payload = {"memories": [m.model_dump(mode="json") for m in extracted]}
        yield _sse_event("memories_extracted", extracted_payload)
        stream_event_bus.publish(
            user_id,
            "memories_extracted",
            extracted_payload,
            exclude_client_id=origin_client_id,
        )

    assistant_payload = message_to_out(assistant_msg).model_dump(mode="json")
    stream_event_bus.publish(
        user_id,
        "done",
        {"turn_id": turn_id, "message": assistant_payload},
        exclude_client_id=origin_client_id,
    )
    stream_event_bus.finish_turn(user_id, turn_id)
    yield _sse_event("done", assistant_payload)
