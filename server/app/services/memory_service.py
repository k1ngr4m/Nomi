from __future__ import annotations

import json
import logging
import math
import re
from datetime import datetime, timezone
from sqlalchemy import select, text
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import MemoryItem
from app.llm.prompts import MEMORY_EXTRACTION_PROMPT
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import MemoryCreateRequest, MemoryItemOut, MemoryUpdateRequest

logger = logging.getLogger(__name__)
VALID_CATEGORIES = {"preference", "fact", "person", "project"}


def _cosine_similarity(a: list[float], b: list[float]) -> float:
    if not a or not b or len(a) != len(b):
        return 0.0
    dot = sum(x * y for x, y in zip(a, b))
    norm_a = math.sqrt(sum(x * x for x in a))
    norm_b = math.sqrt(sum(y * y for y in b))
    if norm_a == 0 or norm_b == 0:
        return 0.0
    return dot / (norm_a * norm_b)


def memory_to_out(item: MemoryItem) -> MemoryItemOut:
    return MemoryItemOut(
        id=item.id,
        category=item.category if item.category in VALID_CATEGORIES else "fact",  # type: ignore[arg-type]
        content=item.content,
        importance=item.importance,
        source_message_id=item.source_message_id,
        created_at=item.created_at,
        updated_at=item.updated_at,
    )


async def _sync_fts_insert(db: AsyncSession, item: MemoryItem) -> None:
    if db.bind and db.bind.dialect.name != "sqlite":
        return
    await db.execute(
        text("DELETE FROM memory_items_fts WHERE memory_id = :mid"),
        {"mid": item.id},
    )
    if item.is_active:
        await db.execute(
            text(
                "INSERT INTO memory_items_fts (memory_id, category, content) "
                "VALUES (:mid, :cat, :content)"
            ),
            {"mid": item.id, "cat": item.category, "content": item.content},
        )


