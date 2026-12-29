"""iCost bookkeeping read-only sync, storage, on-demand Mac wake-up, and chat retrieval.

Architecture:
- A lightweight read-only Node.js syncer runs on the user's Mac (manual CLI + LaunchAgent),
  reading iCost's local Realm database in strictly read-only mode and pushing full
  normalized snapshots to ``POST /api/icost/sync``.
- While the Mac is online, the syncer long-polls ``GET /api/icost/sync-signal``.
  When the user asks a bookkeeping question in chat (from iPhone or Mac), Nomi can
  wake the Mac syncer for a quick freshness check (waiting up to ~3.5s) and seamlessly
  fall back to cloud-cached data if the Mac is offline.
- Per user preference, iCost data is ONLY injected into chat turns when relevant and
  is NOT injected into daily briefings.
"""

from __future__ import annotations

import asyncio
import json
import logging
import re
import time
from calendar import monthrange
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import datetime, timedelta, timezone
from decimal import Decimal, InvalidOperation
from typing import Any
from zoneinfo import ZoneInfo

from sqlalchemy import delete, select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import AppSetting, ICostRecord, User
from app.schemas import (
    ICostAccountItem,
    ICostBookItem,
    ICostBudgetItem,
    ICostCategorySummary,
    ICostRecordOut,
    ICostStateOut,
    ICostSyncNoopRequest,
    ICostSyncRequest,
    ICostSyncSignalOut,
)

logger = logging.getLogger(__name__)

ICOST_CONFIG_KEY = "icost_config"
ICOST_SNAPSHOT_KEY = "icost_snapshot"

AGENT_ONLINE_TTL_SECONDS = 65.0
ON_DEMAND_SYNC_WAIT_SECONDS = 3.5
ON_DEMAND_SYNC_COOLDOWN_SECONDS = 12.0

_ICOST_STRONG_KEYWORDS = (
    "icost",
    "记账",
    "账单",
    "账本",
    "对账",
    "花销",
    "花费",
    "开销",
    "消费",
    "支出",
    "收入",
    "收支",
    "工资",
    "薪资",
    "奖金",
    "花了多少",
    "花多少",
    "花了",
    "消费记录",
    "支出记录",
    "收入记录",
    "预算",
    "净资产",
    "总资产",
    "负债",
    "报销",
    "转账记录",
    "月度账单",
    "年度账单",
    "餐饮花了",
    "交通花了",
    "购物花了",
    "买菜花了",
    "房租",
    "水电费",
    "信用卡账单",
    "支付宝账单",
    "微信账单",
)

_ICOST_FOLLOWUP_HINTS = (
    "上个月",
    "这个月",
    "本月",
    "去年",
    "今年",
    "全年",
    "年度",
    "历年",
    "全部",
    "历史",
    "去年同期",
    "同比",
    "环比",
    "明细",
    "详情",
    "分类",
    "占比",
    "哪几笔",
    "最大",
    "最高",
    "前几",
    "按月",
    "按年",
    "对比",
    "再查",
    "查一下",
    "查询",
    "搜索",
    "找一下",
    "还有吗",
    "多少",
    "总计",
    "合计",
    "汇总",
)


@dataclass
class _UserSyncChannel:
    agent_last_seen: float = 0.0
    last_sync_or_check: float = 0.0
    sync_requested: bool = False
    request_reason: str = ""
    requested_at: datetime | None = None
    request_event: asyncio.Event = field(default_factory=asyncio.Event)
    completed_event: asyncio.Event = field(default_factory=asyncio.Event)


class _ICostSyncBroker:
    """In-memory per-user coordinator between chat turns and Mac syncer long-poll."""

    def __init__(self) -> None:
        self._channels: dict[str, _UserSyncChannel] = {}

    def _channel(self, user_id: str) -> _UserSyncChannel:
        ch = self._channels.get(user_id)
        if ch is None:
            ch = _UserSyncChannel()
            self._channels[user_id] = ch
        return ch

    def mark_agent_seen(self, user_id: str) -> None:
        self._channel(user_id).agent_last_seen = time.monotonic()

    def is_agent_online(self, user_id: str) -> bool:
        ch = self._channels.get(user_id)
        if ch is None or ch.agent_last_seen <= 0:
            return False
        return (time.monotonic() - ch.agent_last_seen) <= AGENT_ONLINE_TTL_SECONDS

    def notify_sync_finished(self, user_id: str) -> None:
        ch = self._channel(user_id)
        now = time.monotonic()
        ch.agent_last_seen = now
        ch.last_sync_or_check = now
        ch.sync_requested = False
        ch.request_reason = ""
        ch.requested_at = None
        ch.request_event.clear()
        ch.completed_event.set()

    async def wait_for_signal(
        self, user_id: str, timeout_seconds: float = 25.0
    ) -> ICostSyncSignalOut:
        ch = self._channel(user_id)
        ch.agent_last_seen = time.monotonic()
        clamped = max(1.0, min(float(timeout_seconds), 25.0))

        if not ch.sync_requested:
            try:
                await asyncio.wait_for(ch.request_event.wait(), timeout=clamped)
            except asyncio.TimeoutError:
                pass

        ch.agent_last_seen = time.monotonic()
        if ch.sync_requested:
            reason = ch.request_reason or "chat_query"
            req_at = ch.requested_at or datetime.now(timezone.utc)
            ch.sync_requested = False
            ch.request_reason = ""
            ch.request_event.clear()
            return ICostSyncSignalOut(
                sync_requested=True,
                reason=reason,
                requested_at=req_at,
                server_time=datetime.now(timezone.utc),
            )
        return ICostSyncSignalOut(
            sync_requested=False,
            reason="",
            requested_at=None,
            server_time=datetime.now(timezone.utc),
        )

    async def request_and_wait(
        self,
        user_id: str,
        reason: str = "chat_query",
        wait_seconds: float = ON_DEMAND_SYNC_WAIT_SECONDS,
        force: bool = False,
    ) -> bool:
        """Ask an online Mac syncer to check/sync right now; returns True if it responded."""
        if not self.is_agent_online(user_id):
            return False
        ch = self._channel(user_id)
        now = time.monotonic()
        if not force and (now - ch.last_sync_or_check) < ON_DEMAND_SYNC_COOLDOWN_SECONDS:
            return False

        ch.completed_event.clear()
        ch.sync_requested = True
        ch.request_reason = reason
        ch.requested_at = datetime.now(timezone.utc)
        ch.request_event.set()

        try:
            await asyncio.wait_for(ch.completed_event.wait(), timeout=wait_seconds)
            return True
        except asyncio.TimeoutError:
            return False


