"""Core skill management service: official sync, CRUD, marketplace, and conversational creator."""

from __future__ import annotations

import json
import logging
import re
from datetime import datetime, timezone
from pathlib import Path
from typing import Any

import yaml
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import UserSkill
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import (
    MarketplaceSkillOut,
    SkillCategoryLiteral,
    SkillCreateRequest,
    SkillDraft,
    SkillGenerateMessage,
    SkillGenerateResponse,
    SkillReferenceFile,
    SkillUpdateRequest,
    UserSkillOut,
)
from app.services.settings_service import resolve_provider_spec
from app.tools.builtin_tools import ALLOWED_BUILTIN_TOOLS, BUILTIN_TOOL_LABELS

logger = logging.getLogger(__name__)

SKILLS_ROOT = Path(__file__).resolve().parent.parent / "skills"
BUILTIN_SKILLS_DIR = SKILLS_ROOT / "builtin"
MARKETPLACE_REGISTRY_PATH = SKILLS_ROOT / "registry.json"

_VALID_CATEGORIES: set[str] = {"document", "writing", "productivity", "research", "custom"}
_FRONTMATTER_RE = re.compile(r"^---\s*\n(.*?)\n---\s*\n?(.*)$", re.DOTALL)
_SLUG_CLEAN_RE = re.compile(r"[^a-z0-9-]+")
_JSON_FENCE_RE = re.compile(r"```(?:json)?\s*([\s\S]*?)```", re.IGNORECASE)

MAX_SKILL_MD_CHARS = 32000


def normalize_slug(raw: str, fallback: str = "custom-skill") -> str:
    text = (raw or "").strip().lower()
    text = text.replace("_", "-").replace(" ", "-")
    text = _SLUG_CLEAN_RE.sub("-", text)
    text = re.sub(r"-{2,}", "-", text).strip("-")
    if not text:
        text = fallback
    return text[:64]


def sanitize_tools(tools: list[str] | None) -> list[str]:
    out: list[str] = []
    for item in tools or []:
        name = str(item).strip()
        if name in ALLOWED_BUILTIN_TOOLS and name not in out:
            out.append(name)
    return out


def normalize_category(raw: str | None) -> SkillCategoryLiteral:
    val = (raw or "").strip().lower()
    if val in _VALID_CATEGORIES:
        return val  # type: ignore[return-value]
    return "custom"


def parse_skill_markdown(
    raw_text: str,
    *,
    fallback_slug: str = "custom-skill",
) -> dict[str, Any]:
    """Parse a SKILL.md document with optional YAML frontmatter into structured fields."""
    text = (raw_text or "").lstrip("\ufeff").strip()
    if len(text) > MAX_SKILL_MD_CHARS:
        text = text[:MAX_SKILL_MD_CHARS]

    meta: dict[str, Any] = {}
    body = text
    match = _FRONTMATTER_RE.match(text)
    if match:
        fm_raw, body_raw = match.group(1), match.group(2)
        try:
            loaded = yaml.safe_load(fm_raw)
            if isinstance(loaded, dict):
                meta = loaded
        except Exception as exc:
            logger.warning("Failed to parse SKILL.md YAML frontmatter: %s", exc)
        body = body_raw.strip()

    raw_name = str(meta.get("name") or meta.get("slug") or fallback_slug).strip()
    slug = normalize_slug(raw_name, fallback=normalize_slug(fallback_slug))

    display_name = str(meta.get("display_name") or meta.get("title") or "").strip()
    if not display_name:
        # Try first markdown H1 heading as display name if present
        for line in body.splitlines():
            stripped = line.strip()
            if stripped.startswith("# "):
                display_name = stripped[2:].strip()[:100]
                break
    if not display_name:
        display_name = raw_name or slug

    description = str(meta.get("description") or "").strip()
    if not description:
        # Derive from first non-heading paragraph
        for line in body.splitlines():
            stripped = line.strip()
            if stripped and not stripped.startswith("#"):
                description = stripped[:240]
                break
    if not description:
        description = f"自定义技能：{display_name}"

    icon = str(meta.get("icon") or "wand.and.stars").strip()[:48] or "wand.and.stars"
    category = normalize_category(str(meta.get("category") or "custom"))
    raw_tools = meta.get("tools")
    if isinstance(raw_tools, str):
        raw_tools = [t.strip() for t in raw_tools.split(",") if t.strip()]
    tools = sanitize_tools(raw_tools if isinstance(raw_tools, list) else [])
    version = str(meta.get("version") or "1.0.0").strip()[:32] or "1.0.0"
    author = str(meta.get("author") or "").strip()[:80]

    return {
        "slug": slug,
        "display_name": display_name[:100],
        "description": description[:2000],
        "icon": icon,
        "category": category,
        "tools": tools,
        "version": version,
        "author": author,
        "instructions_md": body or text,
    }


