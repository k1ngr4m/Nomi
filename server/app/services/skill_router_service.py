"""Runtime skill router, progressive prompt injector, and bounded builtin tool loop."""

from __future__ import annotations

import asyncio
import json
import logging
import re
from dataclasses import dataclass, field
from datetime import datetime, timezone
from typing import Any

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import UserSkill
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import (
    GeneratedArtifactOut,
    StreamAttachmentIn,
    UsedSkillSummary,
    UserSkillOut,
)
from app.services.skill_service import (
    _extract_json_object,
    list_user_skills,
    normalize_slug,
)
from app.tools.builtin_tools import (
    execute_builtin_tool,
    format_tool_schemas_for_planner,
)

logger = logging.getLogger(__name__)

MAX_SKILLS_PER_TURN = 2
MAX_SINGLE_SKILL_CHARS = 12000
MAX_TOTAL_SKILLS_CHARS = 18000
MAX_TOOL_ROUNDS = 4
MAX_CALLS_PER_ROUND = 3
ROUTER_TIMEOUT_SECONDS = 8.0

_INLINE_SLASH_RE = re.compile(r"(?:^|\s)/([a-zA-Z0-9][a-zA-Z0-9_-]{0,62})(?=\s|$)")
_URL_RE = re.compile(r"https?://[^\s<>\"')]+", re.IGNORECASE)


@dataclass
class ActivatedSkill:
    skill: UserSkillOut
    trigger_mode: str  # "explicit" | "auto"

    def to_summary(self) -> UsedSkillSummary:
        return UsedSkillSummary(
            slug=self.skill.slug,
            display_name=self.skill.display_name,
            description=self.skill.description,
            trigger_mode="explicit" if self.trigger_mode == "explicit" else "auto",
        )


@dataclass
class SkillToolRunOutcome:
    context_text: str = ""
    artifacts: list[GeneratedArtifactOut] = field(default_factory=list)
    tool_calls_count: int = 0


def extract_inline_skill_slugs(user_text: str) -> list[str]:
    slugs: list[str] = []
    for m in _INLINE_SLASH_RE.finditer(user_text or ""):
        slug = normalize_slug(m.group(1))
        if slug and slug not in slugs:
            slugs.append(slug)
    return slugs[:MAX_SKILLS_PER_TURN]


def _heuristic_skill_candidates(
    user_text: str,
    attachments: list[StreamAttachmentIn],
    enabled_by_slug: dict[str, UserSkillOut],
) -> list[UserSkillOut]:
    """Deterministic zero-latency triggers for unambiguous attachment/URL cases."""
    matched: list[UserSkillOut] = []

    def _add(slug: str) -> None:
        sk = enabled_by_slug.get(slug)
        if sk is not None and all(m.slug != sk.slug for m in matched):
            matched.append(sk)

    for att in attachments:
        lower_name = att.filename.lower()
        lower_mime = att.mime_type.lower()
        if lower_name.endswith(".pdf") or lower_mime == "application/pdf":
            _add("pdf")
        elif lower_name.endswith((".xlsx", ".csv", ".tsv")) or "spreadsheetml" in lower_mime or "csv" in lower_mime:
            _add("spreadsheet")

    lower_text = (user_text or "").lower()
    if _URL_RE.search(user_text or "") and any(
        kw in lower_text for kw in ("读", "看", "总结", "翻译", "提炼", "分析", "文章", "网页", "链接", "摘要", "read", "summarize")
    ):
        _add("web-reader")
    if any(kw in lower_text for kw in ("导出pdf", "生成pdf", "做成pdf", "导出 pdf", "生成 pdf", "export pdf")):
        _add("pdf")
    if any(kw in lower_text for kw in ("导出excel", "生成excel", "导出csv", "做成表格", "导出表格", "export csv", "export excel")):
        _add("spreadsheet")

    return matched[:MAX_SKILLS_PER_TURN]