sync_broker = _ICostSyncBroker()


def _to_decimal(val: Any) -> Decimal:
    if val is None:
        return Decimal("0")
    s = str(val).strip()
    if not s:
        return Decimal("0")
    try:
        return Decimal(s)
    except InvalidOperation:
        return Decimal("0")


def _fmt_money(val: Decimal) -> str:
    return f"{val.quantize(Decimal('0.01'))}"


def _parse_iso_dt(raw: Any) -> datetime | None:
    if not raw or not isinstance(raw, str):
        return None
    try:
        dt = datetime.fromisoformat(raw.replace("Z", "+00:00"))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt
    except ValueError:
        return None


async def _get_setting(db: AsyncSession, user_id: str, key: str) -> dict[str, Any]:
    res = await db.execute(
        select(AppSetting).where(AppSetting.user_id == user_id, AppSetting.key == key)
    )
    row = res.scalar_one_or_none()
    if row is None or not row.value_json:
        return {}
    try:
        parsed = json.loads(row.value_json)
        return parsed if isinstance(parsed, dict) else {}
    except Exception:
        return {}


async def _set_setting(
    db: AsyncSession, user_id: str, key: str, value: dict[str, Any]
) -> None:
    res = await db.execute(
        select(AppSetting).where(AppSetting.user_id == user_id, AppSetting.key == key)
    )
    row = res.scalar_one_or_none()
    encoded = json.dumps(value, ensure_ascii=False)
    if row is None:
        db.add(AppSetting(user_id=user_id, key=key, value_json=encoded))
    else:
        row.value_json = encoded
    await db.commit()


def _month_bounds(year: int, month: int) -> tuple[str, str]:
    last_day = monthrange(year, month)[1]
    return f"{year:04d}-{month:02d}-01", f"{year:04d}-{month:02d}-{last_day:02d}"


def _prev_year_month(year: int, month: int) -> tuple[int, int]:
    if month == 1:
        return year - 1, 12
    return year, month - 1


def _effective_expense_amount(rec: ICostRecord) -> Decimal:
    """Compute effective expense amount (price - discount - refund, floored at 0)."""
    base = _to_decimal(rec.price_str)
    discount = _to_decimal(rec.discount_price)
    refund = _to_decimal(rec.refund_price)
    net = base - discount - refund
    return net if net > Decimal("0") else Decimal("0")