def _load_json_list(raw: str) -> list[Any]:
    try:
        parsed = json.loads(raw or "[]")
        return parsed if isinstance(parsed, list) else []
    except Exception:
        return []


def _load_json_dict(raw: str) -> dict[str, Any]:
    try:
        parsed = json.loads(raw or "{}")
        return parsed if isinstance(parsed, dict) else {}
    except Exception:
        return {}


def skill_to_out(row: UserSkill) -> UserSkillOut:
    meta = _load_json_dict(row.source_meta_json)
    raw_refs = _load_json_list(row.references_json)
    references: list[SkillReferenceFile] = []
    for item in raw_refs:
        if isinstance(item, dict) and item.get("name"):
            references.append(
                SkillReferenceFile(
                    name=str(item["name"])[:160],
                    content=str(item.get("content") or "")[:32000],
                )
            )
    tools = sanitize_tools([str(t) for t in _load_json_list(row.tools_json)])
    tool_labels = [BUILTIN_TOOL_LABELS[t] for t in tools if t in BUILTIN_TOOL_LABELS]
    unsupported_scripts = [str(s) for s in _load_json_list(row.unsupported_scripts_json)]

    return UserSkillOut(
        id=row.id,
        slug=row.slug,
        display_name=row.display_name or row.slug,
        description=row.description,
        icon=row.icon or "wand.and.stars",
        category=normalize_category(row.category),
        source_type=(
            row.source_type
            if row.source_type in ("official", "community", "custom")
            else "custom"
        ),  # type: ignore[arg-type]
        source_url=row.source_url or "",
        author=str(meta.get("author") or ("Nomi Official" if row.source_type == "official" else "")),
        version=str(meta.get("version") or "1.0.0"),
        instructions_md=row.instructions_md or "",
        references=references,
        tools=tools,
        tool_labels=tool_labels,
        has_unsupported_scripts=bool(row.has_unsupported_scripts),
        unsupported_scripts=unsupported_scripts,
        is_enabled=bool(row.is_enabled),
        usage_count=row.usage_count or 0,
        last_used_at=row.last_used_at,
        created_at=row.created_at,
        updated_at=row.updated_at,
    )


from functools import lru_cache


@lru_cache(maxsize=1)
def _load_builtin_skill_specs_cached() -> tuple[dict[str, Any], ...]:
    specs: list[dict[str, Any]] = []
    if not BUILTIN_SKILLS_DIR.is_dir():
        return ()

    for skill_dir in sorted(BUILTIN_SKILLS_DIR.iterdir()):
        if not skill_dir.is_dir():
            continue
        md_file = skill_dir / "SKILL.md"
        if not md_file.is_file():
            continue
        parsed = parse_skill_markdown(
            md_file.read_text(encoding="utf-8"),
            fallback_slug=skill_dir.name,
        )
        refs: list[dict[str, str]] = []
        refs_dir = skill_dir / "references"
        if refs_dir.is_dir():
            for ref_file in sorted(refs_dir.iterdir()):
                if ref_file.is_file() and ref_file.suffix.lower() in (".md", ".txt", ".json", ".yaml", ".yml"):
                    refs.append(
                        {
                            "name": ref_file.name,
                            "content": ref_file.read_text(encoding="utf-8", errors="replace")[:32000],
                        }
                    )
        parsed["references"] = refs
        specs.append(parsed)
    return tuple(specs)


