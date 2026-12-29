"""Multi-source Living Memory synthesis engine for Nomi.

Architecture:
1. Stage A — Deterministic Fact Extractors (zero hallucination, privacy-sanitized):
   Reads local DB tables / AppSetting snapshots across 6 sources:
   - ``calendar-and-reminders`` (SyncedEvent + calendar_structure_meta)
   - ``health-and-rhythm`` (apple_health_snapshot)
   - ``finance-and-lifestyle`` (ICostRecord + icost_snapshot, strictly sanitized)
   - ``email-and-work`` (EmailAccount + SyncedEmail, OTP/sensitive content filtered)
   - ``devices-and-footprints`` (UserDevice + LocationSnapshot + connected ecosystem)
   - ``work-tools`` (WeCom + Tencent Docs + work chat memories)
2. Stage B — Per-Source Deep Analysis Docs (``memory_kind="source_doc"``):
   Hashes the deterministic fact bundle with SHA-256 (``data_fingerprint``). Skips LLM
   calls when unchanged unless ``force=True``. Falls back to clean deterministic Markdown
   when no LLM provider is configured.
3. Stage C — Master Living Profile (``memory_kind="profile"``, ``doc_slug="profile"``):
   Synthesizes all Layer 1 source docs + high-importance chat notes into one warm,
   cross-referenced portrait ("关于 {user_name}") pinned in every chat turn.
"""

from __future__ import annotations

import asyncio
import hashlib
import json
import logging
import re
from collections import Counter, defaultdict
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from decimal import Decimal
from typing import Any
from zoneinfo import ZoneInfo

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.database import get_session_factory
from app.db.models import (
    AppSetting,
    EmailAccount,
    ICostRecord,
    LocationSnapshot,
    MemoryItem,
    SyncedEmail,
    SyncedEvent,
    User,
    UserDevice,
)
from app.llm.prompts import (
    build_profile_synthesis_prompt,
    build_source_memory_synthesis_prompt,
)
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import (
    MemoryItemOut,
    MemorySynthesisResponse,
    MemorySynthesisSourceStatus,
    MemorySynthesisStatusOut,
)
from app.services.apple_health_service import get_apple_health_state
from app.services.calendar_service import get_calendar_structure_meta
from app.services.icost_service import _effective_expense_amount, _to_decimal
from app.services.memory_service import (
    get_memory_by_slug,
    list_memories,
    upsert_system_memory,
)
from app.services.settings_service import get_preferences, resolve_provider_spec

logger = logging.getLogger(__name__)

# In-memory synthesis state per user (debounce + UI status + concurrency locks)
_running_users: set[str] = set()
_user_synthesis_locks: dict[str, asyncio.Lock] = {}
_background_synthesis_tasks: set[asyncio.Task[None]] = set()
_last_auto_trigger_ts: dict[tuple[str, str], float] = {}
AUTO_TRIGGER_COOLDOWN_SECONDS = 30 * 60


def _get_user_synthesis_lock(user_id: str) -> asyncio.Lock:
    if len(_user_synthesis_locks) > 512:
        for uid in list(_user_synthesis_locks.keys()):
            if not _user_synthesis_locks[uid].locked():
                _user_synthesis_locks.pop(uid, None)
    lock = _user_synthesis_locks.get(user_id)
    if lock is None:
        lock = asyncio.Lock()
        _user_synthesis_locks[user_id] = lock
    return lock

SOURCE_SPECS: list[tuple[str, str, str, str]] = [
    # (doc_slug, default_title, category, source_label)
    ("calendar-and-reminders", "日历与提醒事项的使用结构", "life", "from Device"),
    ("health-and-rhythm", "健康与作息节律", "health", "from Health Data"),
    ("finance-and-lifestyle", "消费结构与生活画像", "life", "from iCost"),
    ("email-and-work", "邮件与工作脉络", "work", "from Email"),
    ("devices-and-footprints", "设备生态与出行足迹", "fact", "from Device"),
    ("work-tools", "办公协作脉络", "work", "from Work Tools"),
]

_KNOWN_AUTO_SYNC_CALENDARS = (
    "携程",
    "飞猪",
    "大麦",
    "猫眼",
    "纷玩岛",
    "铁路12306",
    "12306",
    "航旅纵横",
    "美团",
    "抖音",
    "淘宝",
    "京东",
    "顺丰",
)

_OTP_RE = re.compile(
    r"(验证码|校验码|动态码|安全码|verification\s*code|otp|one-time|重置密码|登录确认|二次验证)",
    re.IGNORECASE,
)
_CARD_DIGITS_RE = re.compile(r"\b\d{4,}\b")


@dataclass
class _SourceFactBundle:
    doc_slug: str
    default_title: str
    category: str
    source_label: str
    source_tags: list[str]
    has_data: bool
    facts: dict[str, Any]
    fallback_markdown: str

    @property
    def fingerprint(self) -> str:
        encoded = json.dumps(self.facts, ensure_ascii=False, sort_keys=True)
        return hashlib.sha256(encoded.encode("utf-8")).hexdigest()


def _sanitize_label(text: str) -> str:
    """Remove long digit runs (card suffixes, account numbers, order IDs) for privacy."""
    cleaned = _CARD_DIGITS_RE.sub("", text or "")
    return re.sub(r"\s{2,}", " ", cleaned).strip()


def _parse_json_object(raw: str) -> dict[str, Any] | None:
    if not raw:
        return None
    m = re.search(r"\{[\s\S]*\}", raw)
    if not m:
        return None
    try:
        obj = json.loads(m.group(0))
        return obj if isinstance(obj, dict) else None
    except Exception:
        return None


async def _load_app_setting(db: AsyncSession, user_id: str, key: str) -> dict[str, Any]:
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


# ============================================================================
# Stage A: 6 Deterministic, Privacy-Sanitized Fact Extractors
# ============================================================================