async def _build_state_out(
    db: AsyncSession,
    user_id: str,
    tz_name: str = "Asia/Shanghai",
    include_sync_token: bool = False,
) -> ICostStateOut:
    cfg = await _get_setting(db, user_id, ICOST_CONFIG_KEY)
    snap = await _get_setting(db, user_id, ICOST_SNAPSHOT_KEY)

    is_enabled = bool(cfg.get("is_enabled", False))
    synced_at = _parse_iso_dt(snap.get("synced_at"))
    last_checked_at = _parse_iso_dt(snap.get("last_checked_at")) or synced_at

    books_raw = snap.get("books") or []
    accounts_raw = snap.get("accounts") or []
    categories_raw = snap.get("categories") or []

    books: list[ICostBookItem] = []
    for item in books_raw:
        if isinstance(item, dict):
            try:
                books.append(ICostBookItem(**item))
            except Exception:
                continue

    net_assets = Decimal("0")
    for acc in accounts_raw:
        if isinstance(acc, dict) and not acc.get("is_archived") and not acc.get("is_no_count"):
            net_assets += _to_decimal(acc.get("price"))

    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc
    now_local = datetime.now(tz)
    cur_ym = now_local.strftime("%Y-%m")
    py, pm = _prev_year_month(now_local.year, now_local.month)
    prev_ym = f"{py:04d}-{pm:02d}"

    res = await db.execute(
        select(ICostRecord)
        .where(ICostRecord.user_id == user_id)
        .order_by(ICostRecord.timestamp_ms.desc())
    )
    records = list(res.scalars().all())
    record_count = len(records)

    cur_exp = Decimal("0")
    cur_inc = Decimal("0")
    prev_exp = Decimal("0")
    prev_inc = Decimal("0")
    cur_cat_totals: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    cur_cat_counts: dict[str, int] = defaultdict(int)

    for rec in records:
        if rec.no_count:
            continue
        is_exp = rec.record_type in ("expense", "expense_claim")
        is_inc = rec.record_type == "income"
        if rec.year_month == cur_ym:
            if is_exp:
                amt = _effective_expense_amount(rec)
                cur_exp += amt
                cat = rec.category_title or "未分类"
                cur_cat_totals[cat] += amt
                cur_cat_counts[cat] += 1
            elif is_inc:
                cur_inc += _to_decimal(rec.price_str)
        elif rec.year_month == prev_ym:
            if is_exp:
                prev_exp += _effective_expense_amount(rec)
            elif is_inc:
                prev_inc += _to_decimal(rec.price_str)

    top_categories: list[ICostCategorySummary] = []
    for cat, total in sorted(cur_cat_totals.items(), key=lambda x: x[1], reverse=True)[:6]:
        share = float((total / cur_exp * Decimal("100")).quantize(Decimal("0.1"))) if cur_exp > 0 else 0.0
        top_categories.append(
            ICostCategorySummary(
                category_title=cat,
                total_amount=_fmt_money(total),
                record_count=cur_cat_counts[cat],
                share_pct=share,
            )
        )

    date_start = ""
    date_end = ""
    if records:
        newest = records[0].occurred_at
        oldest = records[-1].occurred_at
        if oldest.tzinfo is None:
            oldest = oldest.replace(tzinfo=timezone.utc)
        if newest.tzinfo is None:
            newest = newest.replace(tzinfo=timezone.utc)
        date_start = oldest.astimezone(tz).strftime("%Y-%m-%d")
        date_end = newest.astimezone(tz).strftime("%Y-%m-%d")

    recent_out: list[ICostRecordOut] = []
    for rec in records[:10]:
        try:
            tags = json.loads(rec.tags_json or "[]")
            if not isinstance(tags, list):
                tags = []
        except Exception:
            tags = []
        recent_out.append(
            ICostRecordOut(
                p_key=rec.p_key,
                record_type=rec.record_type,
                price=rec.price_str,
                currency=rec.currency,
                category_title=rec.category_title,
                remark=rec.remark,
                account_name=rec.account_name or rec.from_account_name,
                book_title=rec.book_title,
                tags=[str(t) for t in tags],
                occurred_at=rec.occurred_at,
            )
        )

    sync_token = ""
    if include_sync_token:
        user_res = await db.execute(select(User).where(User.id == user_id))
        user_row = user_res.scalar_one_or_none()
        if user_row is not None:
            sync_token = user_row.shortcut_token or ""

    has_data = record_count > 0 or bool(books) or bool(accounts_raw)

    return ICostStateOut(
        is_enabled=is_enabled,
        has_data=has_data,
        agent_online=sync_broker.is_agent_online(user_id),
        synced_at=synced_at,
        last_checked_at=last_checked_at,
        device_name=str(snap.get("device_name") or ""),
        icost_version=str(snap.get("icost_version") or ""),
        record_count=record_count,
        book_count=len(books),
        account_count=len(accounts_raw),
        category_count=len(categories_raw),
        date_range_start=date_start,
        date_range_end=date_end,
        current_month_label=f"{now_local.year}年{now_local.month}月",
        current_month_expense=_fmt_money(cur_exp),
        current_month_income=_fmt_money(cur_inc),
        last_month_expense=_fmt_money(prev_exp),
        last_month_income=_fmt_money(prev_inc),
        net_assets=_fmt_money(net_assets),
        books=books,
        top_categories_current_month=top_categories,
        recent_records=recent_out,
        sync_token=sync_token,
    )


async def get_icost_state(
    db: AsyncSession,
    user_id: str,
    tz_name: str = "Asia/Shanghai",
    include_sync_token: bool = False,
) -> ICostStateOut:
    return await _build_state_out(
        db, user_id=user_id, tz_name=tz_name, include_sync_token=include_sync_token
    )


async def set_icost_enabled(
    db: AsyncSession,
    user_id: str,
    is_enabled: bool,
    tz_name: str = "Asia/Shanghai",
) -> ICostStateOut:
    cfg = await _get_setting(db, user_id, ICOST_CONFIG_KEY)
    cfg["is_enabled"] = bool(is_enabled)
    cfg["updated_at"] = datetime.now(timezone.utc).isoformat()
    await _set_setting(db, user_id, ICOST_CONFIG_KEY, cfg)
    return await _build_state_out(
        db, user_id=user_id, tz_name=tz_name, include_sync_token=True
    )


_icost_sync_locks: dict[str, asyncio.Lock] = {}


def _get_icost_sync_lock(user_id: str) -> asyncio.Lock:
    if len(_icost_sync_locks) > 512:
        for uid in list(_icost_sync_locks.keys()):
            if not _icost_sync_locks[uid].locked():
                _icost_sync_locks.pop(uid, None)
    lock = _icost_sync_locks.get(user_id)
    if lock is None:
        lock = asyncio.Lock()
        _icost_sync_locks[user_id] = lock
    return lock


async def sync_icost_snapshot(
    db: AsyncSession,
    user_id: str,
    payload: ICostSyncRequest,
) -> ICostStateOut:
    async with _get_icost_sync_lock(user_id):
        return await _sync_icost_snapshot_locked(db, user_id, payload)