def load_builtin_skill_specs() -> list[dict[str, Any]]:
    return list(_load_builtin_skill_specs_cached())


_synced_official_skills_cache: set[tuple[int, str]] = set()


async def ensure_official_skills_synced(db: AsyncSession, user_id: str) -> None:
    """Idempotently sync bundled official skills into `user_skills`, preserving user's toggle state."""
    cache_key = (id(db.bind), user_id)
    if cache_key in _synced_official_skills_cache:
        return

    specs = load_builtin_skill_specs()
    if not specs:
        return

    res = await db.execute(
        select(UserSkill).where(UserSkill.user_id == user_id)
    )
    existing_by_slug = {row.slug: row for row in res.scalars().all()}
    dirty = False

    for spec in specs:
        slug = spec["slug"]
        meta_json = json.dumps(
            {
                "author": spec.get("author") or "Nomi Official",
                "version": spec.get("version") or "1.0.0",
            },
            ensure_ascii=False,
        )
        refs_json = json.dumps(spec.get("references") or [], ensure_ascii=False)
        tools_json = json.dumps(spec.get("tools") or [], ensure_ascii=False)

        row = existing_by_slug.get(slug)
        if row is None:
            db.add(
                UserSkill(
                    user_id=user_id,
                    slug=slug,
                    display_name=spec["display_name"],
                    description=spec["description"],
                    icon=spec["icon"],
                    category=spec["category"],
                    source_type="official",
                    source_url="",
                    source_meta_json=meta_json,
                    instructions_md=spec["instructions_md"],
                    references_json=refs_json,
                    tools_json=tools_json,
                    has_unsupported_scripts=False,
                    unsupported_scripts_json="[]",
                    is_enabled=True,
                )
            )
            dirty = True
        elif row.source_type == "official":
            # Refresh official text/tools while preserving user's is_enabled preference
            if (
                row.display_name != spec["display_name"]
                or row.description != spec["description"]
                or row.icon != spec["icon"]
                or row.category != spec["category"]
                or row.instructions_md != spec["instructions_md"]
                or row.tools_json != tools_json
                or row.references_json != refs_json
                or row.source_meta_json != meta_json
            ):
                row.display_name = spec["display_name"]
                row.description = spec["description"]
                row.icon = spec["icon"]
                row.category = spec["category"]
                row.instructions_md = spec["instructions_md"]
                row.tools_json = tools_json
                row.references_json = refs_json
                row.source_meta_json = meta_json
                dirty = True

    if dirty:
        await db.commit()
    if len(_synced_official_skills_cache) > 1000:
        _synced_official_skills_cache.clear()
    _synced_official_skills_cache.add(cache_key)


async def list_user_skills(
    db: AsyncSession,
    user_id: str,
    *,
    only_enabled: bool = False,
) -> list[UserSkillOut]:
    await ensure_official_skills_synced(db, user_id)
    stmt = select(UserSkill).where(UserSkill.user_id == user_id)
    if only_enabled:
        stmt = stmt.where(UserSkill.is_enabled.is_(True))
    res = await db.execute(stmt)
    rows = list(res.scalars().all())
    # Sort: official first (stable order), then custom & community by updated_at desc
    order_priority = {"official": 0, "custom": 1, "community": 2}
    rows.sort(
        key=lambda r: (
            order_priority.get(r.source_type, 9),
            r.slug if r.source_type == "official" else "",
            -(r.updated_at.timestamp() if r.updated_at else 0.0),
        )
    )
    return [skill_to_out(r) for r in rows]


async def get_user_skill(
    db: AsyncSession,
    user_id: str,
    skill_id: str,
) -> UserSkillOut | None:
    await ensure_official_skills_synced(db, user_id)
    res = await db.execute(
        select(UserSkill).where(UserSkill.id == skill_id, UserSkill.user_id == user_id)
    )
    row = res.scalar_one_or_none()
    return skill_to_out(row) if row is not None else None