async def _extract_calendar_facts(
    db: AsyncSession, user_id: str, now_local: datetime, tz: Any
) -> _SourceFactBundle:
    meta = await get_calendar_structure_meta(db, user_id)
    ev_res = await db.execute(
        select(SyncedEvent)
        .where(SyncedEvent.user_id == user_id)
        .order_by(SyncedEvent.start_at.desc().nulls_last())
    )
    events = list(ev_res.scalars().all())

    cal_events = [e for e in events if e.kind == "calendar"]
    reminders = [e for e in events if e.kind == "reminder"]
    cal_lists = meta.get("calendar_lists") or []
    rem_lists = meta.get("reminder_lists") or []
    completed_samples = meta.get("completed_reminders") or []

    has_data = bool(events or cal_lists or rem_lists or completed_samples)
    if not has_data:
        return _SourceFactBundle(
            doc_slug="calendar-and-reminders",
            default_title="日历与提醒事项的使用结构",
            category="life",
            source_label="from Device",
            source_tags=["Device"],
            has_data=False,
            facts={},
            fallback_markdown="",
        )

    writable_cals = [c.get("title", "") for c in cal_lists if c.get("is_writable") and c.get("title")]
    readonly_cals = [c.get("title", "") for c in cal_lists if not c.get("is_writable") and c.get("title")]
    if not cal_lists:
        # Fallback to calendar names observed on synced events
        writable_cals = sorted({e.calendar_name for e in cal_events if e.calendar_name})

    auto_sync_hits = sorted(
        {
            name
            for name in (writable_cals + readonly_cals)
            if any(p in name for p in _KNOWN_AUTO_SYNC_CALENDARS)
        }
    )

    events_by_cal = Counter(e.calendar_name or "默认日历" for e in cal_events)
    all_day_count = sum(1 for e in cal_events if e.is_all_day)
    non_holiday_events = [
        e for e in cal_events if "节假日" not in (e.calendar_name or "") and "假期" not in (e.calendar_name or "")
    ]
    sample_events = []
    for e in non_holiday_events[:25]:
        dt_str = ""
        if e.start_at:
            dt = e.start_at if e.start_at.tzinfo else e.start_at.replace(tzinfo=timezone.utc)
            dt_str = dt.astimezone(tz).strftime("%Y-%m-%d")
        sample_events.append(
            {
                "date": dt_str,
                "calendar": e.calendar_name or "默认",
                "title": e.title[:80],
                "all_day": e.is_all_day,
            }
        )

    incomplete_rems = [r for r in reminders if not r.is_completed]
    completed_rems_from_tbl = [r for r in reminders if r.is_completed]
    rem_by_list = Counter(r.calendar_name or "提醒" for r in incomplete_rems)

    incomplete_samples = []
    for r in incomplete_rems[:20]:
        due_str = ""
        if r.start_at:
            dt = r.start_at if r.start_at.tzinfo else r.start_at.replace(tzinfo=timezone.utc)
            due_str = dt.astimezone(tz).strftime("%Y-%m-%d")
        incomplete_samples.append(
            {"list": r.calendar_name or "提醒", "title": r.title[:80], "due": due_str}
        )

    # Summarize completed reminders by list & date span
    completed_by_list: dict[str, list[dict[str, str]]] = defaultdict(list)
    for item in completed_samples[:120]:
        if isinstance(item, dict) and item.get("title"):
            lname = str(item.get("list_name") or "提醒")
            completed_by_list[lname].append(
                {
                    "title": str(item.get("title"))[:80],
                    "completed_at": str(item.get("completed_at") or "")[:10],
                }
            )
    for r in completed_rems_from_tbl[:60]:
        lname = r.calendar_name or "提醒"
        dt_str = ""
        if r.start_at:
            dt = r.start_at if r.start_at.tzinfo else r.start_at.replace(tzinfo=timezone.utc)
            dt_str = dt.astimezone(tz).strftime("%Y-%m-%d")
        completed_by_list[lname].append({"title": r.title[:80], "completed_at": dt_str})

    completed_summary = {}
    for lname, items in completed_by_list.items():
        dates = sorted([x["completed_at"] for x in items if x["completed_at"]])
        completed_summary[lname] = {
            "count": len(items),
            "date_span": f"{dates[0]} ~ {dates[-1]}" if len(dates) >= 2 else (dates[0] if dates else ""),
            "sample_titles": [x["title"] for x in items[:12]],
        }

    device_name = str(meta.get("device_name") or "")
    title = f"日历与提醒事项的使用结构（{device_name}）" if device_name else "日历与提醒事项的使用结构"
    facts: dict[str, Any] = {
        "device_name": device_name,
        "window_start": meta.get("window_start") or "",
        "window_end": meta.get("window_end") or "",
        "total_calendars": len(cal_lists) if cal_lists else len(writable_cals),
        "writable_calendars": writable_cals,
        "readonly_calendars": readonly_cals,
        "auto_sync_platforms": auto_sync_hits,
        "total_events": len(cal_events),
        "all_day_events": all_day_count,
        "events_with_attendees": int(meta.get("events_with_attendees") or 0),
        "events_by_calendar": dict(events_by_cal.most_common(15)),
        "sample_events": sample_events,
        "reminder_lists": rem_lists or [{"title": k, "incomplete_count": v} for k, v in rem_by_list.items()],
        "incomplete_reminder_count": len(incomplete_rems),
        "incomplete_reminders": incomplete_samples,
        "completed_reminders_by_list": completed_summary,
    }

    reading_date = now_local.strftime("%Y-%m-%d")
    fb_lines = [
        f"读取时间 {reading_date}（from Device；本连接器仅含日历与提醒结构，不含账号身份信息）。",
        "",
        "## 日历",
        f"- from Device: 共识别 {facts['total_calendars']} 个日历。可写：{'、'.join(writable_cals) or '未上报'}；只读订阅：{'、'.join(readonly_cals) or '无'}。",
        f"- from Device: 当前同步窗口内共 {len(cal_events)} 条日程（全天 {all_day_count} 条，含参会人会议 {facts['events_with_attendees']} 条）。",
    ]
    if auto_sync_hits:
        fb_lines.append(f"- from Device: 检测到第三方出行/票务平台日历同步：{'、'.join(auto_sync_hits)}。")
    fb_lines.extend(
        [
            "",
            "## 提醒事项",
            f"- from Device: 未完成提醒共 {len(incomplete_rems)} 条。",
        ]
    )
    if incomplete_samples:
        top_inc = "；".join(f"「{x['title']}」({x['list']})" for x in incomplete_samples[:5])
        fb_lines.append(f"- from Device: 代表性未完成项：{top_inc}。")
    if completed_summary:
        for lname, info in list(completed_summary.items())[:4]:
            span = f"（{info['date_span']}）" if info["date_span"] else ""
            fb_lines.append(
                f"- from Device: 清单「{lname}」已完成样本 {info['count']} 条{span}。"
            )

    return _SourceFactBundle(
        doc_slug="calendar-and-reminders",
        default_title=title,
        category="life",
        source_label="from Device",
        source_tags=["Device"],
        has_data=True,
        facts=facts,
        fallback_markdown="\n".join(fb_lines),
    )