async def resolve_skills_for_turn(
    db: AsyncSession,
    *,
    user_id: str,
    user_text: str,
    attachments: list[StreamAttachmentIn],
    explicit_skill_slugs: list[str] | None = None,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_skills: list[str] | None = None,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> list[ActivatedSkill]:
    """Layer 1: Resolve 0..2 skills to activate for this chat turn (explicit or auto)."""
    enabled_skills = await list_user_skills(db, user_id, only_enabled=True)
    if not enabled_skills:
        return []

    by_slug = {sk.slug: sk for sk in enabled_skills}

    # 1. Explicit invocation (UI pill explicit_skill_slugs + inline `/slug`)
    requested_explicit: list[str] = []
    for raw_slug in [*(explicit_skill_slugs or []), *extract_inline_skill_slugs(user_text)]:
        norm = normalize_slug(raw_slug)
        if norm in by_slug and norm not in requested_explicit:
            requested_explicit.append(norm)

    if requested_explicit:
        activated = [
            ActivatedSkill(skill=by_slug[slug], trigger_mode="explicit")
            for slug in requested_explicit[:MAX_SKILLS_PER_TURN]
        ]
        await _bump_skill_usage(db, user_id, [a.skill.id for a in activated])
        return activated

    # 2. Strong deterministic heuristic triggers (attachments / explicit export / URL read)
    heuristic_hits = _heuristic_skill_candidates(user_text, attachments, by_slug)
    if len(heuristic_hits) >= MAX_SKILLS_PER_TURN:
        activated = [ActivatedSkill(skill=sk, trigger_mode="auto") for sk in heuristic_hits[:MAX_SKILLS_PER_TURN]]
        await _bump_skill_usage(db, user_id, [a.skill.id for a in activated])
        return activated

    # 3. Lightweight LLM catalog routing (only slug + description)
    selected_slugs: list[str] = [sk.slug for sk in heuristic_hits]
    if provider is not None and provider.api_key.strip() and (user_text.strip() or attachments):
        catalog_lines = [
            f"- {sk.slug} ({sk.display_name}): {sk.description[:220]}"
            for sk in enabled_skills
        ]
        att_desc = (
            ", ".join(f"{a.filename}({a.mime_type})" for a in attachments)
            if attachments
            else "无"
        )
        prev_skills_str = ", ".join(last_turn_used_skills or []) or "无"
        recent_snippet = ""
        if recent_messages:
            tail = recent_messages[-4:]
            recent_snippet = "\n".join(
                f"{'用户' if r == 'user' else 'Nomi'}: {c[:160]}" for r, c in tail
            )

        route_prompt = (
            "你是 Nomi 的技能路由器。根据用户的当前消息与附件，从下方「已启用技能目录」中选出最匹配且真正需要激活的 0~2 个技能。\n"
            "原则：\n"
            "- 宁缺毋滥：普通日常闲聊、天气/日程/麦当劳/地图/邮箱等连接器查询不要强行匹配技能，返回空数组 `[]`。\n"
            "- 仅当用户明确处于某个技能的适用场景（如整理会议纪要、写周报、读网页、处理 PDF/表格、问 Nomi 用法或命中自定义技能描述）时才选中。\n"
            "- 若上一轮使用了某技能且本轮明显是延续跟进（如继续修改格式、导出文件），可保留该技能。\n"
            '严格返回 JSON：`{"selected": ["slug1"]}`，不要输出任何解释。'
        )
        route_user = (
            f"## 已启用技能目录\n" + "\n".join(catalog_lines)
            + f"\n\n## 上一轮激活技能\n{prev_skills_str}"
            + (f"\n\n## 最近对话\n{recent_snippet}" if recent_snippet else "")
            + f"\n\n## 当前附件\n{att_desc}"
            + f"\n\n## 用户本轮消息\n{user_text[:1500]}"
        )

        try:
            raw = await asyncio.wait_for(
                router.complete_chat(
                    provider,
                    [
                        {"role": "system", "content": route_prompt},
                        {"role": "user", "content": route_user},
                    ],
                    temperature=0.0,
                ),
                timeout=ROUTER_TIMEOUT_SECONDS,
            )
            parsed = _extract_json_object(raw)
            if parsed and isinstance(parsed.get("selected"), list):
                for item in parsed["selected"]:
                    slug = normalize_slug(str(item))
                    if slug in by_slug and slug not in selected_slugs:
                        selected_slugs.append(slug)
        except asyncio.TimeoutError:
            logger.info("Skill router timed out; falling back to heuristic hits")
        except Exception as exc:
            logger.warning("Skill router failed; falling back to heuristic hits: %s", exc)

    final_activated = [
        ActivatedSkill(skill=by_slug[slug], trigger_mode="auto")
        for slug in selected_slugs[:MAX_SKILLS_PER_TURN]
        if slug in by_slug
    ]
    if final_activated:
        await _bump_skill_usage(db, user_id, [a.skill.id for a in final_activated])
    return final_activated


async def _bump_skill_usage(db: AsyncSession, user_id: str, skill_ids: list[str]) -> None:
    if not skill_ids:
        return
    now = datetime.now(timezone.utc)
    res = await db.execute(
        select(UserSkill).where(UserSkill.user_id == user_id, UserSkill.id.in_(skill_ids))
    )
    rows = list(res.scalars().all())
    for row in rows:
        row.usage_count = (row.usage_count or 0) + 1
        row.last_used_at = now
    if rows:
        await db.commit()


def format_skills_for_prompt(activated: list[ActivatedSkill]) -> str:
    """Layer 2: Inject activated skill instructions with explicit safety boundaries."""
    if not activated:
        return ""

    blocks: list[str] = []
    total_chars = 0
    for item in activated:
        sk = item.skill
        mode_label = "用户显式指定" if item.trigger_mode == "explicit" else "自动匹配激活"
        body = (sk.instructions_md or "").strip()[:MAX_SINGLE_SKILL_CHARS]
        ref_parts: list[str] = []
        for ref in sk.references[:4]:
            if ref.content.strip():
                ref_parts.append(f"### 参考资料：{ref.name}\n{ref.content.strip()[:3000]}")
        ref_block = ("\n\n" + "\n\n".join(ref_parts)) if ref_parts else ""
        block = (
            f'<active_skill slug="{sk.slug}" name="{sk.display_name}" mode="{mode_label}">\n'
            f"{body}{ref_block}\n"
            "</active_skill>"
        )
        if total_chars + len(block) > MAX_TOTAL_SKILLS_CHARS:
            remaining = max(0, MAX_TOTAL_SKILLS_CHARS - total_chars)
            if remaining > 500:
                blocks.append(block[:remaining] + "\n...(技能指令过长已截断)\n</active_skill>")
            break
        blocks.append(block)
        total_chars += len(block)

    return "\n\n".join(blocks)


async def run_skill_tools_if_needed(
    db: AsyncSession,
    *,
    user_id: str,
    activated: list[ActivatedSkill],
    user_text: str,
    attachments: list[StreamAttachmentIn],
    recent_messages: list[tuple[str, str]] | None = None,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> SkillToolRunOutcome:
    """Layer 3: Execute whitelisted builtin tools declared by activated skills."""
    if not activated:
        return SkillToolRunOutcome()

    # Collect allowed tools and map each tool back to the declaring skill slug
    allowed_tools: list[str] = []
    tool_owner_slug: dict[str, str] = {}
    for item in activated:
        for tool_name in item.skill.tools:
            if tool_name not in allowed_tools:
                allowed_tools.append(tool_name)
                tool_owner_slug[tool_name] = item.skill.slug

    if not allowed_tools:
        return SkillToolRunOutcome()

    allowed_set = set(allowed_tools)
    collected_outputs: list[str] = []
    created_artifacts: list[GeneratedArtifactOut] = []
    total_calls = 0

    # Deterministic auto-read for uploaded PDF / CSV / XLSX attachments so even without extra LLM round
    # the planner & final responder immediately have the parsed file contents.
    pre_read_done: set[str] = set()
    for att in attachments:
        lower_name = att.filename.lower()
        lower_mime = att.mime_type.lower()
        if "pdf_read" in allowed_set and (lower_name.endswith(".pdf") or lower_mime == "application/pdf"):
            res = await execute_builtin_tool(
                db,
                user_id=user_id,
                skill_slug=tool_owner_slug["pdf_read"],
                tool_name="pdf_read",
                arguments={"filename": att.filename},
                attachments=attachments,
                allowed_tools=allowed_set,
            )
            collected_outputs.append(f"[工具 pdf_read ({att.filename})]\n{res.output_text}")
            pre_read_done.add(f"pdf_read:{att.filename}")
            total_calls += 1
        elif "table_read" in allowed_set and (
            lower_name.endswith((".xlsx", ".csv", ".tsv"))
            or "spreadsheetml" in lower_mime
            or "csv" in lower_mime
        ):
            res = await execute_builtin_tool(
                db,
                user_id=user_id,
                skill_slug=tool_owner_slug["table_read"],
                tool_name="table_read",
                arguments={"filename": att.filename},
                attachments=attachments,
                allowed_tools=allowed_set,
            )
            collected_outputs.append(f"[工具 table_read ({att.filename})]\n{res.output_text}")
            pre_read_done.add(f"table_read:{att.filename}")
            total_calls += 1

    # Deterministic auto-fetch for URLs when web_fetch is allowed
    if "web_fetch" in allowed_set:
        urls = _URL_RE.findall(user_text or "")[:2]
        for url in urls:
            res = await execute_builtin_tool(
                db,
                user_id=user_id,
                skill_slug=tool_owner_slug["web_fetch"],
                tool_name="web_fetch",
                arguments={"url": url},
                attachments=attachments,
                allowed_tools=allowed_set,
            )
            collected_outputs.append(f"[工具 web_fetch ({url})]\n{res.output_text}")
            pre_read_done.add(f"web_fetch:{url}")
            total_calls += 1

    # Check if we need LLM planning for generative/export tools or follow-up tool calls
    if provider is None or not provider.api_key.strip():
        return SkillToolRunOutcome(
            context_text="\n\n".join(collected_outputs),
            artifacts=created_artifacts,
            tool_calls_count=total_calls,
        )

    # Skip planner if only read tools exist and they already ran on all attachments/URLs
    has_write_tool = bool(allowed_set & {"pdf_create", "table_export", "file_save_markdown"})
    if not has_write_tool and collected_outputs:
        return SkillToolRunOutcome(
            context_text="\n\n".join(collected_outputs),
            artifacts=created_artifacts,
            tool_calls_count=total_calls,
        )

    tools_schema_text = format_tool_schemas_for_planner(allowed_tools)
    recent_tail = ""
    if recent_messages:
        recent_tail = "\n".join(
            f"{'用户' if r == 'user' else 'Nomi'}: {c[:400]}" for r, c in recent_messages[-4:]
        )
    att_names = ", ".join(f"{a.filename}({a.mime_type})" for a in attachments) or "无"

    planner_system = f"""你是 Nomi 技能工具调度器。根据用户请求、已有读取结果与可用工具，决定是否需要调用工具完成文件读取、网页抓取或文件导出（PDF / Excel / CSV / Markdown）。

可用工具（仅可调用以下白名单工具）：
{tools_schema_text}

规则：
1. 如果无需调用任何工具（例如用户只是普通问答，或所需附件/网页已在下方「已执行工具结果」中读取完毕且用户并未要求导出新文件），请直接返回：{{"done": true, "calls": []}}。
2. 只有在用户明确要求生成/导出文件（如导出 PDF、生成 Excel/CSV、保存 Markdown 文档），或需要额外读取网页/附件时，才发起工具调用。
3. 严格返回 JSON 对象：
{{"done": false, "calls": [{{"tool": "pdf_create", "arguments": {{"filename": "...", "title": "...", "content_markdown": "..."}}}}]}}"""

    for _round in range(MAX_TOOL_ROUNDS):
        user_payload = (
            (f"## 最近对话\n{recent_tail}\n\n" if recent_tail else "")
            + f"## 本轮附件\n{att_names}\n\n"
            + f"## 用户消息\n{user_text}\n\n"
            + (
                "## 已执行工具结果\n" + "\n\n".join(collected_outputs)[-14000:]
                if collected_outputs
                else "## 已执行工具结果\n暂无"
            )
        )
        try:
            raw = await asyncio.wait_for(
                router.complete_chat(
                    provider,
                    [
                        {"role": "system", "content": planner_system},
                        {"role": "user", "content": user_payload},
                    ],
                    temperature=0.1,
                ),
                timeout=25.0,
            )
        except Exception as exc:
            logger.warning("Skill tool planner failed or timed out: %s", exc)
            break

        parsed = _extract_json_object(raw)
        if not parsed:
            break
        calls = parsed.get("calls")
        if parsed.get("done") or not isinstance(calls, list) or not calls:
            break

        executed_any = False
        for call in calls[:MAX_CALLS_PER_ROUND]:
            if not isinstance(call, dict):
                continue
            tool_name = str(call.get("tool") or "").strip()
            arguments = call.get("arguments")
            if not isinstance(arguments, dict):
                arguments = {}
            if tool_name not in allowed_set:
                continue

            # Deduplicate already pre-read calls
            dedup_key = f"{tool_name}:{arguments.get('filename') or arguments.get('url') or ''}"
            if dedup_key in pre_read_done:
                continue

            res = await execute_builtin_tool(
                db,
                user_id=user_id,
                skill_slug=tool_owner_slug.get(tool_name, activated[0].skill.slug),
                tool_name=tool_name,
                arguments=arguments,
                attachments=attachments,
                allowed_tools=allowed_set,
            )
            collected_outputs.append(f"[工具 {tool_name}]\n{res.output_text}")
            if res.artifact is not None:
                created_artifacts.append(res.artifact)
            total_calls += 1
            executed_any = True

        if not executed_any or created_artifacts:
            # Usually one generative round is sufficient once artifact is created
            break

    return SkillToolRunOutcome(
        context_text="\n\n".join(collected_outputs)[:22000],
        artifacts=created_artifacts,
        tool_calls_count=total_calls,
    )