async def _sync_icost_snapshot_locked(
    db: AsyncSession,
    user_id: str,
    payload: ICostSyncRequest,
) -> ICostStateOut:
    now_utc = payload.synced_at or datetime.now(timezone.utc)
    if now_utc.tzinfo is None:
        now_utc = now_utc.replace(tzinfo=timezone.utc)

    try:
        tz = ZoneInfo(payload.timezone or "Asia/Shanghai")
    except Exception:
        tz = timezone.utc

    # Auto-enable on first successful sync if never explicitly configured
    cfg = await _get_setting(db, user_id, ICOST_CONFIG_KEY)
    if "is_enabled" not in cfg:
        cfg["is_enabled"] = True
        cfg["updated_at"] = now_utc.isoformat()
        await _set_setting(db, user_id, ICOST_CONFIG_KEY, cfg)

    # Guard against accidental cloud wipe if local Realm reader glitches and sends empty records
    if not payload.records:
        existing_probe = await db.execute(
            select(ICostRecord.id).where(ICostRecord.user_id == user_id).limit(1)
        )
        if existing_probe.scalar_one_or_none() is not None:
            logger.warning(
                "Ignored empty iCost snapshot for user %s to protect existing cloud records",
                user_id,
            )
            sync_broker.notify_sync_finished(user_id)
            return await _build_state_out(
                db,
                user_id=user_id,
                tz_name=payload.timezone or "Asia/Shanghai",
                include_sync_token=False,
            )

    # Full-replace normalized records inside one transaction for consistency
    await db.execute(delete(ICostRecord).where(ICostRecord.user_id == user_id))

    seen_pkeys: set[str] = set()
    rows_to_add: list[ICostRecord] = []
    for item in payload.records:
        if item.p_key in seen_pkeys:
            continue
        seen_pkeys.add(item.p_key)

        ts_ms = int(item.timestamp_ms or 0)
        if ts_ms > 0:
            occurred = datetime.fromtimestamp(ts_ms / 1000.0, tz=timezone.utc)
        else:
            occurred = now_utc
        ym = occurred.astimezone(tz).strftime("%Y-%m")
        amt_dec = _to_decimal(item.price)

        rows_to_add.append(
            ICostRecord(
                user_id=user_id,
                p_key=item.p_key,
                record_type=item.record_type or "expense",
                price_str=str(amt_dec),
                amount=float(amt_dec),
                currency=(item.currency or "CNY")[:16],
                category_pkey=item.category_pkey or "",
                category_title=item.category_title or "",
                parent_category_title=item.parent_category_title or "",
                remark=item.remark or "",
                account_id=item.account_id or "",
                account_name=item.account_name or "",
                from_account_name=item.from_account_name or "",
                to_account_name=item.to_account_name or "",
                book_pkey=item.book_pkey or "",
                book_title=item.book_title or "默认账本",
                tags_json=json.dumps(item.tags or [], ensure_ascii=False),
                timestamp_ms=ts_ms,
                occurred_at=occurred,
                year_month=ym,
                claim_status=int(item.claim_status or 0),
                no_count=bool(item.no_count),
                no_budget=bool(item.no_budget),
                discount_price=str(_to_decimal(item.discount_price)),
                refund_price=str(_to_decimal(item.refund_price)),
                fee_price=str(_to_decimal(item.fee_price)),
                synced_at=now_utc,
            )
        )

    if rows_to_add:
        db.add_all(rows_to_add)

    snapshot_meta = {
        "synced_at": now_utc.isoformat(),
        "last_checked_at": now_utc.isoformat(),
        "device_name": payload.device_name,
        "icost_version": payload.icost_version,
        "db_mtime_ms": payload.db_mtime_ms,
        "db_size_bytes": payload.db_size_bytes,
        "timezone": payload.timezone or "Asia/Shanghai",
        "books": [b.model_dump() for b in payload.books],
        "accounts": [a.model_dump() for a in payload.accounts],
        "categories": [c.model_dump() for c in payload.categories],
        "budgets": [b.model_dump() for b in payload.budgets],
    }
    await _set_setting(db, user_id, ICOST_SNAPSHOT_KEY, snapshot_meta)
    sync_broker.notify_sync_finished(user_id)

    from app.services.memory_synthesis_service import schedule_background_source_synthesis

    schedule_background_source_synthesis(user_id, "finance-and-lifestyle")

    return await _build_state_out(
        db,
        user_id=user_id,
        tz_name=payload.timezone or "Asia/Shanghai",
        include_sync_token=False,
    )


async def record_icost_sync_noop(
    db: AsyncSession,
    user_id: str,
    payload: ICostSyncNoopRequest,
) -> dict[str, Any]:
    now_utc = datetime.now(timezone.utc)
    snap = await _get_setting(db, user_id, ICOST_SNAPSHOT_KEY)
    snap["last_checked_at"] = now_utc.isoformat()
    if payload.device_name:
        snap["device_name"] = payload.device_name
    if payload.icost_version:
        snap["icost_version"] = payload.icost_version
    await _set_setting(db, user_id, ICOST_SNAPSHOT_KEY, snap)
    sync_broker.notify_sync_finished(user_id)
    return {"ok": True, "checked_at": now_utc.isoformat()}