async def _extract_health_facts(
    db: AsyncSession, user_id: str, now_local: datetime
) -> _SourceFactBundle:
    state = await get_apple_health_state(db, user_id)
    if not state.has_data:
        return _SourceFactBundle(
            doc_slug="health-and-rhythm",
            default_title="健康与作息节律",
            category="health",
            source_label="from Health Data",
            source_tags=["Health Data"],
            has_data=False,
            facts={},
            fallback_markdown="",
        )

    days = state.daily_summaries
    sleep_vals = [d.sleep_hours for d in days if d.sleep_hours is not None and d.sleep_hours > 0]
    deep_vals = [d.sleep_deep_hours for d in days if d.sleep_deep_hours is not None]
    rem_vals = [d.sleep_rem_hours for d in days if d.sleep_rem_hours is not None]
    step_vals = [d.steps for d in days if d.steps is not None and d.steps > 0]
    rhr_vals = [d.resting_heart_rate for d in days if d.resting_heart_rate is not None]
    hrv_vals = [d.hrv_ms for d in days if d.hrv_ms is not None]
    energy_vals = [d.active_energy_kcal for d in days if d.active_energy_kcal is not None]
    workout_types = Counter(w.activity_type for w in state.recent_workouts)
    workout_sources = sorted({w.source_name for w in state.recent_workouts if w.source_name})

    def _avg(vals: list[float | int]) -> float | None:
        return round(sum(vals) / len(vals), 2) if vals else None

    date_list = sorted([d.date for d in days if d.date])
    facts: dict[str, Any] = {
        "device_name": state.device_name,
        "days_covered": state.days_covered,
        "date_span": f"{date_list[0]} ~ {date_list[-1]}" if len(date_list) >= 2 else "",
        "sleep_nights": len(sleep_vals),
        "sleep_avg_hours": _avg(sleep_vals),
        "sleep_min_hours": round(min(sleep_vals), 2) if sleep_vals else None,
        "sleep_max_hours": round(max(sleep_vals), 2) if sleep_vals else None,
        "sleep_deep_avg_hours": _avg(deep_vals),
        "sleep_rem_avg_hours": _avg(rem_vals),
        "steps_days": len(step_vals),
        "steps_avg": int(round(_avg(step_vals) or 0)) if step_vals else None,
        "steps_max": max(step_vals) if step_vals else None,
        "active_energy_avg_kcal": _avg(energy_vals),
        "resting_hr_days": len(rhr_vals),
        "resting_hr_avg_bpm": _avg(rhr_vals),
        "hrv_days": len(hrv_vals),
        "hrv_avg_ms": _avg(hrv_vals),
        "workout_count": len(state.recent_workouts),
        "workout_types": dict(workout_types.most_common(8)),
        "workout_sources": workout_sources,
        "profile": {
            "biological_sex": state.profile.biological_sex,
            "age": state.profile.age,
            "height_cm": state.profile.height_cm,
            "latest_weight_kg": state.profile.latest_weight_kg,
            "latest_bmi": state.profile.latest_bmi,
        },
    }

    reading_date = now_local.strftime("%Y-%m-%d")
    fb_lines = [
        f"读取时间 {reading_date}（from Health Data；覆盖 {facts['date_span'] or f'近 {state.days_covered} 天'}，仅只读统计，不作医疗诊断）。",
        "",
        "## 睡眠与恢复节律",
    ]
    if sleep_vals:
        fb_lines.append(
            f"- from Health Data: 共记录 {len(sleep_vals)} 个睡眠夜，平均每晚 {facts['sleep_avg_hours']} 小时（范围 {facts['sleep_min_hours']}~{facts['sleep_max_hours']} 小时）。"
        )
    if rhr_vals or hrv_vals:
        fb_lines.append(
            f"- from Health Data: 静息心率均值 {facts['resting_hr_avg_bpm'] or '-'} bpm（{len(rhr_vals)} 天），HRV 均值 {facts['hrv_avg_ms'] or '-'} ms（{len(hrv_vals)} 天）。"
        )
    fb_lines.extend(["", "## 日常活动与运动习惯"])
    if step_vals:
        fb_lines.append(
            f"- from Health Data: 日均步数 {facts['steps_avg']} 步（最高 {facts['steps_max']} 步），日均活动消耗 {facts['active_energy_avg_kcal'] or '-'} kcal。"
        )
    if state.recent_workouts:
        w_str = "、".join(f"{k}({v}次)" for k, v in workout_types.most_common(5))
        fb_lines.append(f"- from Health Data: 近期共 {len(state.recent_workouts)} 次体能训练，主要包括：{w_str}。")
    if workout_sources:
        fb_lines.append(f"- from Health Data: 检测到同步来源设备：{'、'.join(workout_sources[:5])}。")

    return _SourceFactBundle(
        doc_slug="health-and-rhythm",
        default_title="健康与作息节律",
        category="health",
        source_label="from Health Data",
        source_tags=["Health Data"],
        has_data=True,
        facts=facts,
        fallback_markdown="\n".join(fb_lines),
    )


