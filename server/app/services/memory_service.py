from __future__ import annotations

import json
import logging
import math
import re
from datetime import datetime, timezone
from sqlalchemy import func, select, text
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import MemoryFolder, MemoryItem
from app.llm.prompts import build_memory_extraction_prompt
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import (
    MemoryCreateRequest,
    MemoryFolderCreateRequest,
    MemoryFolderOut,
    MemoryFolderUpdateRequest,
    MemoryItemOut,
    MemoryUpdateRequest,
)

logger = logging.getLogger(__name__)

VALID_CATEGORIES = {
    "work",
    "life",
    "preference",
    "interest",
    "health",
    "person",
    "project",
    "fact",
}

CATEGORY_LABELS = {
    "work": "工作",
    "life": "生活",
    "preference": "偏好",
    "interest": "兴趣",
    "health": "健康",
    "person": "人物",
    "project": "项目",
    "fact": "事实",
}


def _cosine_similarity(a: list[float], b: list[float]) -> float:
    if not a or not b or len(a) != len(b):
        return 0.0
    dot = sum(x * y for x, y in zip(a, b))
    norm_a = math.sqrt(sum(x * x for x in a))
    norm_b = math.sqrt(sum(y * y for y in b))
    if norm_a == 0 or norm_b == 0:
        return 0.0
    return dot / (norm_a * norm_b)


def derive_memory_title(title: str | None, content: str) -> str:
    cleaned_title = (title or "").strip()
    if cleaned_title:
        return cleaned_title[:160]
    for raw_line in content.splitlines():
        line = re.sub(r"^[#>*\-\s\d.]+", "", raw_line).strip()
        if not line:
            continue
        # Cut at first sentence-ending punctuation if short enough
        for sep in ("。", "！", "？", "\n"):
            idx = line.find(sep)
            if 4 <= idx <= 28:
                return line[:idx]
        if len(line) <= 28:
            return line
        return line[:28].rstrip() + "…"
    return "未命名记忆"


def memory_to_out(
    item: MemoryItem, folder_names: dict[str, str] | None = None
) -> MemoryItemOut:
    cat = item.category if item.category in VALID_CATEGORIES else "fact"
    folder_id = item.folder_id
    folder_name = folder_names.get(folder_id) if (folder_id and folder_names) else None
    kind = item.memory_kind if item.memory_kind in ("profile", "source_doc", "note") else "note"
    try:
        parsed_tags = json.loads(item.source_tags_json or "[]")
        source_tags = [str(t) for t in parsed_tags if t] if isinstance(parsed_tags, list) else []
    except Exception:
        source_tags = []
    return MemoryItemOut(
        id=item.id,
        category=cat,  # type: ignore[arg-type]
        folder_id=folder_id,
        folder_name=folder_name,
        title=derive_memory_title(item.title, item.content),
        content=item.content,
        importance=item.importance,
        source_message_id=item.source_message_id,
        memory_kind=kind,  # type: ignore[arg-type]
        doc_slug=item.doc_slug,
        source_tags=source_tags,
        last_synthesized_at=item.last_synthesized_at,
        created_at=item.created_at,
        updated_at=item.updated_at,
    )


async def _load_folder_name_map(db: AsyncSession, user_id: str) -> dict[str, str]:
    res = await db.execute(
        select(MemoryFolder.id, MemoryFolder.name).where(MemoryFolder.user_id == user_id)
    )
    return {row[0]: row[1] for row in res.fetchall()}


async def _sync_fts_insert(db: AsyncSession, item: MemoryItem) -> None:
    if db.bind and db.bind.dialect.name != "sqlite":
        return
    await db.execute(
        text("DELETE FROM memory_items_fts WHERE memory_id = :mid"),
        {"mid": item.id},
    )
    if item.is_active:
        searchable_text = f"{item.title}\n{item.content}".strip() if item.title else item.content
        await db.execute(
            text(
                "INSERT INTO memory_items_fts (memory_id, category, content) "
                "VALUES (:mid, :cat, :content)"
            ),
            {"mid": item.id, "cat": item.category, "content": searchable_text},
        )


# ============================================================================
# Custom Memory Folders CRUD
# ============================================================================