async def clear_icost_data(
    db: AsyncSession,
    user_id: str,
    tz_name: str = "Asia/Shanghai",
) -> ICostStateOut:
    await db.execute(delete(ICostRecord).where(ICostRecord.user_id == user_id))
    await db.execute(
        delete(AppSetting).where(
            AppSetting.user_id == user_id, AppSetting.key == ICOST_SNAPSHOT_KEY
        )
    )
    await db.commit()
    return await _build_state_out(
        db, user_id=user_id, tz_name=tz_name, include_sync_token=True
    )


# ---------------------------------------------------------------------------
# Chat intent detection & deterministic query + aggregation
# ---------------------------------------------------------------------------


def is_icost_query(
    user_text: str,
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_icost: bool = False,
) -> bool:
    text = (user_text or "").strip().lower()
    if not text:
        return False
    if any(kw in text for kw in _ICOST_STRONG_KEYWORDS):
        return True
    # Pattern like "3月花了多少", "上个月花了几块", "今年买了什么"
    if re.search(r"(花了|花销|花费|支出|消费|收入|账单|开销)", text):
        return True
    if "多少钱" in text and not re.search(
        r"(麦当劳|汉堡|套餐|打车|滴滴|机票|高铁|火车|地铁|公交|门票|酒店|房价|股价|汇率|iphone|macbook|官方|原价)",
        text,
    ):
        return True
    if last_turn_used_icost and any(h in text for h in _ICOST_FOLLOWUP_HINTS):
        return True
    if recent_messages:
        for role, content in recent_messages[-2:]:
            if role == "user" and any(kw in (content or "").lower() for kw in _ICOST_STRONG_KEYWORDS):
                if any(h in text for h in _ICOST_FOLLOWUP_HINTS):
                    return True
    return False


def _resolve_query_period_explicit(
    user_text: str, now_local: datetime
) -> tuple[str, str, str] | None:
    """Return (label, start_date_YYYYMMDD, end_date_YYYYMMDD) only if explicitly mentioned."""
    text = user_text or ""

    # Explicit YYYY年M月
    m_ym = re.search(r"(20\d{2})\s*[年\-/\.]\s*(\d{1,2})\s*月?", text)
    if m_ym:
        y, mo = int(m_ym.group(1)), int(m_ym.group(2))
        if 1 <= mo <= 12:
            s, e = _month_bounds(y, mo)
            return f"{y}年{mo}月", s, e

    # Explicit YYYY年
    m_y = re.search(r"(20\d{2})\s*年(?!\s*\d{1,2}\s*月)", text)
    if m_y:
        y = int(m_y.group(1))
        return f"{y}年全年", f"{y:04d}-01-01", f"{y:04d}-12-31"

    # Explicit N月 (assume current year, or previous year if N > current month)
    m_mo = re.search(r"(?<!\d)(\d{1,2})\s*月(?:份)?", text)
    if m_mo:
        mo = int(m_mo.group(1))
        if 1 <= mo <= 12:
            y = now_local.year if mo <= now_local.month else now_local.year - 1
            s, e = _month_bounds(y, mo)
            return f"{y}年{mo}月", s, e

    if "上个月" in text or "上月" in text:
        py, pm = _prev_year_month(now_local.year, now_local.month)
        s, e = _month_bounds(py, pm)
        return f"{py}年{pm}月（上月）", s, e

    if "这个月" in text or "本月" in text or "当月" in text:
        s, e = _month_bounds(now_local.year, now_local.month)
        return f"{now_local.year}年{now_local.month}月（本月）", s, e

    if "去年" in text:
        y = now_local.year - 1
        return f"{y}年（去年）", f"{y:04d}-01-01", f"{y:04d}-12-31"

    if "今年" in text or "全年" in text or "年度" in text or "一整年" in text:
        y = now_local.year
        return f"{y}年（今年至今）", f"{y:04d}-01-01", now_local.strftime("%Y-%m-%d")

    if "上周" in text:
        monday_this_week = now_local.date() - timedelta(days=now_local.weekday())
        start_d = monday_this_week - timedelta(days=7)
        end_d = monday_this_week - timedelta(days=1)
        return f"上周（{start_d} ~ {end_d}）", start_d.isoformat(), end_d.isoformat()

    if "本周" in text or "这周" in text:
        start_d = now_local.date() - timedelta(days=now_local.weekday())
        end_d = now_local.date()
        return f"本周（{start_d} ~ {end_d}）", start_d.isoformat(), end_d.isoformat()

    if "最近7天" in text or "近7天" in text or "最近一周" in text or "近一周" in text:
        start_d = now_local.date() - timedelta(days=6)
        end_d = now_local.date()
        return f"近7天（{start_d} ~ {end_d}）", start_d.isoformat(), end_d.isoformat()

    if "最近30天" in text or "近30天" in text or "近一个月" in text:
        start_d = now_local.date() - timedelta(days=29)
        end_d = now_local.date()
        return f"近30天（{start_d} ~ {end_d}）", start_d.isoformat(), end_d.isoformat()

    if "全部" in text or "所有" in text or "历史" in text or "历年" in text:
        return "全部历史", "1970-01-01", "2099-12-31"

    return None