async def _extract_icost_facts(
    db: AsyncSession, user_id: str, now_local: datetime, tz: Any
) -> _SourceFactBundle:
    snap = await _load_app_setting(db, user_id, "icost_snapshot")
    res = await db.execute(
        select(ICostRecord)
        .where(ICostRecord.user_id == user_id)
        .order_by(ICostRecord.timestamp_ms.desc())
    )
    records = list(res.scalars().all())
    if not records:
        return _SourceFactBundle(
            doc_slug="finance-and-lifestyle",
            default_title="消费结构与生活画像",
            category="life",
            source_label="from iCost",
            source_tags=["iCost"],
            has_data=False,
            facts={},
            fallback_markdown="",
        )

    cur_year = f"{now_local.year:04d}"
    prev_year = f"{now_local.year - 1:04d}"

    yearly_exp: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    yearly_inc: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    yearly_cnt: Counter[str] = Counter()
    cur_year_cat_exp: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    cur_year_cat_cnt: Counter[str] = Counter()
    all_cat_exp: dict[str, Decimal] = defaultdict(lambda: Decimal("0"))
    all_cat_cnt: Counter[str] = Counter()
    inc_cat_cnt: Counter[str] = Counter()
    weekday_exp_cnt: Counter[int] = Counter()
    book_names = sorted({r.book_title for r in records if r.book_title})

    for rec in records:
        if rec.no_count:
            continue
        yr = rec.year_month[:4] if len(rec.year_month) >= 4 else ""
        if rec.record_type in ("expense", "expense_claim"):
            amt = _effective_expense_amount(rec)
            cat = _sanitize_label(rec.category_title or "未分类") or "未分类"
            if yr:
                yearly_exp[yr] += amt
                yearly_cnt[yr] += 1
            all_cat_exp[cat] += amt
            all_cat_cnt[cat] += 1
            if yr == cur_year:
                cur_year_cat_exp[cat] += amt
                cur_year_cat_cnt[cat] += 1
            dt = rec.occurred_at
            if dt.tzinfo is None:
                dt = dt.replace(tzinfo=timezone.utc)
            weekday_exp_cnt[dt.astimezone(tz).weekday()] += 1
        elif rec.record_type == "income":
            amt = _to_decimal(rec.price_str)
            if yr:
                yearly_inc[yr] += amt
            cat = _sanitize_label(rec.category_title or "收入") or "收入"
            inc_cat_cnt[cat] += 1

    newest = records[0].occurred_at
    oldest = records[-1].occurred_at
    if oldest.tzinfo is None:
        oldest = oldest.replace(tzinfo=timezone.utc)
    if newest.tzinfo is None:
        newest = newest.replace(tzinfo=timezone.utc)
    date_span = f"{oldest.astimezone(tz).strftime('%Y-%m-%d')} ~ {newest.astimezone(tz).strftime('%Y-%m-%d')}"

    # Compute category share percentages (sanitized — NO card numbers, NO account balances, NO single remarks!)
    cur_yr_total = sum(cur_year_cat_exp.values(), Decimal("0"))
    top_cur_cats = []
    for cat, amt in sorted(cur_year_cat_exp.items(), key=lambda x: x[1], reverse=True)[:12]:
        pct = round(float(amt / cur_yr_total * Decimal("100")), 1) if cur_yr_total > 0 else 0.0
        top_cur_cats.append({"category": cat, "share_pct": pct, "count": cur_year_cat_cnt[cat]})

    all_total = sum(all_cat_exp.values(), Decimal("0"))
    top_all_cats = []
    for cat, amt in sorted(all_cat_exp.items(), key=lambda x: x[1], reverse=True)[:10]:
        pct = round(float(amt / all_total * Decimal("100")), 1) if all_total > 0 else 0.0
        top_all_cats.append({"category": cat, "share_pct": pct, "count": all_cat_cnt[cat]})

    # High-frequency recurring / subscription-like categories
    freq_cats = [
        {"category": cat, "count": cnt}
        for cat, cnt in all_cat_cnt.most_common(10)
    ]

    # Classify account types only (NEVER names with card digits or balances!)
    raw_accounts = snap.get("accounts") or []
    acc_types = Counter(
        _sanitize_label(str(a.get("classify_name") or "其他账户"))
        for a in raw_accounts
        if isinstance(a, dict) and not a.get("is_archived")
    )

    facts: dict[str, Any] = {
        "privacy_note": "已脱敏：仅包含消费结构占比、记账跨度与类别频次，不含银行卡号、账户余额或单笔敏感明细。",
        "total_records": len(records),
        "date_span": date_span,
        "books": [_sanitize_label(b) for b in book_names[:8]],
        "years_active": sorted(yearly_cnt.keys()),
        "records_by_year": dict(sorted(yearly_cnt.items())),
        "current_year": cur_year,
        "prev_year": prev_year,
        "current_year_top_categories_by_share": top_cur_cats,
        "all_time_top_categories_by_share": top_all_cats,
        "most_frequent_categories": freq_cats,
        "income_categories": [k for k, _ in inc_cat_cnt.most_common(8)],
        "account_type_distribution": dict(acc_types.most_common(8)),
        "weekend_vs_weekday_ratio": {
            "weekday_records": sum(weekday_exp_cnt[d] for d in range(5)),
            "weekend_records": sum(weekday_exp_cnt[d] for d in (5, 6)),
        },
    }

    reading_date = now_local.strftime("%Y-%m-%d")
    top_str = "、".join(f"{x['category']}({x['share_pct']}%)" for x in top_cur_cats[:6])
    freq_str = "、".join(f"{x['category']}({x['count']}笔)" for x in freq_cats[:6])
    fb_lines = [
        f"读取时间 {reading_date}（from iCost；基于脱敏后的全量账单结构统计，不记录银行卡号与隐私单笔明细）。",
        "",
        "## 记账习惯与跨度",
        f"- from iCost: 累计记账 {len(records)} 笔，覆盖 {date_span}（共 {len(book_names)} 个账本：{'、'.join(facts['books']) or '默认账本'}）。",
        f"- from iCost: 收入来源类别包括：{'、'.join(facts['income_categories']) or '未分类'}。",
        "",
        "## 消费结构与生活偏好",
        f"- from iCost: {cur_year}年支出占比靠前的分类：{top_str or '暂无'}。",
        f"- from iCost: 历史记账频次最高的日常类别：{freq_str or '暂无'}。",
    ]

    return _SourceFactBundle(
        doc_slug="finance-and-lifestyle",
        default_title="消费结构与生活画像",
        category="life",
        source_label="from iCost",
        source_tags=["iCost"],
        has_data=True,
        facts=facts,
        fallback_markdown="\n".join(fb_lines),
    )


async def _extract_email_facts(
    db: AsyncSession, user_id: str, now_local: datetime
) -> _SourceFactBundle:
    acc_res = await db.execute(
        select(EmailAccount).where(EmailAccount.user_id == user_id)
    )
    accounts = list(acc_res.scalars().all())
    email_res = await db.execute(
        select(SyncedEmail)
        .where(SyncedEmail.user_id == user_id)
        .order_by(SyncedEmail.received_at.desc().nulls_last())
        .limit(120)
    )
    emails = list(email_res.scalars().all())
    if not accounts and not emails:
        return _SourceFactBundle(
            doc_slug="email-and-work",
            default_title="邮件与工作脉络",
            category="work",
            source_label="from Email",
            source_tags=["Email"],
            has_data=False,
            facts={},
            fallback_markdown="",
        )

    providers = sorted({a.imap_host for a in accounts if a.imap_host})
    sender_domains: Counter[str] = Counter()
    clean_subjects: list[str] = []
    filtered_otp_count = 0

    for em in emails:
        subj = (em.subject or "").strip()
        if _OTP_RE.search(subj) or _OTP_RE.search(em.snippet or ""):
            filtered_otp_count += 1
            continue
        m_dom = re.search(r"@([a-zA-Z0-9.\-]+\.[a-zA-Z]{2,})", em.sender or "")
        if m_dom:
            sender_domains[m_dom.group(1).lower()] += 1
        if subj and len(clean_subjects) < 25:
            clean_subjects.append(_sanitize_label(subj)[:80])

    facts: dict[str, Any] = {
        "privacy_note": "已自动过滤验证码、安全码与敏感正文，仅分析发件域分布与非敏感主题脉络。",
        "connected_account_count": len(accounts),
        "mail_providers": providers,
        "synced_email_count": len(emails),
        "filtered_otp_count": filtered_otp_count,
        "top_sender_domains": dict(sender_domains.most_common(12)),
        "sample_non_sensitive_subjects": clean_subjects[:18],
    }

    reading_date = now_local.strftime("%Y-%m-%d")
    dom_str = "、".join(f"{k}({v}封)" for k, v in sender_domains.most_common(6))
    fb_lines = [
        f"读取时间 {reading_date}（from Email；已过滤验证码与敏感正文）。",
        "",
        "## 邮箱结构与高频来源",
        f"- from Email: 已接入 {len(accounts)} 个邮箱（服务器：{'、'.join(providers) or '未知'}），近窗口同步 {len(emails)} 封邮件（已过滤 {filtered_otp_count} 封验证码/安全通知）。",
    ]
    if dom_str:
        fb_lines.append(f"- from Email: 高频发件域：{dom_str}。")

    return _SourceFactBundle(
        doc_slug="email-and-work",
        default_title="邮件与工作脉络",
        category="work",
        source_label="from Email",
        source_tags=["Email"],
        has_data=True,
        facts=facts,
        fallback_markdown="\n".join(fb_lines),
    )


