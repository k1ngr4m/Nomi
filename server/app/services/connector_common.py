from __future__ import annotations

import asyncio
import json
import re
from collections.abc import Awaitable, Callable, Iterable
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, TypeVar

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db.models import AppSetting

T = TypeVar("T")

_CODE_FENCE_RE = re.compile(r"```(?:json)?\s*([\s\S]*?)```", re.IGNORECASE)


def get_data_root() -> Path:
    """Resolve the persistent data directory from NOMI_DATABASE_URL consistently."""
    url = get_settings().database_url
    if url.startswith("sqlite+aiosqlite:///") and ":memory:" not in url:
        raw_path = url.replace("sqlite+aiosqlite:///", "", 1)
        db_path = Path(raw_path) if raw_path.startswith("/") else Path(raw_path).resolve()
        root = db_path.parent
    else:
        root = Path("./data").resolve()
    root.mkdir(parents=True, exist_ok=True)
    return root


def extract_json_value(raw: str, expected_type: type = dict) -> Any | None:
    """Extract the first valid JSON object or array using raw_decode instead of greedy regex.

    Handles markdown code fences and surrounding prose containing brackets/braces cleanly.
    """
    text = (raw or "").strip()
    if not text:
        return None

    decoder = json.JSONDecoder()
    candidates: list[str] = []
    for fence_match in _CODE_FENCE_RE.finditer(text):
        inner = fence_match.group(1).strip()
        if inner:
            candidates.append(inner)
    candidates.append(text)

    open_char = "{" if expected_type is dict else "["
    for candidate in candidates:
        try:
            direct = json.loads(candidate)
            if isinstance(direct, expected_type):
                return direct
        except Exception:
            pass

        idx = 0
        while True:
            pos = candidate.find(open_char, idx)
            if pos == -1:
                break
            try:
                value, _ = decoder.raw_decode(candidate, pos)
                if isinstance(value, expected_type):
                    return value
            except Exception:
                pass
            idx = pos + 1
    return None


def parse_iso_dt(raw: Any) -> datetime | None:
    if not raw or not isinstance(raw, str):
        return None
    try:
        dt = datetime.fromisoformat(raw)
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt
    except Exception:
        return None


def iso_dt(dt: datetime | None) -> str | None:
    if dt is None:
        return None
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.isoformat()


def truncate_text(text: str, limit: int = 3500) -> str:
    cleaned = (text or "").strip()
    if len(cleaned) <= limit:
        return cleaned
    return cleaned[:limit] + "\n...（输出过长已截断）"


async def load_app_setting_dict(
    db: AsyncSession, user_id: str, key: str
) -> dict[str, Any]:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == key,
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


async def save_app_setting_dict(
    db: AsyncSession, user_id: str, key: str, value: dict[str, Any]
) -> None:
    encoded = json.dumps(value, ensure_ascii=False)
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == key,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        db.add(AppSetting(user_id=user_id, key=key, value_json=encoded))
    else:
        row.value_json = encoded
    await db.commit()


# ============================================================================
# Unified Code-Level High-Risk Write / Send / Delete / Order Confirmation Guard
# ============================================================================

_CONFIRM_PHRASES = (
    "确认",
    "确定",
    "是的",
    "好的，执行",
    "帮我执行",
    "同意",
    "立刻",
    "马上下单",
    "直接下单",
    "确认下单",
    "确认发送",
    "确认删除",
    "确认兑换",
    "确认修改",
    "confirm",
)

_NEGATION_PHRASES = (
    "不要",
    "别",
    "先不",
    "暂不",
    "取消",
    "不直接",
    "不要直接",
    "别直接",
    "先看看",
    "只查",
)


def classify_high_risk_tool(
    tool_name: str,
    *,
    delete_keywords: Iterable[str] = ("delete", "remove", "drop", "clear", "purge", "trash"),
    send_keywords: Iterable[str] = ("send", "post_message", "reply", "broadcast", "mail.send", "message.send"),
    order_keywords: Iterable[str] = ("create-order", "create_order", "place-order", "redeem", "pay", "checkout"),
) -> str | None:
    """Return risk category ('delete' | 'send' | 'order') if a tool has irreversible external impact."""
    low = (tool_name or "").strip().lower()
    if any(kw in low for kw in order_keywords):
        return "order"
    if any(kw in low for kw in delete_keywords):
        return "delete"
    if any(kw in low for kw in send_keywords):
        return "send"
    return None


def is_high_risk_action_confirmed(
    category: str,
    user_text: str,
    recent_messages: list[tuple[str, str]] | None = None,
) -> bool:
    """Code-level safety guardrail: require explicit user intent/confirmation for
    destructive, financial, or externally visible actions (delete, send, order)."""
    text = (user_text or "").strip()
    low = text.lower()
    if not text:
        return False

    # Explicit refusal always blocks
    if any(neg in low for neg in _NEGATION_PHRASES):
        return False

    category_explicit_verbs = {
        "delete": ("确认删除", "确定删除", "帮我删掉", "帮我删除", "彻底删除"),
        "send": ("确认发送", "确定发送", "帮我发给", "发一条消息给", "发送邮件给", "回复邮件"),
        "order": ("确认下单", "确定下单", "直接下单", "马上下单", "确认兑换", "帮我下单", "帮我兑换"),
    }
    if any(verb in low for verb in category_explicit_verbs.get(category, ())):
        return True

    # Two-step confirmation: assistant asked for confirmation in the previous turn and user confirms now
    if recent_messages:
        for role, content in reversed(recent_messages[-2:]):
            if role == "assistant":
                prev_low = (content or "").lower()
                asked_confirm = any(
                    cue in prev_low for cue in ("确认", "是否继续", "是否执行", "是否发送", "是否删除", "是否下单")
                )
                if asked_confirm and len(text) <= 32 and any(p in low for p in _CONFIRM_PHRASES):
                    return True
                break

    return False


async def execute_concurrent_calls(
    items: list[T],
    runner: Callable[[T], Awaitable[Any]],
    *,
    max_concurrency: int = 3,
) -> list[Any]:
    """Execute validated per-round tool calls concurrently with bounded concurrency."""
    if len(items) <= 1:
        return [await runner(item) for item in items]
    sem = asyncio.Semaphore(max(1, max_concurrency))

    async def _run(item: T) -> Any:
        async with sem:
            return await runner(item)

    return list(await asyncio.gather(*(_run(item) for item in items)))