async def _ensure_unique_slug(db: AsyncSession, user_id: str, desired_slug: str) -> str:
    base = normalize_slug(desired_slug)
    res = await db.execute(
        select(UserSkill.slug).where(UserSkill.user_id == user_id)
    )
    existing = {row[0] for row in res.all()}
    if base not in existing:
        return base
    for i in range(2, 100):
        candidate = f"{base[:58]}-{i}"
        if candidate not in existing:
            return candidate
    return f"{base[:50]}-{int(datetime.now(timezone.utc).timestamp())}"


async def create_custom_skill(
    db: AsyncSession,
    user_id: str,
    payload: SkillCreateRequest,
) -> UserSkillOut:
    await ensure_official_skills_synced(db, user_id)
    slug = normalize_slug(payload.slug)
    existing_res = await db.execute(
        select(UserSkill).where(UserSkill.user_id == user_id, UserSkill.slug == slug)
    )
    if existing_res.scalar_one_or_none() is not None:
        raise ValueError(f"已存在同名技能标识：{slug}，请更换一个名称。")

    refs_payload = [r.model_dump() for r in payload.references]
    tools = sanitize_tools(payload.tools)
    row = UserSkill(
        user_id=user_id,
        slug=slug,
        display_name=payload.display_name.strip(),
        description=payload.description.strip(),
        icon=payload.icon.strip() or "wand.and.stars",
        category=normalize_category(payload.category),
        source_type="custom",
        source_url="",
        source_meta_json=json.dumps({"author": "我创建的", "version": "1.0.0"}, ensure_ascii=False),
        instructions_md=payload.instructions_md.strip(),
        references_json=json.dumps(refs_payload, ensure_ascii=False),
        tools_json=json.dumps(tools, ensure_ascii=False),
        has_unsupported_scripts=False,
        unsupported_scripts_json="[]",
        is_enabled=payload.is_enabled,
    )
    db.add(row)
    await db.commit()
    await db.refresh(row)
    return skill_to_out(row)


async def update_user_skill(
    db: AsyncSession,
    user_id: str,
    skill_id: str,
    payload: SkillUpdateRequest,
) -> UserSkillOut | None:
    res = await db.execute(
        select(UserSkill).where(UserSkill.id == skill_id, UserSkill.user_id == user_id)
    )
    row = res.scalar_one_or_none()
    if row is None:
        return None

    if payload.is_enabled is not None:
        row.is_enabled = payload.is_enabled

    editing_content = any(
        val is not None
        for val in (
            payload.display_name,
            payload.description,
            payload.icon,
            payload.category,
            payload.instructions_md,
            payload.references,
            payload.tools,
        )
    )
    if editing_content:
        if row.source_type != "custom":
            raise PermissionError("官方或社区技能不支持直接修改正文，请先「复制为我的技能」后再编辑。")
        if payload.display_name is not None:
            row.display_name = payload.display_name.strip()
        if payload.description is not None:
            row.description = payload.description.strip()
        if payload.icon is not None:
            row.icon = payload.icon.strip() or row.icon
        if payload.category is not None:
            row.category = normalize_category(payload.category)
        if payload.instructions_md is not None:
            row.instructions_md = payload.instructions_md.strip()
        if payload.references is not None:
            row.references_json = json.dumps(
                [r.model_dump() for r in payload.references], ensure_ascii=False
            )
        if payload.tools is not None:
            row.tools_json = json.dumps(sanitize_tools(payload.tools), ensure_ascii=False)

    await db.commit()
    await db.refresh(row)
    return skill_to_out(row)


async def delete_user_skill(
    db: AsyncSession,
    user_id: str,
    skill_id: str,
) -> bool:
    res = await db.execute(
        select(UserSkill).where(UserSkill.id == skill_id, UserSkill.user_id == user_id)
    )
    row = res.scalar_one_or_none()
    if row is None:
        return False
    if row.source_type == "official":
        raise PermissionError("官方内置技能不可删除，你可以通过开关停用它。")
    await db.delete(row)
    await db.commit()
    return True