async def create_memory(
    db: AsyncSession,
    user_id: str,
    payload: MemoryCreateRequest,
    source_message_id: str | None = None,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> MemoryItemOut:
    # Avoid exact duplicates within the same user
    existing_res = await db.execute(
        select(MemoryItem).where(
            MemoryItem.user_id == user_id,
            MemoryItem.is_active.is_(True),
            MemoryItem.content == payload.content.strip(),
        )
    )
    existing = existing_res.scalar_one_or_none()
    if existing is not None:
        existing.importance = max(existing.importance, payload.importance)
        existing.updated_at = datetime.now(timezone.utc)
        await db.commit()
        await db.refresh(existing)
        return memory_to_out(existing)

    embedding = await router.embed_text(provider, payload.content)
    item = MemoryItem(
        user_id=user_id,
        category=payload.category,
        content=payload.content.strip(),
        importance=payload.importance,
        embedding_json=json.dumps(embedding) if embedding else None,
        source_message_id=source_message_id,
        is_active=True,
    )
    db.add(item)
    await db.flush()
    await _sync_fts_insert(db, item)
    await db.commit()
    await db.refresh(item)
    return memory_to_out(item)


async def list_memories(
    db: AsyncSession,
    user_id: str,
    category: str | None = None,
    query: str | None = None,
    limit: int = 50,
) -> list[MemoryItemOut]:
    if query and query.strip():
        return await search_memories(db, user_id=user_id, query=query.strip(), limit=limit)

    stmt = select(MemoryItem).where(
        MemoryItem.user_id == user_id,
        MemoryItem.is_active.is_(True),
    )
    if category and category in VALID_CATEGORIES:
        stmt = stmt.where(MemoryItem.category == category)
    stmt = stmt.order_by(MemoryItem.importance.desc(), MemoryItem.updated_at.desc()).limit(limit)
    res = await db.execute(stmt)
    return [memory_to_out(m) for m in res.scalars().all()]


async def update_memory(
    db: AsyncSession, user_id: str, memory_id: str, patch: MemoryUpdateRequest
) -> MemoryItemOut | None:
    res = await db.execute(
        select(MemoryItem).where(
            MemoryItem.id == memory_id,
            MemoryItem.user_id == user_id,
            MemoryItem.is_active.is_(True),
        )
    )
    item = res.scalar_one_or_none()
    if item is None:
        return None
    if patch.category is not None:
        item.category = patch.category
    if patch.content is not None:
        item.content = patch.content.strip()
    if patch.importance is not None:
        item.importance = patch.importance
    item.updated_at = datetime.now(timezone.utc)
    await _sync_fts_insert(db, item)
    await db.commit()
    await db.refresh(item)
    return memory_to_out(item)


async def delete_memory(db: AsyncSession, user_id: str, memory_id: str) -> bool:
    res = await db.execute(
        select(MemoryItem).where(
            MemoryItem.id == memory_id,
            MemoryItem.user_id == user_id,
        )
    )
    item = res.scalar_one_or_none()
    if item is None:
        return False
    item.is_active = False
    await _sync_fts_insert(db, item)
    await db.commit()
    return True


async def search_memories(
    db: AsyncSession,
    user_id: str,
    query: str,
    limit: int = 8,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> list[MemoryItemOut]:
    res = await db.execute(
        select(MemoryItem).where(
            MemoryItem.user_id == user_id,
            MemoryItem.is_active.is_(True),
        )
    )
    all_items = list(res.scalars().all())
    if not all_items:
        return []

    fts_ids: set[str] = set()
    clean_tokens = re.findall(r"[\w\u4e00-\u9fff]+", query)
    if clean_tokens and db.bind and db.bind.dialect.name == "sqlite":
        fts_expr = " OR ".join(f'"{t}"' for t in clean_tokens[:8])
        try:
            fts_res = await db.execute(
                text(
                    "SELECT memory_id FROM memory_items_fts "
                    "WHERE memory_items_fts MATCH :expr LIMIT 30"
                ),
                {"expr": fts_expr},
            )
            fts_ids = {row[0] for row in fts_res.fetchall()}
        except Exception as exc:
            logger.debug("FTS5 query fallback: %s", exc)

    query_embedding = await router.embed_text(provider, query) if provider else None
    q_lower = query.lower()

    scored: list[tuple[float, MemoryItem]] = []
    for item in all_items:
        score = item.importance * 0.15
        if item.id in fts_ids:
            score += 1.5
        if any(tok.lower() in item.content.lower() for tok in clean_tokens):
            score += 1.0
        elif q_lower in item.content.lower():
            score += 1.0

        if query_embedding and item.embedding_json:
            try:
                emb = json.loads(item.embedding_json)
                score += _cosine_similarity(query_embedding, emb) * 2.0
            except Exception:
                pass
        scored.append((score, item))

    scored.sort(key=lambda pair: (pair[0], pair[1].updated_at), reverse=True)
    return [memory_to_out(item) for _, item in scored[:limit]]


def format_memories_for_prompt(memories: list[MemoryItemOut]) -> str:
    if not memories:
        return ""
    labels = {
        "preference": "偏好",
        "fact": "事实",
        "person": "人物",
        "project": "项目",
    }
    return "\n".join(
        f"- [{labels.get(m.category, m.category)} | 重要度{m.importance}] {m.content}"
        for m in memories
    )


async def extract_memories_from_turn(
    db: AsyncSession,
    user_id: str,
    user_text: str,
    assistant_text: str,
    source_message_id: str,
    provider: ProviderSpec | None,
    router: LLMRouter = llm_router,
) -> list[MemoryItemOut]:
    if provider is None or not provider.api_key.strip():
        return []

    messages = [
        {"role": "system", "content": MEMORY_EXTRACTION_PROMPT},
        {
            "role": "user",
            "content": f"用户：{user_text}\n助理：{assistant_text}",
        },
    ]
    try:
        raw = await router.complete_chat(provider, messages, temperature=0.1)
        match = re.search(r"\[[\s\S]*\]", raw)
        if not match:
            return []
        parsed = json.loads(match.group(0))
        if not isinstance(parsed, list):
            return []
    except Exception as exc:
        logger.warning("Memory extraction skipped due to error: %s", exc)
        return []

    created: list[MemoryItemOut] = []
    for entry in parsed[:5]:
        if not isinstance(entry, dict):
            continue
        cat = str(entry.get("category", "fact"))
        if cat not in VALID_CATEGORIES:
            cat = "fact"
        content = str(entry.get("content", "")).strip()
        if not content:
            continue
        importance = int(entry.get("importance", 3))
        importance = max(1, min(5, importance))
        mem = await create_memory(
            db,
            user_id=user_id,
            payload=MemoryCreateRequest(category=cat, content=content, importance=importance),  # type: ignore[arg-type]
            source_message_id=source_message_id,
            provider=provider,
            router=router,
        )
        created.append(mem)
    return created