async def list_memory_folders(
    db: AsyncSession, user_id: str
) -> list[MemoryFolderOut]:
    folders_res = await db.execute(
        select(MemoryFolder)
        .where(MemoryFolder.user_id == user_id)
        .order_by(MemoryFolder.created_at.asc())
    )
    folders = list(folders_res.scalars().all())
    if not folders:
        return []

    counts_res = await db.execute(
        select(MemoryItem.folder_id, func.count(MemoryItem.id))
        .where(
            MemoryItem.user_id == user_id,
            MemoryItem.is_active.is_(True),
            MemoryItem.folder_id.is_not(None),
        )
        .group_by(MemoryItem.folder_id)
    )
    count_map = {row[0]: int(row[1]) for row in counts_res.fetchall() if row[0]}

    return [
        MemoryFolderOut(
            id=f.id,
            name=f.name,
            icon=f.icon or "folder",
            item_count=count_map.get(f.id, 0),
            created_at=f.created_at,
            updated_at=f.updated_at,
        )
        for f in folders
    ]


async def create_memory_folder(
    db: AsyncSession, user_id: str, payload: MemoryFolderCreateRequest
) -> MemoryFolderOut:
    name = payload.name.strip()
    if not name:
        raise ValueError("文件夹名称不能为空")

    dup_res = await db.execute(
        select(MemoryFolder).where(
            MemoryFolder.user_id == user_id,
            func.lower(MemoryFolder.name) == name.lower(),
        )
    )
    if dup_res.scalar_one_or_none() is not None:
        raise FileExistsError(f"已存在名为「{name}」的文件夹")

    folder = MemoryFolder(
        user_id=user_id,
        name=name,
        icon=(payload.icon or "folder").strip()[:40] or "folder",
    )
    db.add(folder)
    await db.commit()
    await db.refresh(folder)
    return MemoryFolderOut(
        id=folder.id,
        name=folder.name,
        icon=folder.icon,
        item_count=0,
        created_at=folder.created_at,
        updated_at=folder.updated_at,
    )


async def update_memory_folder(
    db: AsyncSession,
    user_id: str,
    folder_id: str,
    patch: MemoryFolderUpdateRequest,
) -> MemoryFolderOut | None:
    res = await db.execute(
        select(MemoryFolder).where(
            MemoryFolder.id == folder_id,
            MemoryFolder.user_id == user_id,
        )
    )
    folder = res.scalar_one_or_none()
    if folder is None:
        return None

    if patch.name is not None:
        new_name = patch.name.strip()
        if not new_name:
            raise ValueError("文件夹名称不能为空")
        dup_res = await db.execute(
            select(MemoryFolder).where(
                MemoryFolder.user_id == user_id,
                MemoryFolder.id != folder_id,
                func.lower(MemoryFolder.name) == new_name.lower(),
            )
        )
        if dup_res.scalar_one_or_none() is not None:
            raise FileExistsError(f"已存在名为「{new_name}」的文件夹")
        folder.name = new_name

    if patch.icon is not None:
        cleaned_icon = patch.icon.strip()[:40]
        if cleaned_icon:
            folder.icon = cleaned_icon

    folder.updated_at = datetime.now(timezone.utc)
    await db.commit()
    await db.refresh(folder)

    cnt_res = await db.execute(
        select(func.count(MemoryItem.id)).where(
            MemoryItem.user_id == user_id,
            MemoryItem.folder_id == folder.id,
            MemoryItem.is_active.is_(True),
        )
    )
    item_count = int(cnt_res.scalar() or 0)
    return MemoryFolderOut(
        id=folder.id,
        name=folder.name,
        icon=folder.icon,
        item_count=item_count,
        created_at=folder.created_at,
        updated_at=folder.updated_at,
    )


async def delete_memory_folder(
    db: AsyncSession, user_id: str, folder_id: str
) -> bool:
    """Delete a custom folder and safely move its memories back to the default 'fact' category."""
    res = await db.execute(
        select(MemoryFolder).where(
            MemoryFolder.id == folder_id,
            MemoryFolder.user_id == user_id,
        )
    )
    folder = res.scalar_one_or_none()
    if folder is None:
        return False

    mem_res = await db.execute(
        select(MemoryItem).where(
            MemoryItem.user_id == user_id,
            MemoryItem.folder_id == folder_id,
        )
    )
    now = datetime.now(timezone.utc)
    for item in mem_res.scalars().all():
        item.folder_id = None
        if item.category not in VALID_CATEGORIES:
            item.category = "fact"
        item.updated_at = now

    await db.delete(folder)
    await db.commit()
    return True