async def _extract_devices_and_footprints_facts(
    db: AsyncSession, user_id: str, now_local: datetime, tz_name: str
) -> _SourceFactBundle:
    dev_res = await db.execute(
        select(UserDevice)
        .where(UserDevice.user_id == user_id)
        .order_by(UserDevice.last_seen_at.desc().nulls_last())
    )
    devices = list(dev_res.scalars().all())

    loc_res = await db.execute(
        select(LocationSnapshot)
        .where(LocationSnapshot.user_id == user_id)
        .order_by(LocationSnapshot.recorded_at.desc())
        .limit(120)
    )
    locations = list(loc_res.scalars().all())

    # Check connected ecosystem services in a single batch query
    ecosystem_specs = (
        ("qweather_config", "和风天气"),
        ("tencent_map_config", "腾讯地图"),
        ("tencent_docs_config", "腾讯文档"),
        ("wecom_config", "企业微信"),
        ("mcdonalds_config", "麦当劳中国"),
        ("baidu_netdisk_config", "百度网盘"),
        ("music_connectors_config", "音乐服务"),
        ("icost_config", "iCost 记账"),
        ("apple_health_config", "Apple 健康"),
    )
    eco_res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key.in_([k for k, _ in ecosystem_specs]),
        )
    )
    eco_map: dict[str, dict[str, Any]] = {}
    for row in eco_res.scalars().all():
        try:
            parsed = json.loads(row.value_json)
            if isinstance(parsed, dict):
                eco_map[row.key] = parsed
        except Exception:
            pass
    ecosystem: list[str] = []
    for key, label in ecosystem_specs:
        cfg = eco_map.get(key) or {}
        if cfg.get("is_enabled"):
            ecosystem.append(label)

    if not devices and not locations and not ecosystem:
        return _SourceFactBundle(
            doc_slug="devices-and-footprints",
            default_title="设备生态与出行足迹",
            category="fact",
            source_label="from Device",
            source_tags=["Device"],
            has_data=False,
            facts={},
            fallback_markdown="",
        )

    device_list = [
        {
            "name": d.device_name or d.model_name or d.device_type,
            "type": d.device_type,
            "model": d.model_name,
            "os": f"{d.os_name} {d.os_version}".strip(),
        }
        for d in devices[:8]
    ]

    cities = Counter(
        f"{loc.administrative_area}{loc.locality}".strip() or loc.locality or loc.country
        for loc in locations
        if loc.locality or loc.administrative_area or loc.country
    )
    places = Counter(loc.place_name for loc in locations if loc.place_name)

    facts: dict[str, Any] = {
        "timezone": tz_name,
        "devices": device_list,
        "connected_ecosystem": ecosystem,
        "location_snapshot_count": len(locations),
        "frequent_cities": dict(cities.most_common(6)),
        "frequent_places": dict(places.most_common(8)),
    }

    reading_date = now_local.strftime("%Y-%m-%d")
    dev_str = "、".join(
        f"{d['name']}({d['os']})" if d["os"] else d["name"] for d in device_list
    )
    fb_lines = [
        f"读取时间 {reading_date}（from Device；包含已连接设备、服务生态与位置足迹汇总）。",
        "",
        "## 设备与服务生态",
        f"- from Device: 时区为 {tz_name}；已接入设备：{dev_str or '未记录'}。",
    ]
    if ecosystem:
        fb_lines.append(f"- from Device: 已启用服务生态：{'、'.join(ecosystem)}。")
    if cities:
        city_str = "、".join(f"{k}({v}次)" for k, v in cities.most_common(5))
        fb_lines.extend(
            [
                "",
                "## 活动城市与位置足迹",
                f"- from Device: 共记录 {len(locations)} 次位置上报，主要分布在：{city_str}。",
            ]
        )

    tags = ["Device"]
    if locations:
        tags.append("Location")
    return _SourceFactBundle(
        doc_slug="devices-and-footprints",
        default_title="设备生态与出行足迹",
        category="fact",
        source_label="from Device",
        source_tags=tags,
        has_data=True,
        facts=facts,
        fallback_markdown="\n".join(fb_lines),
    )