def _resolve_query_period(
    user_text: str,
    now_local: datetime,
    recent_messages: list[tuple[str, str]] | None = None,
    has_specific_filter: bool = False,
) -> tuple[str, str, str]:
    """Return (label, start_date_YYYYMMDD, end_date_YYYYMMDD)."""
    explicit = _resolve_query_period_explicit(user_text, now_local)
    if explicit is not None:
        return explicit

    # Inherit period from recent user turns if this is a follow-up (e.g. asking about a category after asking about 全年)
    if recent_messages:
        for role, content in reversed(recent_messages[-4:]):
            if role == "user":
                inherited = _resolve_query_period_explicit(content, now_local)
                if inherited is not None:
                    return inherited

    # When user searches a specific category/account/keyword without specifying a month, default to current year
    if has_specific_filter or any(k in (user_text or "") for k in ("搜索", "搜一下", "找一下")):
        y = now_local.year
        return f"{y}年（今年至今）", f"{y:04d}-01-01", now_local.strftime("%Y-%m-%d")

    # Default: current month
    s, e = _month_bounds(now_local.year, now_local.month)
    return f"{now_local.year}年{now_local.month}月（本月）", s, e


def _match_categories_or_keywords(
    user_text: str,
    known_categories: list[str],
    known_accounts: list[str],
    known_books: list[str],
) -> tuple[list[str], list[str], list[str], list[str]]:
    text = (user_text or "").strip()
    lower = text.lower()

    matched_cats = [c for c in known_categories if c and len(c) >= 2 and c.lower() in lower]
    matched_accs = [a for a in known_accounts if a and len(a) >= 2 and a.lower() in lower]
    matched_books = [b for b in known_books if b and len(b) >= 2 and b.lower() in lower]

    # Extract quoted or specific merchant/item tokens for remark search if user asks "查一下/买了/关于"
    extra_keywords: list[str] = []
    for m in re.findall(r"[「『\"“]([^」』\"”]{1,24})[」』\"”]", text):
        if m.strip():
            extra_keywords.append(m.strip())
    return matched_cats, matched_accs, matched_books, extra_keywords