async def duplicate_skill_as_custom(
    db: AsyncSession,
    user_id: str,
    skill_id: str,
) -> UserSkillOut | None:
    res = await db.execute(
        select(UserSkill).where(UserSkill.id == skill_id, UserSkill.user_id == user_id)
    )
    orig = res.scalar_one_or_none()
    if orig is None:
        return None

    new_slug = await _ensure_unique_slug(db, user_id, f"{orig.slug}-custom")
    copy_row = UserSkill(
        user_id=user_id,
        slug=new_slug,
        display_name=f"{orig.display_name}（副本）"[:100],
        description=orig.description,
        icon=orig.icon,
        category=orig.category,
        source_type="custom",
        source_url=orig.source_url,
        source_meta_json=json.dumps({"author": "我创建的", "version": "1.0.0"}, ensure_ascii=False),
        instructions_md=orig.instructions_md,
        references_json=orig.references_json,
        tools_json=orig.tools_json,
        has_unsupported_scripts=False,
        unsupported_scripts_json="[]",
        is_enabled=True,
    )
    db.add(copy_row)
    await db.commit()
    await db.refresh(copy_row)
    return skill_to_out(copy_row)


def _load_marketplace_entries() -> list[dict[str, Any]]:
    if not MARKETPLACE_REGISTRY_PATH.is_file():
        return []
    try:
        data = json.loads(MARKETPLACE_REGISTRY_PATH.read_text(encoding="utf-8"))
        return data if isinstance(data, list) else []
    except Exception as exc:
        logger.warning("Failed to load marketplace registry: %s", exc)
        return []


async def list_marketplace_skills(
    db: AsyncSession,
    user_id: str,
) -> list[MarketplaceSkillOut]:
    await ensure_official_skills_synced(db, user_id)
    res = await db.execute(
        select(UserSkill).where(UserSkill.user_id == user_id)
    )
    installed_map = {row.slug: row.id for row in res.scalars().all()}

    out: list[MarketplaceSkillOut] = []
    for item in _load_marketplace_entries():
        slug = normalize_slug(str(item.get("slug") or ""))
        if not slug:
            continue
        tools = sanitize_tools(item.get("tools"))
        out.append(
            MarketplaceSkillOut(
                slug=slug,
                display_name=str(item.get("display_name") or slug),
                description=str(item.get("description") or ""),
                icon=str(item.get("icon") or "wand.and.stars"),
                category=normalize_category(str(item.get("category") or "custom")),
                author=str(item.get("author") or "Nomi Community"),
                version=str(item.get("version") or "1.0.0"),
                tags=[str(t) for t in (item.get("tags") or [])],
                tools=tools,
                tool_labels=[BUILTIN_TOOL_LABELS[t] for t in tools if t in BUILTIN_TOOL_LABELS],
                source_url=str(item.get("source_url") or f"nomi://marketplace/{slug}"),
                instructions_preview=str(item.get("instructions_md") or "")[:600],
                installed=slug in installed_map,
                installed_skill_id=installed_map.get(slug),
            )
        )
    return out