async def _extract_work_tools_facts(
    db: AsyncSession, user_id: str, now_local: datetime
) -> _SourceFactBundle:
    wecom = await _load_app_setting(db, user_id, "wecom_config")
    tdocs = await _load_app_setting(db, user_id, "tencent_docs_config")

    work_mem_res = await db.execute(
        select(MemoryItem)
        .where(
            MemoryItem.user_id == user_id,
            MemoryItem.is_active.is_(True),
            MemoryItem.memory_kind == "note",
            MemoryItem.category.in_(("work", "project")),
        )
        .order_by(MemoryItem.importance.desc(), MemoryItem.updated_at.desc())
        .limit(15)
    )
    work_notes = list(work_mem_res.scalars().all())

    wecom_connected = bool(
        wecom.get("is_enabled")
        and (
            wecom.get("bot_id_encrypted")
            or wecom.get("secret_encrypted")
            or wecom.get("token_encrypted")
            or wecom.get("bot_id")
            or wecom.get("corp_id")
            or wecom.get("access_token_encrypted")
        )
    )
    tdocs_connected = bool(tdocs.get("is_enabled") and tdocs.get("token_encrypted"))
    tdocs_tools = tdocs.get("tools")
    tdocs_tool_count = (
        len(tdocs_tools)
        if isinstance(tdocs_tools, list)
        else int(tdocs.get("tool_count") or 0)
    )

    if not wecom_connected and not tdocs_connected and not work_notes:
        return _SourceFactBundle(
            doc_slug="work-tools",
            default_title="办公协作脉络",
            category="work",
            source_label="from Work Tools",
            source_tags=["Work Tools"],
            has_data=False,
            facts={},
            fallback_markdown="",
        )

    tags: list[str] = []
    if wecom_connected:
        tags.append("WeCom")
    if tdocs_connected:
        tags.append("Tencent Docs")
    if work_notes:
        tags.append("Chat")

    facts: dict[str, Any] = {
        "wecom_connected": wecom_connected,
        "wecom_services": wecom.get("service_names") or [],
        "tencent_docs_connected": tdocs_connected,
        "tencent_docs_tool_count": tdocs_tool_count,
        "work_and_project_notes": [
            {"title": m.title, "category": m.category, "content": m.content[:220]}
            for m in work_notes
        ],
    }

    reading_date = now_local.strftime("%Y-%m-%d")
    fb_lines = [
        f"读取时间 {reading_date}（from Work Tools；汇总已接入办公连接器与工作/项目记忆）。",
        "",
        "## 办公工具链",
        f"- from Work Tools: 企业微信：{'已连接' if wecom_connected else '未连接'}；腾讯文档：{'已连接' if tdocs_connected else '未连接'}。",
    ]
    if work_notes:
        fb_lines.extend(["", "## 沉淀的工作与项目线索"])
        for m in work_notes[:6]:
            fb_lines.append(f"- from Chat: 《{m.title}》{m.content[:140]}")

    return _SourceFactBundle(
        doc_slug="work-tools",
        default_title="办公协作脉络",
        category="work",
        source_label="from Work Tools",
        source_tags=tags or ["Work Tools"],
        has_data=True,
        facts=facts,
        fallback_markdown="\n".join(fb_lines),
    )


async def _collect_all_bundles(
    db: AsyncSession, user_id: str, now_local: datetime, tz: Any, tz_name: str
) -> dict[str, _SourceFactBundle]:
    bundles = [
        await _extract_calendar_facts(db, user_id, now_local, tz),
        await _extract_health_facts(db, user_id, now_local),
        await _extract_icost_facts(db, user_id, now_local, tz),
        await _extract_email_facts(db, user_id, now_local),
        await _extract_devices_and_footprints_facts(db, user_id, now_local, tz_name),
        await _extract_work_tools_facts(db, user_id, now_local),
    ]
    return {b.doc_slug: b for b in bundles}


# ============================================================================
# Stage B & C: Synthesis Orchestration
# ============================================================================


async def _synthesize_single_source_doc(
    db: AsyncSession,
    user_id: str,
    user_name: str,
    reading_date: str,
    bundle: _SourceFactBundle,
    force: bool,
    provider: ProviderSpec | None,
    router: LLMRouter,
) -> tuple[MemoryItemOut | None, bool]:
    """Return (saved_memory, was_updated). Skips LLM if fingerprint unchanged and not forced."""
    if not bundle.has_data:
        return None, False

    existing = await get_memory_by_slug(db, user_id=user_id, doc_slug=bundle.doc_slug)
    fp = bundle.fingerprint
    if not force and existing is not None and existing.data_fingerprint == fp:
        return None, False

    title = bundle.default_title
    content = bundle.fallback_markdown

    if provider is not None and provider.api_key.strip():
        fact_json = json.dumps(bundle.facts, ensure_ascii=False, indent=2)
        prompt = build_source_memory_synthesis_prompt(
            user_name=user_name,
            doc_slug=bundle.doc_slug,
            default_title=bundle.default_title,
            source_label=bundle.source_label,
            reading_date=reading_date,
            fact_bundle_json=fact_json,
            existing_doc_text=existing.content if existing else "",
        )
        try:
            raw = await router.complete_chat(
                provider,
                [
                    {"role": "system", "content": "你是一个严谨、细腻的个人记忆架构师，严格输出 JSON 对象。"},
                    {"role": "user", "content": prompt},
                ],
                temperature=0.35,
            )
            parsed = _parse_json_object(raw)
            if parsed and str(parsed.get("content", "")).strip():
                title = str(parsed.get("title") or bundle.default_title).strip()[:160]
                content = str(parsed["content"]).strip()
        except Exception as exc:
            logger.warning("LLM synthesis failed for %s, using deterministic fallback: %s", bundle.doc_slug, exc)

    saved = await upsert_system_memory(
        db=db,
        user_id=user_id,
        source_key=f"living_doc:{bundle.doc_slug}",
        category=bundle.category,
        title=title,
        content=content,
        importance=4,
        force_recreate=True,
        memory_kind="source_doc",
        doc_slug=bundle.doc_slug,
        source_tags=bundle.source_tags,
        data_fingerprint=fp,
        last_synthesized_at=datetime.now(timezone.utc),
        provider=provider,
        router=router,
    )
    return saved, saved is not None