async def fetch_icost_context_for_chat(
    db: AsyncSession,
    user_id: str,
    user_text: str,
    now_local: datetime,
    tz_name: str = "Asia/Shanghai",
    recent_messages: list[tuple[str, str]] | None = None,
    last_turn_used_icost: bool = False,
) -> tuple[str, bool]:
    """Return (formatted_context_for_prompt, icost_used)."""
    if not is_icost_query(
        user_text, recent_messages=recent_messages, last_turn_used_icost=last_turn_used_icost
    ):
        return "", False

    cfg = await _get_setting(db, user_id, ICOST_CONFIG_KEY)
    if not cfg.get("is_enabled", False):
        return "", False

    # On-demand Mac sync wake-up if Mac agent is online (0ms if offline, <=3.5s if online)
    freshly_synced = await sync_broker.request_and_wait(
        user_id=user_id,
        reason="chat_query",
        wait_seconds=ON_DEMAND_SYNC_WAIT_SECONDS,
        force=False,
    )

    snap = await _get_setting(db, user_id, ICOST_SNAPSHOT_KEY)
    res = await db.execute(
        select(ICostRecord)
        .where(ICostRecord.user_id == user_id)
        .order_by(ICostRecord.timestamp_ms.desc())
    )
    all_records = list(res.scalars().all())
    if not all_records and not snap:
        return (
            "用户已启用 iCost 记账集成，但尚未收到来自 Mac 同步器的账单数据。"
            "请提醒用户在 Mac 上运行 iCost 只读同步工具完成首次同步。"
        ), True

    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc

    synced_at = _parse_iso_dt(snap.get("synced_at"))
    synced_label = (
        synced_at.astimezone(tz).strftime("%Y-%m-%d %H:%M") if synced_at else "未知"
    )
    sync_status_note = (
        "刚刚已在对话触发时完成实时校验/同步"
        if freshly_synced
        else (
            "Mac 同步器当前在线"
            if sync_broker.is_agent_online(user_id)
            else "Mac 同步器当前离线，以下为云端缓存快照"
        )
    )

    known_cats = sorted({r.category_title for r in all_records if r.category_title})
    known_accs = sorted(
        {r.account_name for r in all_records if r.account_name}
        | {
            str(a.get("account_name") or "")
            for a in (snap.get("accounts") or [])
            if isinstance(a, dict) and a.get("account_name")
        }
    )
    known_books = sorted({r.book_title for r in all_records if r.book_title})

    matched_cats, matched_accs, matched_books, extra_keywords = _match_categories_or_keywords(
        user_text, known_cats, known_accs, known_books
    )
    has_filter = bool(matched_cats or matched_accs or matched_books or extra_keywords)
    period_label, start_str, end_str = _resolve_query_period(
        user_text,
        now_local,
        recent_messages=recent_messages,
        has_specific_filter=has_filter,
    )

    # Filter records for the target period
    def _local_date_str(rec: ICostRecord) -> str:
        dt = rec.occurred_at
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
        return dt.astimezone(tz).strftime("%Y-%m-%d")

    def _apply_entity_filters(rows: list[ICostRecord]) -> tuple[list[ICostRecord], list[str]]:
        out = rows
        notes: list[str] = []
        if matched_books:
            out = [r for r in out if r.book_title in matched_books]
            notes.append(f"账本={','.join(matched_books)}")
        if matched_cats:
            out = [
                r
                for r in out
                if r.category_title in matched_cats or r.parent_category_title in matched_cats
            ]
            notes.append(f"分类={','.join(matched_cats)}")
        if matched_accs:
            out = [
                r
                for r in out
                if r.account_name in matched_accs
                or r.from_account_name in matched_accs
                or r.to_account_name in matched_accs
            ]
            notes.append(f"账户={','.join(matched_accs)}")
        if extra_keywords:
            out = [
                r
                for r in out
                if any(
                    kw.lower() in (r.remark or "").lower()
                    or kw.lower() in (r.category_title or "").lower()
                    for kw in extra_keywords
                )
            ]
            notes.append(f"关键词={','.join(extra_keywords)}")
        return out, notes

    period_records = [r for r in all_records if start_str <= _local_date_str(r) <= end_str]
    filtered_records, filter_notes = _apply_entity_filters(period_records)

    # If a filtered search has 0 hits in the selected period, automatically broaden to full history
    broadened_note = ""
    if has_filter and not filtered_records:
        all_filtered, _ = _apply_entity_filters(all_records)
        if all_filtered:
            filtered_records = all_filtered
            broadened_note = f"（原区间【{period_label}】无匹配记录，已自动扩展为全部历史检索）"
            period_label = "全部历史"

    # Compute exact Decimal aggregates for filtered_records
    exp_total = Decimal("0")
    inc_total = Decimal("0")
    exp_count = 0
    inc_count = 0
    cat_exp: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    cat_exp_cnt: dict[str, int] = defaultdict(int)
    cat_inc: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    cat_inc_cnt: dict[str, int] = defaultdict(int)
    monthly_exp: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    monthly_inc: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))

    for rec in filtered_records:
        if rec.no_count:
            continue
        if rec.record_type in ("expense", "expense_claim"):
            amt = _effective_expense_amount(rec)
            exp_total += amt
            exp_count += 1
            cat = rec.category_title or "未分类"
            cat_exp[cat] += amt
            cat_exp_cnt[cat] += 1
            monthly_exp[rec.year_month] += amt
        elif rec.record_type == "income":
            amt = _to_decimal(rec.price_str)
            inc_total += amt
            inc_count += 1
            cat = rec.category_title or "未分类"
            cat_inc[cat] += amt
            cat_inc_cnt[cat] += 1
            monthly_inc[rec.year_month] += amt

    # Always-on global baseline: current month, last month, current year YTD, and yearly totals
    cur_ym = now_local.strftime("%Y-%m")
    cur_year_prefix = f"{now_local.year:04d}-"
    py, pm = _prev_year_month(now_local.year, now_local.month)
    prev_ym = f"{py:04d}-{pm:02d}"

    base_cur_exp = Decimal("0")
    base_cur_inc = Decimal("0")
    base_prev_exp = Decimal("0")
    base_prev_inc = Decimal("0")
    yearly_exp: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    yearly_inc: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    ytd_inc_cats: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    ytd_inc_cnt: dict[str, int] = defaultdict(int)
    ytd_exp_cats: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    ytd_exp_cnt: dict[str, int] = defaultdict(int)

    for rec in all_records:
        if rec.no_count:
            continue
        yr = rec.year_month[:4] if len(rec.year_month) >= 4 else ""
        if rec.record_type in ("expense", "expense_claim"):
            amt = _effective_expense_amount(rec)
            if yr:
                yearly_exp[yr] += amt
            if rec.year_month == cur_ym:
                base_cur_exp += amt
            elif rec.year_month == prev_ym:
                base_prev_exp += amt
            if rec.year_month.startswith(cur_year_prefix):
                c = rec.category_title or "未分类"
                ytd_exp_cats[c] += amt
                ytd_exp_cnt[c] += 1
        elif rec.record_type == "income":
            amt = _to_decimal(rec.price_str)
            if yr:
                yearly_inc[yr] += amt
            if rec.year_month == cur_ym:
                base_cur_inc += amt
            elif rec.year_month == prev_ym:
                base_prev_inc += amt
            if rec.year_month.startswith(cur_year_prefix):
                c = rec.category_title or "未分类"
                ytd_inc_cats[c] += amt
                ytd_inc_cnt[c] += 1

    all_years = sorted(set(yearly_exp.keys()) | set(yearly_inc.keys()))
    yearly_summary = " | ".join(
        f"{yr}年: 支¥{_fmt_money(yearly_exp[yr])}/收¥{_fmt_money(yearly_inc[yr])}"
        for yr in all_years[-6:]
    )

    lines: list[str] = [
        f"- 数据状态：共 {len(all_records)} 条全量历史记录，上次同步时间 {synced_label}（{sync_status_note}）。",
        f"- 近期基准：本月({cur_ym}) 支出 ¥{_fmt_money(base_cur_exp)} / 收入 ¥{_fmt_money(base_cur_inc)}；上月({prev_ym}) 支出 ¥{_fmt_money(base_prev_exp)} / 收入 ¥{_fmt_money(base_prev_inc)}。",
    ]
    if yearly_summary:
        lines.append(f"- 历年收支总览（已同步全量数据）：{yearly_summary}。")

    if ytd_inc_cats:
        ytd_inc_total = sum(ytd_inc_cats.values(), Decimal("0"))
        inc_top = sorted(ytd_inc_cats.items(), key=lambda x: x[1], reverse=True)[:10]
        lines.append(
            f"- {now_local.year}年全年收入分类汇总（共 ¥{_fmt_money(ytd_inc_total)}）："
            + "；".join(f"{c} ¥{_fmt_money(a)}({ytd_inc_cnt[c]}笔)" for c, a in inc_top)
        )
    if ytd_exp_cats:
        ytd_exp_total = sum(ytd_exp_cats.values(), Decimal("0"))
        exp_top = sorted(ytd_exp_cats.items(), key=lambda x: x[1], reverse=True)[:10]
        lines.append(
            f"- {now_local.year}年全年支出分类 Top10（共 ¥{_fmt_money(ytd_exp_total)}）："
            + "；".join(f"{c} ¥{_fmt_money(a)}({ytd_exp_cnt[c]}笔)" for c, a in exp_top)
        )

    filter_desc = f"（筛选：{'; '.join(filter_notes)}）" if filter_notes else ""
    lines.append(
        f"- 本次查询区间【{period_label}】{filter_desc}{broadened_note}：总支出 ¥{_fmt_money(exp_total)}（{exp_count} 笔），总收入 ¥{_fmt_money(inc_total)}（{inc_count} 笔），结余 ¥{_fmt_money(inc_total - exp_total)}。"
    )

    if cat_exp:
        top_cats = sorted(cat_exp.items(), key=lambda x: x[1], reverse=True)[:12]
        cat_parts = []
        for c_name, c_amt in top_cats:
            pct = (
                f"{(c_amt / exp_total * Decimal('100')).quantize(Decimal('0.1'))}%"
                if exp_total > 0
                else "0%"
            )
            cat_parts.append(f"{c_name} ¥{_fmt_money(c_amt)}({cat_exp_cnt[c_name]}笔, {pct})")
        lines.append("- 区间支出分类排行：" + "；".join(cat_parts))

    if cat_inc:
        top_inc_cats = sorted(cat_inc.items(), key=lambda x: x[1], reverse=True)[:12]
        inc_parts = []
        for c_name, c_amt in top_inc_cats:
            pct = (
                f"{(c_amt / inc_total * Decimal('100')).quantize(Decimal('0.1'))}%"
                if inc_total > 0
                else "0%"
            )
            inc_parts.append(f"{c_name} ¥{_fmt_money(c_amt)}({cat_inc_cnt[c_name]}笔, {pct})")
        lines.append("- 区间收入分类排行：" + "；".join(inc_parts))

    if len(monthly_exp) > 1 or len(monthly_inc) > 1:
        all_yms = sorted(set(monthly_exp.keys()) | set(monthly_inc.keys()))
        m_parts = [
            f"{ym}: 支¥{_fmt_money(monthly_exp[ym])}/收¥{_fmt_money(monthly_inc[ym])}"
            for ym in all_yms[-12:]
        ]
        lines.append("- 按月趋势：" + " | ".join(m_parts))

    # Include accounts/assets summary when asked about assets/accounts/net worth
    accounts_raw = snap.get("accounts") or []
    if accounts_raw and any(
        k in user_text for k in ("资产", "账户", "余额", "净资产", "负债", "银行卡", "信用卡", "微信", "支付宝")
    ):
        net_assets = Decimal("0")
        acc_parts: list[str] = []
        for acc in accounts_raw:
            if not isinstance(acc, dict) or acc.get("is_archived"):
                continue
            price_dec = _to_decimal(acc.get("price"))
            if not acc.get("is_no_count"):
                net_assets += price_dec
            if price_dec != 0 or not acc.get("is_hidden"):
                acc_parts.append(f"{acc.get('account_name')}: ¥{_fmt_money(price_dec)}")
        lines.append(f"- 资产概览（净资产 ¥{_fmt_money(net_assets)}）：" + "；".join(acc_parts[:15]))

    # Include budgets if present and asked
    budgets_raw = snap.get("budgets") or []
    if budgets_raw and "预算" in user_text:
        b_parts = [
            f"{b.get('title') or '总预算'}: ¥{b.get('amount')}({b.get('period') or 'month'})"
            for b in budgets_raw[:10]
            if isinstance(b, dict)
        ]
        if b_parts:
            lines.append("- 预算设置：" + "；".join(b_parts))

    # Top large expenses in the queried range
    expense_rows = [
        r for r in filtered_records if r.record_type in ("expense", "expense_claim") and not r.no_count
    ]
    if expense_rows:
        top_large = sorted(expense_rows, key=lambda r: _effective_expense_amount(r), reverse=True)[:8]
        lines.append("- 区间最大额支出：")
        for r in top_large:
            d_str = _local_date_str(r)
            remark_part = f" · {r.remark.strip()[:40]}" if (r.remark or "").strip() else ""
            acc_part = f" [{r.account_name}]" if r.account_name else ""
            lines.append(
                f"  * {d_str} | {r.category_title or '未分类'} | ¥{_fmt_money(_effective_expense_amount(r))}{acc_part}{remark_part}"
            )

    # Recent matching records (up to 25)
    if filtered_records:
        lines.append(f"- 区间最新明细（展示前 {min(25, len(filtered_records))} / {len(filtered_records)} 笔）：")
        for r in filtered_records[:25]:
            d_str = _local_date_str(r)
            sign = "-" if r.record_type in ("expense", "expense_claim") else ("+" if r.record_type == "income" else "⇄")
            remark_part = f" · {r.remark.strip()[:40]}" if (r.remark or "").strip() else ""
            acc_part = f" [{r.account_name}]" if r.account_name else ""
            lines.append(
                f"  * {d_str} | {sign}¥{r.price_str} | {r.category_title or r.record_type}{acc_part}{remark_part}"
            )

    return "\n".join(lines), True