async def install_marketplace_skill(
    db: AsyncSession,
    user_id: str,
    slug: str,
) -> UserSkillOut:
    await ensure_official_skills_synced(db, user_id)
    normalized = normalize_slug(slug)
    entry = next(
        (item for item in _load_marketplace_entries() if normalize_slug(str(item.get("slug") or "")) == normalized),
        None,
    )
    if entry is None:
        raise ValueError(f"精选市场中未找到技能：{slug}")

    res = await db.execute(
        select(UserSkill).where(UserSkill.user_id == user_id, UserSkill.slug == normalized)
    )
    existing = res.scalar_one_or_none()
    tools = sanitize_tools(entry.get("tools"))
    meta_json = json.dumps(
        {
            "author": str(entry.get("author") or "Nomi Community"),
            "version": str(entry.get("version") or "1.0.0"),
            "marketplace": True,
        },
        ensure_ascii=False,
    )

    if existing is not None:
        if existing.source_type == "official":
            return skill_to_out(existing)
        existing.display_name = str(entry.get("display_name") or normalized)
        existing.description = str(entry.get("description") or "")
        existing.icon = str(entry.get("icon") or "wand.and.stars")
        existing.category = normalize_category(str(entry.get("category") or "custom"))
        existing.instructions_md = str(entry.get("instructions_md") or "")
        existing.tools_json = json.dumps(tools, ensure_ascii=False)
        existing.source_meta_json = meta_json
        existing.is_enabled = True
        await db.commit()
        await db.refresh(existing)
        return skill_to_out(existing)

    row = UserSkill(
        user_id=user_id,
        slug=normalized,
        display_name=str(entry.get("display_name") or normalized),
        description=str(entry.get("description") or ""),
        icon=str(entry.get("icon") or "wand.and.stars"),
        category=normalize_category(str(entry.get("category") or "custom")),
        source_type="community",
        source_url=str(entry.get("source_url") or f"nomi://marketplace/{normalized}"),
        source_meta_json=meta_json,
        instructions_md=str(entry.get("instructions_md") or ""),
        references_json="[]",
        tools_json=json.dumps(tools, ensure_ascii=False),
        has_unsupported_scripts=False,
        unsupported_scripts_json="[]",
        is_enabled=True,
    )
    db.add(row)
    await db.commit()
    await db.refresh(row)
    return skill_to_out(row)


def _extract_json_object(raw_text: str) -> dict[str, Any] | None:
    text = (raw_text or "").strip()
    fence = _JSON_FENCE_RE.search(text)
    if fence:
        text = fence.group(1).strip()
    try:
        parsed = json.loads(text)
        return parsed if isinstance(parsed, dict) else None
    except json.JSONDecodeError:
        start = text.find("{")
        end = text.rfind("}")
        if start != -1 and end > start:
            try:
                parsed = json.loads(text[start : end + 1])
                return parsed if isinstance(parsed, dict) else None
            except json.JSONDecodeError:
                return None
        return None