async def _synthesize_master_profile(
    db: AsyncSession,
    user_id: str,
    user_name: str,
    tz_name: str,
    reading_date: str,
    force: bool,
    provider: ProviderSpec | None,
    router: LLMRouter,
) -> tuple[MemoryItemOut | None, bool]:
    # Load all active source_docs + top chat notes
    docs_res = await db.execute(
        select(MemoryItem)
        .where(
            MemoryItem.user_id == user_id,
            MemoryItem.is_active.is_(True),
            MemoryItem.memory_kind == "source_doc",
        )
        .order_by(MemoryItem.updated_at.desc())
    )
    source_docs = list(docs_res.scalars().all())

    notes_res = await db.execute(
        select(MemoryItem)
        .where(
            MemoryItem.user_id == user_id,
            MemoryItem.is_active.is_(True),
            MemoryItem.memory_kind == "note",
        )
        .order_by(MemoryItem.importance.desc(), MemoryItem.updated_at.desc())
        .limit(20)
    )
    chat_notes = list(notes_res.scalars().all())

    if not source_docs and not chat_notes:
        return None, False

    fp_input = {
        "user_name": user_name,
        "tz_name": tz_name,
        "docs": [(d.doc_slug, d.data_fingerprint or d.content[:120]) for d in source_docs],
        "notes": [(n.id, n.content[:120]) for n in chat_notes],
    }
    profile_fp = hashlib.sha256(
        json.dumps(fp_input, ensure_ascii=False, sort_keys=True).encode("utf-8")
    ).hexdigest()

    existing = await get_memory_by_slug(db, user_id=user_id, doc_slug="profile")
    if not force and existing is not None and existing.data_fingerprint == profile_fp:
        return None, False

    all_tags: list[str] = []
    for d in source_docs:
        try:
            for t in json.loads(d.source_tags_json or "[]"):
                if t not in all_tags:
                    all_tags.append(str(t))
        except Exception:
            pass
    if chat_notes and "Chat" not in all_tags:
        all_tags.append("Chat")

    source_docs_text = "\n\n".join(
        f"### [{d.doc_slug}] {d.title}\n{d.content[:1500]}" for d in source_docs
    )
    chat_memories_text = "\n".join(
        f"- [{n.category} | 重要度{n.importance}] 《{n.title}》: {n.content[:260]}"
        for n in chat_notes
    )
    user_meta_text = f"- 称呼：{user_name}\n- 时区：{tz_name}\n- 对话语言：简体中文 (zh-CN)\n- 已融合来源：{', '.join(all_tags) or '基础设置'}"

    # Deterministic fallback profile
    title = f"关于 {user_name}"
    fallback_lines = [
        f"你好，{user_name}——我刚刚从这些线索里看到一点你的世界。",
        "",
        "## 基本信息",
        f"- 称呼与时区：希望被称作「{user_name}」，常用时区 {tz_name}，语言为简体中文（读取时间 {reading_date}）。",
        f"- 已融合数据源：{'、'.join(all_tags) or '暂无外部数据源'}。",
    ]
    if source_docs:
        fallback_lines.extend(["", "## 已沉淀的数据源档案"])
        for d in source_docs:
            first_bullet = next(
                (ln.strip() for ln in d.content.splitlines() if ln.strip().startswith("- ")),
                "",
            )
            fallback_lines.append(f"- `{d.doc_slug}` · {d.title}：{first_bullet.lstrip('- ')[:120]}")
    if chat_notes:
        fallback_lines.extend(["", "## 对话中的长期记忆"])
        for n in chat_notes[:6]:
            fallback_lines.append(f"- from Chat: 《{n.title}》{n.content[:120]}")
    content = "\n".join(fallback_lines)

    if provider is not None and provider.api_key.strip():
        prompt = build_profile_synthesis_prompt(
            user_name=user_name,
            reading_date=reading_date,
            source_docs_text=source_docs_text,
            chat_memories_text=chat_memories_text,
            user_meta_text=user_meta_text,
            existing_profile_text=existing.content if existing else "",
        )
        try:
            raw = await router.complete_chat(
                provider,
                [
                    {"role": "system", "content": "你是一个温暖、克制、严谨的个人 AI 助理，擅长跨源提炼人物画像，严格输出 JSON 对象。"},
                    {"role": "user", "content": prompt},
                ],
                temperature=0.4,
            )
            parsed = _parse_json_object(raw)
            if parsed and str(parsed.get("content", "")).strip():
                title = str(parsed.get("title") or title).strip()[:160]
                content = str(parsed["content"]).strip()
        except Exception as exc:
            logger.warning("LLM profile synthesis failed, using fallback: %s", exc)

    saved = await upsert_system_memory(
        db=db,
        user_id=user_id,
        source_key="living_doc:profile",
        category="fact",
        title=title,
        content=content,
        importance=5,
        force_recreate=True,
        memory_kind="profile",
        doc_slug="profile",
        source_tags=all_tags,
        data_fingerprint=profile_fp,
        last_synthesized_at=datetime.now(timezone.utc),
        provider=provider,
        router=router,
    )
    return saved, saved is not None


async def synthesize_user_memories(
    db: AsyncSession,
    user_id: str,
    scope: str = "all",
    force: bool = True,
    provider: ProviderSpec | None = None,
    router: LLMRouter = llm_router,
) -> MemorySynthesisResponse:
    """Run deterministic extraction + LLM synthesis for requested scope ('all' | 'profile' | <doc_slug>)."""
    lock = _get_user_synthesis_lock(user_id)
    async with lock:
        _running_users.add(user_id)
        try:
            prefs = await get_preferences(db, user_id=user_id)
            user_res = await db.execute(select(User).where(User.id == user_id))
            user_row = user_res.scalar_one_or_none()
            user_name = (prefs.user_name or (user_row.display_name if user_row else "") or "朋友").strip()
            tz_name = prefs.timezone or "Asia/Shanghai"
            try:
                tz = ZoneInfo(tz_name)
            except Exception:
                tz = timezone.utc
            now_local = datetime.now(tz)
            reading_date = now_local.strftime("%Y-%m-%d")

            if provider is None:
                provider = await resolve_provider_spec(db, user_id=user_id)

            cleaned_scope = (scope or "all").strip().lower()
            updated_count = 0
            skipped_count = 0
            generated_slugs: list[str] = []

            if cleaned_scope != "profile":
                bundles = await _collect_all_bundles(db, user_id, now_local, tz, tz_name)
                target_slugs = (
                    list(bundles.keys())
                    if cleaned_scope == "all"
                    else ([cleaned_scope] if cleaned_scope in bundles else [])
                )
                for slug in target_slugs:
                    bundle = bundles[slug]
                    if not bundle.has_data:
                        continue
                    saved, was_updated = await _synthesize_single_source_doc(
                        db=db,
                        user_id=user_id,
                        user_name=user_name,
                        reading_date=reading_date,
                        bundle=bundle,
                        force=force,
                        provider=provider,
                        router=router,
                    )
                    if was_updated and saved is not None:
                        updated_count += 1
                        generated_slugs.append(slug)
                    else:
                        skipped_count += 1

            # Refresh master profile whenever scope is 'all' or 'profile', or when a source doc updated
            if cleaned_scope in ("all", "profile") or updated_count > 0:
                saved_profile, profile_updated = await _synthesize_master_profile(
                    db=db,
                    user_id=user_id,
                    user_name=user_name,
                    tz_name=tz_name,
                    reading_date=reading_date,
                    force=(force if cleaned_scope in ("all", "profile") else False),
                    provider=provider,
                    router=router,
                )
                if profile_updated and saved_profile is not None:
                    updated_count += 1
                    generated_slugs.append("profile")
                elif cleaned_scope == "profile":
                    skipped_count += 1

            all_memories = await list_memories(db, user_id=user_id, limit=200)
            return MemorySynthesisResponse(
                updated_count=updated_count,
                skipped_count=skipped_count,
                generated_slugs=generated_slugs,
                memories=all_memories,
                synthesized_at=datetime.now(timezone.utc),
            )
        finally:
            _running_users.discard(user_id)