# ============================================================================
# Memory Items CRUD & Search
# ============================================================================


async def _validate_folder_id(
    db: AsyncSession, user_id: str, folder_id: str | None
) -> str | None:
    if not folder_id:
        return None
    res = await db.execute(
        select(MemoryFolder.id).where(
            MemoryFolder.id == folder_id,
            MemoryFolder.user_id == user_id,
        )
    )
    found = res.scalar_one_or_none()
    if found is None:
        raise ValueError("指定的文件夹不存在")
    return found


async def create_memory(
    db: AsyncSession,
    user_id: str,
    payload: MemoryCreateRequest,
    source_message_id: str | None = None,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> MemoryItemOut:
    cleaned_content = payload.content.strip()
    resolved_folder_id = await _validate_folder_id(db, user_id, payload.folder_id)
    cleaned_title = derive_memory_title(payload.title, cleaned_content)

    # Avoid exact duplicates within the same user
    existing_res = await db.execute(
        select(MemoryItem).where(
            MemoryItem.user_id == user_id,
            MemoryItem.is_active.is_(True),
            MemoryItem.content == cleaned_content,
        )
    )
    existing = existing_res.scalar_one_or_none()
    folder_names = await _load_folder_name_map(db, user_id)
    if existing is not None:
        existing.importance = max(existing.importance, payload.importance)
        if payload.title.strip():
            existing.title = payload.title.strip()[:160]
        if resolved_folder_id is not None:
            existing.folder_id = resolved_folder_id
        existing.updated_at = datetime.now(timezone.utc)
        await _sync_fts_insert(db, existing)
        await db.commit()
        await db.refresh(existing)
        return memory_to_out(existing, folder_names)

    embed_input = f"{cleaned_title}\n{cleaned_content}".strip()
    embedding = await router.embed_text(provider, embed_input)
    item = MemoryItem(
        user_id=user_id,
        category=payload.category if payload.category in VALID_CATEGORIES else "fact",
        folder_id=resolved_folder_id,
        title=cleaned_title,
        content=cleaned_content,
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
    return memory_to_out(item, folder_names)


async def list_memories(
    db: AsyncSession,
    user_id: str,
    category: str | None = None,
    folder_id: str | None = None,
    query: str | None = None,
    limit: int = 200,
) -> list[MemoryItemOut]:
    if query and query.strip():
        results = await search_memories(db, user_id=user_id, query=query.strip(), limit=limit)
        if folder_id:
            results = [m for m in results if m.folder_id == folder_id]
        elif category and category in VALID_CATEGORIES:
            results = [m for m in results if m.folder_id is None and m.category == category]
        return results

    stmt = select(MemoryItem).where(
        MemoryItem.user_id == user_id,
        MemoryItem.is_active.is_(True),
    )
    if folder_id:
        stmt = stmt.where(MemoryItem.folder_id == folder_id)
    elif category and category in VALID_CATEGORIES:
        stmt = stmt.where(MemoryItem.category == category)
    stmt = stmt.order_by(MemoryItem.updated_at.desc(), MemoryItem.importance.desc()).limit(limit)
    res = await db.execute(stmt)
    folder_names = await _load_folder_name_map(db, user_id)
    return [memory_to_out(m, folder_names) for m in res.scalars().all()]


async def update_memory(
    db: AsyncSession,
    user_id: str,
    memory_id: str,
    patch: MemoryUpdateRequest,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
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

    content_changed = False
    if patch.category is not None and patch.category in VALID_CATEGORIES:
        item.category = patch.category
    if patch.clear_folder:
        item.folder_id = None
    elif patch.folder_id is not None:
        item.folder_id = await _validate_folder_id(db, user_id, patch.folder_id)
    if patch.content is not None:
        item.content = patch.content.strip()
        content_changed = True
    if patch.title is not None:
        item.title = derive_memory_title(patch.title, item.content)
        content_changed = True
    elif content_changed and not item.title:
        item.title = derive_memory_title("", item.content)
    if patch.importance is not None:
        item.importance = patch.importance

    if content_changed and provider is not None:
        embedding = await router.embed_text(provider, f"{item.title}\n{item.content}".strip())
        if embedding:
            item.embedding_json = json.dumps(embedding)

    item.updated_at = datetime.now(timezone.utc)
    await _sync_fts_insert(db, item)
    await db.commit()
    await db.refresh(item)
    folder_names = await _load_folder_name_map(db, user_id)
    return memory_to_out(item, folder_names)


async def get_memory_by_slug(
    db: AsyncSession, user_id: str, doc_slug: str
) -> MemoryItem | None:
    res = await db.execute(
        select(MemoryItem)
        .where(
            MemoryItem.user_id == user_id,
            MemoryItem.doc_slug == doc_slug,
            MemoryItem.is_active.is_(True),
        )
        .order_by(MemoryItem.updated_at.desc())
        .limit(1)
    )
    return res.scalar_one_or_none()


async def get_profile_memory(
    db: AsyncSession, user_id: str
) -> MemoryItemOut | None:
    item = await get_memory_by_slug(db, user_id=user_id, doc_slug="profile")
    if item is None:
        return None
    folder_names = await _load_folder_name_map(db, user_id)
    return memory_to_out(item, folder_names)


async def upsert_system_memory(
    db: AsyncSession,
    user_id: str,
    source_key: str,
    category: str,
    title: str,
    content: str,
    importance: int = 4,
    force_recreate: bool = False,
    memory_kind: str = "note",
    doc_slug: str | None = None,
    source_tags: list[str] | None = None,
    data_fingerprint: str = "",
    last_synthesized_at: datetime | None = None,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> MemoryItemOut | None:
    """Idempotently create or update an auto-synthesized memory keyed by source_message_id or doc_slug.

    If the user previously deleted this auto memory (is_active=False) and force_recreate is False,
    respects the user's deletion and skips recreating it.
    """
    cleaned_content = content.strip()
    if not cleaned_content:
        return None
    cleaned_title = derive_memory_title(title, cleaned_content)
    resolved_cat = category if category in VALID_CATEGORIES else "fact"
    resolved_kind = memory_kind if memory_kind in ("profile", "source_doc", "note") else "note"
    tags_encoded = json.dumps(source_tags or [], ensure_ascii=False)
    now_utc = datetime.now(timezone.utc)
    synth_at = last_synthesized_at or (now_utc if resolved_kind in ("profile", "source_doc") else None)

    existing: MemoryItem | None = None
    if doc_slug:
        slug_res = await db.execute(
            select(MemoryItem)
            .where(
                MemoryItem.user_id == user_id,
                MemoryItem.doc_slug == doc_slug,
            )
            .order_by(MemoryItem.updated_at.desc())
            .limit(1)
        )
        existing = slug_res.scalar_one_or_none()
    if existing is None:
        res = await db.execute(
            select(MemoryItem)
            .where(
                MemoryItem.user_id == user_id,
                MemoryItem.source_message_id == source_key,
            )
            .order_by(MemoryItem.updated_at.desc())
            .limit(1)
        )
        existing = res.scalar_one_or_none()

    folder_names = await _load_folder_name_map(db, user_id)

    if existing is not None:
        if not existing.is_active and not force_recreate:
            return None
        existing.is_active = True
        existing.category = resolved_cat
        existing.title = cleaned_title
        existing.content = cleaned_content
        existing.importance = max(1, min(5, importance))
        existing.memory_kind = resolved_kind
        if doc_slug:
            existing.doc_slug = doc_slug
        if source_tags is not None:
            existing.source_tags_json = tags_encoded
        if data_fingerprint:
            existing.data_fingerprint = data_fingerprint
        if synth_at is not None:
            existing.last_synthesized_at = synth_at
        existing.updated_at = now_utc
        if provider is not None:
            emb = await router.embed_text(provider, f"{cleaned_title}\n{cleaned_content}".strip())
            if emb:
                existing.embedding_json = json.dumps(emb)
        await _sync_fts_insert(db, existing)
        await db.commit()
        await db.refresh(existing)
        return memory_to_out(existing, folder_names)

    embedding = (
        await router.embed_text(provider, f"{cleaned_title}\n{cleaned_content}".strip())
        if provider is not None
        else None
    )
    item = MemoryItem(
        user_id=user_id,
        category=resolved_cat,
        folder_id=None,
        title=cleaned_title,
        content=cleaned_content,
        importance=max(1, min(5, importance)),
        embedding_json=json.dumps(embedding) if embedding else None,
        source_message_id=source_key,
        memory_kind=resolved_kind,
        doc_slug=doc_slug,
        source_tags_json=tags_encoded,
        data_fingerprint=data_fingerprint,
        last_synthesized_at=synth_at,
        is_active=True,
    )
    db.add(item)
    await db.flush()
    await _sync_fts_insert(db, item)
    await db.commit()
    await db.refresh(item)
    return memory_to_out(item, folder_names)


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
    clean_tokens = re.findall(r"[A-Za-z0-9_]{2,}|[\u4e00-\u9fff]+", query)
    cjk_stop = {
        "什么", "怎么", "哪些", "这个", "那个", "一下", "我们", "你们", "他们", "可以",
        "帮我", "请问", "平时", "喜欢", "最近", "今天", "明天", "昨天", "有没有", "是不是",
    }
    search_terms: list[str] = []
    seen_terms: set[str] = set()
    for tok in clean_tokens:
        low = tok.lower()
        if re.fullmatch(r"[\u4e00-\u9fff]+", tok):
            if len(tok) <= 4 and tok not in cjk_stop and low not in seen_terms:
                seen_terms.add(low)
                search_terms.append(tok)
            if len(tok) >= 2:
                for i in range(len(tok) - 1):
                    bg = tok[i : i + 2]
                    if bg not in cjk_stop and bg not in seen_terms:
                        seen_terms.add(bg)
                        search_terms.append(bg)
                        if len(search_terms) >= 24:
                            break
        elif low not in seen_terms:
            seen_terms.add(low)
            search_terms.append(low)

    if clean_tokens and db.bind and db.bind.dialect.name == "sqlite":
        fts_expr = " OR ".join(f'"{t}"' for t in clean_tokens[:8])
        try:
            fts_res = await db.execute(
                text(
                    "SELECT f.memory_id FROM memory_items_fts f "
                    "JOIN memory_items m ON m.id = f.memory_id "
                    "WHERE m.user_id = :uid AND m.is_active = 1 "
                    "AND memory_items_fts MATCH :expr LIMIT 40"
                ),
                {"expr": fts_expr, "uid": user_id},
            )
            fts_ids = {row[0] for row in fts_res.fetchall()}
        except Exception as exc:
            logger.debug("FTS5 query fallback: %s", exc)

    query_embedding = await router.embed_text(provider, query) if provider else None
    q_lower = query.lower()
    folder_names = await _load_folder_name_map(db, user_id)

    scored: list[tuple[float, MemoryItem]] = []
    for item in all_items:
        title_lower = (item.title or "").lower()
        content_lower = item.content.lower()
        folder_lower = (folder_names.get(item.folder_id or "") or "").lower()
        haystack = f"{title_lower} {folder_lower} {content_lower}"
        score = item.importance * 0.15
        matched = False
        if item.id in fts_ids:
            score += 1.5
            matched = True
        term_hits = sum(1 for tok in search_terms if tok.lower() in haystack)
        if term_hits > 0:
            score += min(2.4, 0.8 + term_hits * 0.45)
            matched = True
        elif q_lower and q_lower in haystack:
            score += 1.2
            matched = True

        if query_embedding and item.embedding_json:
            try:
                emb = json.loads(item.embedding_json)
                sim = _cosine_similarity(query_embedding, emb)
                score += sim * 2.0
                if sim > 0.35:
                    matched = True
            except Exception:
                pass
        if matched or query_embedding is not None:
            scored.append((score, item))

    # If user explicitly searched with keywords and nothing matched lexically (no embeddings), return []
    scored.sort(key=lambda pair: (pair[0], pair[1].updated_at), reverse=True)
    return [memory_to_out(item, folder_names) for _, item in scored[:limit]]


def format_memories_for_prompt(memories: list[MemoryItemOut]) -> str:
    if not memories:
        return ""
    lines: list[str] = []
    for m in memories:
        bucket = m.folder_name or CATEGORY_LABELS.get(m.category, m.category)
        title_prefix = f"《{m.title}》" if m.title and m.title not in m.content[: len(m.title) + 4] else ""
        lines.append(f"- [{bucket} | 重要度{m.importance}] {title_prefix}{m.content}")
    return "\n".join(lines)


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

    folders = await list_memory_folders(db, user_id=user_id)
    folder_lookup = {f.name.strip().lower(): f.id for f in folders}

    # Retrieve similar + recent existing note memories so LLM can consolidate (UPDATE) even on unspaced CJK queries
    similar = await search_memories(
        db,
        user_id=user_id,
        query=user_text,
        limit=8,
        provider=None,
        router=router,
    )
    existing_notes = [m for m in similar if m.memory_kind == "note"][:5]
    if len(existing_notes) < 5:
        seen_ids = {m.id for m in existing_notes}
        recent_all = await list_memories(db, user_id=user_id, limit=25)
        for m in recent_all:
            if m.memory_kind == "note" and m.id not in seen_ids:
                existing_notes.append(m)
                seen_ids.add(m.id)
                if len(existing_notes) >= 8:
                    break
    existing_by_id = {m.id: m for m in existing_notes}
    existing_text = "\n".join(
        f"- id={m.id} | [{CATEGORY_LABELS.get(m.category, m.category)}] 《{m.title}》: {m.content[:260]}"
        for m in existing_notes
    )

    today_str = datetime.now(timezone.utc).strftime("%Y-%m-%d")
    system_prompt = build_memory_extraction_prompt(
        custom_folders=[f.name for f in folders],
        existing_memories_text=existing_text,
        today_str=today_str,
    )

    messages = [
        {"role": "system", "content": system_prompt},
        {
            "role": "user",
            "content": f"用户：{user_text}\n助理：{assistant_text}",
        },
    ]
    try:
        from app.services.connector_common import extract_json_value

        raw = await router.complete_chat(provider, messages, temperature=0.1)
        parsed = extract_json_value(raw, list)
        if not isinstance(parsed, list):
            return []
    except Exception as exc:
        logger.warning("Memory extraction skipped due to error: %s", exc)
        return []

    saved: list[MemoryItemOut] = []
    for entry in parsed[:5]:
        if not isinstance(entry, dict):
            continue
        action = str(entry.get("action", "add") or "add").strip().lower()
        if action == "skip":
            continue
        cat = str(entry.get("category", "fact")).strip().lower()
        if cat not in VALID_CATEGORIES:
            cat = "fact"
        content = str(entry.get("content", "")).strip()
        if not content:
            continue
        title = str(entry.get("title", "") or "").strip()[:160]
        raw_folder = entry.get("folder")
        matched_folder_id: str | None = None
        if isinstance(raw_folder, str) and raw_folder.strip():
            matched_folder_id = folder_lookup.get(raw_folder.strip().lower())
        try:
            importance = int(entry.get("importance", 3))
        except (TypeError, ValueError):
            importance = 3
        importance = max(1, min(5, importance))

        target_id = str(entry.get("target_id") or "").strip()
        try:
            if action == "update" and target_id and target_id in existing_by_id:
                updated = await update_memory(
                    db,
                    user_id=user_id,
                    memory_id=target_id,
                    patch=MemoryUpdateRequest(
                        category=cat,  # type: ignore[arg-type]
                        folder_id=matched_folder_id,
                        title=title or None,
                        content=content,
                        importance=importance,
                    ),
                    provider=provider,
                    router=router,
                )
                if updated is not None:
                    saved.append(updated)
                    continue

            mem = await create_memory(
                db,
                user_id=user_id,
                payload=MemoryCreateRequest(
                    category=cat,  # type: ignore[arg-type]
                    folder_id=matched_folder_id,
                    title=title,
                    content=content,
                    importance=importance,
                ),
                source_message_id=source_message_id,
                provider=provider,
                router=router,
            )
            saved.append(mem)
        except Exception as exc:
            logger.warning("Failed to persist extracted memory item: %s", exc)
    return saved