async def generate_skill_draft(
    db: AsyncSession,
    *,
    user_id: str,
    messages: list[SkillGenerateMessage],
    existing_skill_id: str | None = None,
    provider_id: str | None = None,
    router: LLMRouter = llm_router,
) -> SkillGenerateResponse:
    """Conversational skill architect: generate or refine a Nomi SKILL.md draft."""
    existing_block = ""
    existing_row: UserSkill | None = None
    if existing_skill_id:
        res = await db.execute(
            select(UserSkill).where(
                UserSkill.id == existing_skill_id, UserSkill.user_id == user_id
            )
        )
        existing_row = res.scalar_one_or_none()
        if existing_row is not None:
            existing_block = (
                "\n## 当前待优化的已有技能\n"
                f"- slug: {existing_row.slug}\n"
                f"- display_name: {existing_row.display_name}\n"
                f"- description: {existing_row.description}\n"
                f"- category: {existing_row.category}\n"
                f"- tools: {existing_row.tools_json}\n"
                f"- instructions_md:\n{existing_row.instructions_md[:8000]}\n"
            )

    tools_desc = ", ".join(f"`{k}`({v})" for k, v in BUILTIN_TOOL_LABELS.items())
    system_prompt = f"""你是 Nomi 的技能架构师（Skill Architect）。你的任务是通过简洁友好的对话，帮助用户创建或迭代一份高质量、可直接生效的 Nomi 技能（SKILL.md）。

可用官方内置工具白名单（仅在技能确实需要时选用，不需要则留空数组 `[]`）：
{tools_desc}

可选分类（category）：`document`、`writing`、`productivity`、`research`、`custom`。
可选 SF Symbol 图标建议：`wand.and.stars`、`doc.richtext`、`tablecells`、`globe`、`checklist`、`books.vertical`、`sparkles`、`brain.head.profile`、`pencil.and.outline`、`chart.bar`、`envelope.open`、`clock`。
{existing_block}
要求：
1. `slug` 必须是简洁英文小写与连字符格式（如 `book-notes`、`sql-reviewer`），长度不超过 40 字符。
2. `description` 是一到两句清晰说明「什么时候应该自动触发该技能、它能做什么」，便于系统自动路由。
3. `instructions_md` 是结构清晰、具体可执行、反空话套话的 Markdown 规范（包含适用场景、核心步骤、输出模板与真实性边界）。
4. 严格返回 JSON 对象（不要输出 JSON 外的多余文本）：
{{
  "reply": "给用户的简短自然回复（说明已为你生成/调整了哪些要点，并询问是否需要继续微调）",
  "draft": {{
    "slug": "english-kebab-slug",
    "display_name": "中文或简洁展示名",
    "description": "清晰的触发条件与能力描述",
    "icon": "wand.and.stars",
    "category": "writing",
    "tools": [],
    "instructions_md": "# 标题\\n\\n..."
  }}
}}"""

    provider: ProviderSpec | None = await resolve_provider_spec(
        db, user_id, provider_id=provider_id
    )
    llm_messages: list[dict[str, Any]] = [{"role": "system", "content": system_prompt}]
    for msg in messages:
        llm_messages.append({"role": msg.role, "content": msg.content})

    if provider is not None and provider.api_key.strip():
        raw = await router.complete_chat(provider, llm_messages, temperature=0.4)
        parsed = _extract_json_object(raw)
        if parsed and isinstance(parsed.get("draft"), dict):
            d = parsed["draft"]
            slug_raw = str(d.get("slug") or (existing_row.slug if existing_row else "custom-skill"))
            draft = SkillDraft(
                slug=normalize_slug(slug_raw),
                display_name=str(d.get("display_name") or slug_raw).strip()[:100],
                description=str(d.get("description") or "").strip()[:2000]
                or "根据用户需求自动生成的自定义技能。",
                icon=str(d.get("icon") or "wand.and.stars").strip()[:48] or "wand.and.stars",
                category=normalize_category(str(d.get("category") or "custom")),
                tools=sanitize_tools(d.get("tools") if isinstance(d.get("tools"), list) else []),
                instructions_md=str(d.get("instructions_md") or "").strip()[:MAX_SKILL_MD_CHARS]
                or f"# {d.get('display_name') or slug_raw}\n\n请按用户要求完成任务。",
            )
            reply = str(parsed.get("reply") or "已为你生成技能草案，可以在右侧预览并保存。").strip()
            return SkillGenerateResponse(reply=reply, draft=draft)

    # Graceful deterministic fallback when LLM is not configured or returned non-JSON
    last_user_text = next(
        (m.content.strip() for m in reversed(messages) if m.role == "user"),
        "自定义工作流技能",
    )
    fallback_slug = existing_row.slug if existing_row else "custom-workflow"
    fallback_name = existing_row.display_name if existing_row else last_user_text[:18]
    fallback_md = (
        f"# {fallback_name}\n\n"
        f"## 触发与目标\n{last_user_text}\n\n"
        "## 执行规范\n"
        "1. 严格基于用户提供的真实材料处理，不编造事实。\n"
        "2. 结论先行，使用清晰的结构化 Markdown 输出要点与可执行建议。\n"
    )
    return SkillGenerateResponse(
        reply="已为你整理出初版技能草案（如已配置大模型供应商，可继续描述细节让我帮你润色）。",
        draft=SkillDraft(
            slug=normalize_slug(fallback_slug),
            display_name=fallback_name[:100],
            description=last_user_text[:200],
            icon=existing_row.icon if existing_row else "wand.and.stars",
            category=normalize_category(existing_row.category if existing_row else "custom"),
            tools=sanitize_tools(_load_json_list(existing_row.tools_json)) if existing_row else [],
            instructions_md=fallback_md,
        ),
    )