async def _exists_for_user(db: AsyncSession, model: Any, user_id: str, *extra_clauses: Any) -> bool:
    res = await db.execute(
        select(model.id).where(model.user_id == user_id, *extra_clauses).limit(1)
    )
    return res.scalar_one_or_none() is not None


async def get_memory_synthesis_status(
    db: AsyncSession, user_id: str
) -> MemorySynthesisStatusOut:
    """Lightweight synthesis status check using LIMIT 1 existence probes and batch queries."""
    setting_keys = [
        "calendar_structure_meta",
        "apple_health_snapshot",
        "qweather_config",
        "tencent_map_config",
        "tencent_docs_config",
        "wecom_config",
        "mcdonalds_config",
        "baidu_netdisk_config",
        "music_connectors_config",
        "icost_config",
        "apple_health_config",
    ]
    settings_res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key.in_(setting_keys),
        )
    )
    settings_map: dict[str, dict[str, Any]] = {}
    for row in settings_res.scalars().all():
        try:
            parsed = json.loads(row.value_json)
            if isinstance(parsed, dict):
                settings_map[row.key] = parsed
        except Exception:
            pass

    has_calendar = await _exists_for_user(db, SyncedEvent, user_id) or bool(
        settings_map.get("calendar_structure_meta")
    )
    health_snap = settings_map.get("apple_health_snapshot") or {}
    has_health = bool(
        health_snap.get("daily_summaries")
        or health_snap.get("recent_workouts")
        or health_snap.get("workouts")
    )
    has_finance = await _exists_for_user(db, ICostRecord, user_id)
    has_email = await _exists_for_user(db, SyncedEmail, user_id)
    has_devices = (
        await _exists_for_user(db, UserDevice, user_id)
        or await _exists_for_user(db, LocationSnapshot, user_id)
        or any(
            bool((settings_map.get(k) or {}).get("is_enabled"))
            for k in (
                "qweather_config",
                "tencent_map_config",
                "tencent_docs_config",
                "wecom_config",
                "mcdonalds_config",
                "baidu_netdisk_config",
                "music_connectors_config",
                "icost_config",
                "apple_health_config",
            )
        )
    )
    wecom = settings_map.get("wecom_config") or {}
    tdocs = settings_map.get("tencent_docs_config") or {}
    wecom_connected = bool(
        wecom.get("is_enabled")
        and (
            wecom.get("bot_id_encrypted")
            or wecom.get("secret_encrypted")
            or wecom.get("token_encrypted")
            or wecom.get("bot_id")
            or wecom.get("corp_id")
            or wecom.get("access_token_encrypted")
        )
    )
    tdocs_connected = bool(tdocs.get("is_enabled") and tdocs.get("token_encrypted"))
    has_work_tools = (
        wecom_connected
        or tdocs_connected
        or await _exists_for_user(
            db,
            MemoryItem,
            user_id,
            MemoryItem.is_active.is_(True),
            MemoryItem.memory_kind == "note",
            MemoryItem.category.in_(("work", "project")),
        )
    )

    has_data_by_slug = {
        "calendar-and-reminders": has_calendar,
        "health-and-rhythm": has_health,
        "finance-and-lifestyle": has_finance,
        "email-and-work": has_email,
        "devices-and-footprints": has_devices,
        "work-tools": has_work_tools,
    }

    target_slugs = ["profile", *[slug for slug, _, _, _ in SOURCE_SPECS]]
    mem_res = await db.execute(
        select(MemoryItem).where(
            MemoryItem.user_id == user_id,
            MemoryItem.is_active.is_(True),
            MemoryItem.doc_slug.in_(target_slugs),
        )
    )
    mem_by_slug = {m.doc_slug: m for m in mem_res.scalars().all() if m.doc_slug}

    sources_out: list[MemorySynthesisSourceStatus] = []
    latest_run: datetime | None = None

    profile_item = mem_by_slug.get("profile")
    if profile_item and profile_item.last_synthesized_at:
        latest_run = profile_item.last_synthesized_at
    sources_out.append(
        MemorySynthesisSourceStatus(
            doc_slug="profile",
            title=profile_item.title if profile_item else "关于我（核心档案）",
            has_data=any(has_data_by_slug.values()),
            exists=profile_item is not None,
            last_synthesized_at=profile_item.last_synthesized_at if profile_item else None,
        )
    )

    for slug, default_title, _, _ in SOURCE_SPECS:
        item = mem_by_slug.get(slug)
        synth_at = item.last_synthesized_at if item else None
        if synth_at and (latest_run is None or synth_at > latest_run):
            latest_run = synth_at
        sources_out.append(
            MemorySynthesisSourceStatus(
                doc_slug=slug,
                title=item.title if item else default_title,
                has_data=has_data_by_slug.get(slug, False),
                exists=item is not None,
                last_synthesized_at=synth_at,
            )
        )

    return MemorySynthesisStatusOut(
        is_running=user_id in _running_users,
        last_run_at=latest_run,
        sources=sources_out,
    )


def schedule_background_source_synthesis(user_id: str, scope: str) -> None:
    """Fire-and-forget debounced background synthesis after a data source syncs."""
    import time
    from app.config import get_settings

    if not get_settings().enable_scheduler:
        return

    now_mono = time.monotonic()
    # Periodically prune stale cooldown timestamps to prevent unbounded dict growth
    if len(_last_auto_trigger_ts) > 512:
        cutoff = now_mono - AUTO_TRIGGER_COOLDOWN_SECONDS * 2
        for k, ts in list(_last_auto_trigger_ts.items()):
            if ts < cutoff:
                _last_auto_trigger_ts.pop(k, None)

    key = (user_id, scope)
    last_ts = _last_auto_trigger_ts.get(key, 0.0)
    if (now_mono - last_ts) < AUTO_TRIGGER_COOLDOWN_SECONDS or user_id in _running_users:
        return
    _last_auto_trigger_ts[key] = now_mono

    async def _runner() -> None:
        try:
            factory = get_session_factory()
            async with factory() as db:
                await synthesize_user_memories(
                    db=db, user_id=user_id, scope=scope, force=False
                )
        except Exception as exc:
            logger.debug("Background memory synthesis (%s) skipped: %s", scope, exc)

    try:
        task = asyncio.get_running_loop().create_task(_runner())
        _background_synthesis_tasks.add(task)
        task.add_done_callback(_background_synthesis_tasks.discard)
    except RuntimeError:
        pass
