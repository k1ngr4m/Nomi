"""Apple Health (HealthKit) ingestion, storage, and prompt formatting for Nomi.

Health snapshots are synced read-only from the user's iPhone (HealthKit) via
``POST /api/apple-health/sync`` and stored per-user in ``AppSetting``.
Both iOS and macOS clients can view the latest summary, toggle integration on/off,
or clear synced data at any time.
"""

from __future__ import annotations

import json
import logging
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import AppSetting
from app.llm.prompts import (
    build_health_records_synthesis_prompt,
    build_health_weekly_report_prompt,
)
from app.llm.router import LLMRouter, ProviderSpec, llm_router
from app.schemas import (
    AppleHealthDailySummary,
    AppleHealthMetricItem,
    AppleHealthProfile,
    AppleHealthStateOut,
    AppleHealthSyncRequest,
    AppleHealthWeeklyReportOut,
    AppleHealthWorkout,
    MemoryItemOut,
)
from app.services.memory_service import upsert_system_memory

logger = logging.getLogger(__name__)

APPLE_HEALTH_CONFIG_KEY = "apple_health_config"
APPLE_HEALTH_SNAPSHOT_KEY = "apple_health_snapshot"
APPLE_HEALTH_WEEKLY_REPORT_KEY = "apple_health_weekly_report"

_HEALTH_DETAIL_KEYWORDS = (
    "健康",
    "apple health",
    "healthkit",
    "睡眠",
    "睡了",
    "睡得",
    "熬夜",
    "失眠",
    "深睡",
    "浅睡",
    "rem",
    "正念",
    "冥想",
    "步数",
    "走了",
    "步行",
    "跑步",
    "运动",
    "锻炼",
    "健身",
    "体能训练",
    "三环",
    "活动环",
    "卡路里",
    "热量",
    "消耗",
    "爬楼",
    "骑行",
    "游泳",
    "心率",
    "静息心率",
    "hrv",
    "心率变异",
    "血氧",
    "spo2",
    "血压",
    "血糖",
    "体温",
    "呼吸",
    "体重",
    "体脂",
    "bmi",
    "身高",
    "腰围",
    "瘦体重",
    "最大摄氧量",
    "vo2",
    "喝水",
    "饮水",
    "营养",
    "蛋白质",
    "碳水",
    "脂肪",
    "咖啡因",
    "饮食",
    "音量",
    "耳机",
    "听力",
    "日光",
    "晒太阳",
    "累",
    "疲劳",
    "疲惫",
    "精力",
    "恢复",
    "身体",
    "体检",
    "sleep",
    "steps",
    "workout",
    "exercise",
    "calories",
    "heart rate",
    "weight",
    "health",
    "fitness",
)


def is_health_detailed_query(text: str) -> bool:
    lower = text.strip().lower()
    if not lower:
        return False
    return any(kw in lower for kw in _HEALTH_DETAIL_KEYWORDS)


async def _get_setting_json(db: AsyncSession, user_id: str, key: str) -> dict | None:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == key,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        return None
    try:
        parsed = json.loads(row.value_json)
        return parsed if isinstance(parsed, dict) else None
    except Exception:
        return None


async def _upsert_setting_json(
    db: AsyncSession, user_id: str, key: str, payload: dict
) -> None:
    raw_json = json.dumps(payload, ensure_ascii=False, default=str)
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == key,
        )
    )
    row = res.scalar_one_or_none()
    if row is None:
        row = AppSetting(user_id=user_id, key=key, value_json=raw_json)
        db.add(row)
    else:
        row.value_json = raw_json
    await db.commit()


async def _delete_setting(db: AsyncSession, user_id: str, key: str) -> None:
    res = await db.execute(
        select(AppSetting).where(
            AppSetting.user_id == user_id,
            AppSetting.key == key,
        )
    )
    row = res.scalar_one_or_none()
    if row is not None:
        await db.delete(row)
        await db.commit()


def _parse_state(config_raw: dict | None, snap_raw: dict | None) -> AppleHealthStateOut:
    is_enabled = bool((config_raw or {}).get("is_enabled", False))
    if not snap_raw:
        return AppleHealthStateOut(is_enabled=is_enabled, has_data=False)

    try:
        profile = AppleHealthProfile(**(snap_raw.get("profile") or {}))
    except Exception:
        profile = AppleHealthProfile()

    daily_list: list[AppleHealthDailySummary] = []
    for item in snap_raw.get("daily_summaries") or []:
        try:
            daily_list.append(AppleHealthDailySummary(**item))
        except Exception:
            continue
    daily_list.sort(key=lambda d: d.date, reverse=True)

    metrics_list: list[AppleHealthMetricItem] = []
    for item in snap_raw.get("latest_metrics") or []:
        try:
            metrics_list.append(AppleHealthMetricItem(**item))
        except Exception:
            continue

    workouts_list: list[AppleHealthWorkout] = []
    for item in snap_raw.get("recent_workouts") or []:
        try:
            workouts_list.append(AppleHealthWorkout(**item))
        except Exception:
            continue
    workouts_list.sort(key=lambda w: w.start_at, reverse=True)

    synced_at: datetime | None = None
    raw_synced = snap_raw.get("synced_at")
    if isinstance(raw_synced, str) and raw_synced:
        try:
            synced_at = datetime.fromisoformat(raw_synced.replace("Z", "+00:00"))
        except Exception:
            synced_at = None

    has_data = bool(
        daily_list
        or metrics_list
        or workouts_list
        or any(
            [
                profile.biological_sex,
                profile.age is not None,
                profile.blood_type,
                profile.height_cm is not None,
                profile.latest_weight_kg is not None,
            ]
        )
    )

    return AppleHealthStateOut(
        is_enabled=is_enabled,
        has_data=has_data,
        synced_at=synced_at,
        device_name=str(snap_raw.get("device_name") or ""),
        days_covered=len(daily_list),
        profile=profile,
        today=daily_list[0] if daily_list else None,
        daily_summaries=daily_list,
        latest_metrics=metrics_list,
        recent_workouts=workouts_list,
    )


async def get_apple_health_state(
    db: AsyncSession, user_id: str
) -> AppleHealthStateOut:
    cfg_raw = await _get_setting_json(db, user_id, APPLE_HEALTH_CONFIG_KEY)
    snap_raw = await _get_setting_json(db, user_id, APPLE_HEALTH_SNAPSHOT_KEY)
    return _parse_state(cfg_raw, snap_raw)


async def set_apple_health_enabled(
    db: AsyncSession, user_id: str, is_enabled: bool
) -> AppleHealthStateOut:
    await _upsert_setting_json(
        db, user_id, APPLE_HEALTH_CONFIG_KEY, {"is_enabled": bool(is_enabled)}
    )
    return await get_apple_health_state(db, user_id)


async def sync_apple_health_snapshot(
    db: AsyncSession, user_id: str, payload: AppleHealthSyncRequest
) -> AppleHealthStateOut:
    synced_at = payload.synced_at or datetime.now(timezone.utc)
    if synced_at.tzinfo is None:
        synced_at = synced_at.replace(tzinfo=timezone.utc)

    sorted_days = sorted(payload.daily_summaries, key=lambda d: d.date, reverse=True)[:31]
    sorted_workouts = sorted(
        payload.recent_workouts, key=lambda w: w.start_at, reverse=True
    )[:60]

    snap_dict = {
        "device_name": payload.device_name.strip()[:120],
        "timezone": payload.timezone.strip()[:64] or "Asia/Shanghai",
        "synced_at": synced_at.isoformat(),
        "profile": payload.profile.model_dump(mode="json"),
        "daily_summaries": [d.model_dump(mode="json") for d in sorted_days],
        "latest_metrics": [m.model_dump(mode="json") for m in payload.latest_metrics[:80]],
        "recent_workouts": [w.model_dump(mode="json") for w in sorted_workouts],
    }

    await _upsert_setting_json(db, user_id, APPLE_HEALTH_SNAPSHOT_KEY, snap_dict)

    # Auto-enable on first sync if config doesn't exist yet
    existing_cfg = await _get_setting_json(db, user_id, APPLE_HEALTH_CONFIG_KEY)
    if existing_cfg is None:
        await _upsert_setting_json(
            db, user_id, APPLE_HEALTH_CONFIG_KEY, {"is_enabled": True}
        )

    state = await get_apple_health_state(db, user_id)
    if state.has_data:
        try:
            await summarize_apple_health_records(
                db,
                user_id=user_id,
                use_ai=False,
                force_recreate=False,
                state_override=state,
            )
        except Exception as exc:
            logger.warning("Auto health record summarization skipped: %s", exc)
    return state


async def clear_apple_health_data(
    db: AsyncSession, user_id: str
) -> AppleHealthStateOut:
    await _delete_setting(db, user_id, APPLE_HEALTH_SNAPSHOT_KEY)
    await _delete_setting(db, user_id, APPLE_HEALTH_WEEKLY_REPORT_KEY)
    return await get_apple_health_state(db, user_id)


# ============================================================================
# Health Weekly Report (Statistical Baseline + Cached AI Generation)
# ============================================================================


def _avg_non_none(values: list[float | int | None]) -> float | None:
    nums = [float(v) for v in values if v is not None]
    if not nums:
        return None
    return sum(nums) / len(nums)


def _format_hours_hm(hours: float) -> str:
    total_minutes = max(0, int(round(hours * 60)))
    h = total_minutes // 60
    m = total_minutes % 60
    if h == 0:
        return f"{m} 分钟"
    if m == 0:
        return f"{h} 小时"
    return f"{h} 小时 {m} 分钟"


def _compute_statistical_weekly_report(
    state: AppleHealthStateOut,
    tz_name: str = "Asia/Shanghai",
) -> AppleHealthWeeklyReportOut | None:
    if not state.has_data or not state.daily_summaries:
        return None

    # daily_summaries is sorted descending by date (YYYY-MM-DD)
    recent_7 = state.daily_summaries[:7]
    prev_7 = state.daily_summaries[7:14]

    end_date = recent_7[0].date
    start_date = recent_7[-1].date
    week_key = f"{start_date}..{end_date}"
    short_end = end_date[5:] if len(end_date) >= 10 else end_date
    title = f"健康周报 · {start_date} ~ {short_end}"

    sleep_avg = _avg_non_none([d.sleep_hours for d in recent_7])
    prev_sleep = _avg_non_none([d.sleep_hours for d in prev_7])
    steps_avg = _avg_non_none([d.steps for d in recent_7])
    prev_steps = _avg_non_none([d.steps for d in prev_7])
    rhr_avg = _avg_non_none([d.resting_heart_rate or d.heart_rate_avg for d in recent_7])
    prev_rhr = _avg_non_none([d.resting_heart_rate or d.heart_rate_avg for d in prev_7])
    hrv_avg = _avg_non_none([d.hrv_ms for d in recent_7])
    prev_hrv = _avg_non_none([d.hrv_ms for d in prev_7])
    active_kcal_avg = _avg_non_none([d.active_energy_kcal for d in recent_7])

    preview_parts: list[str] = []
    highlights: list[str] = []
    md_lines: list[str] = [
        f"## 周期概览（{start_date} 至 {end_date}）",
        "",
        f"本周期共收录 **{len(recent_7)} 天** Apple 健康数据，以下为关键体征与活动趋势汇总：",
        "",
    ]

    if sleep_avg is not None:
        sleep_text = f"平均每晚睡眠 **{_format_hours_hm(sleep_avg)}**"
        delta_text = ""
        if prev_sleep is not None:
            diff_min = int(round((sleep_avg - prev_sleep) * 60))
            if abs(diff_min) >= 3:
                direction = "多" if diff_min > 0 else "少"
                delta_text = f"，比前一周{direction} {abs(diff_min)} 分钟"
            else:
                delta_text = "，与前一周基本持平"
        preview_parts.append(f"近 {len(recent_7)} 天平均每晚 {_format_hours_hm(sleep_avg)}{delta_text}")
        highlights.append(f"睡眠均值 {_format_hours_hm(sleep_avg)}{delta_text}")
        md_lines.append(f"- **睡眠**：{sleep_text}{delta_text}")

    if steps_avg is not None:
        steps_int = int(round(steps_avg))
        delta_text = ""
        if prev_steps is not None:
            diff_steps = int(round(steps_avg - prev_steps))
            if abs(diff_steps) >= 100:
                sign = "多" if diff_steps > 0 else "少"
                delta_text = f"（较前一周{sign} {abs(diff_steps):,} 步）"
        if not preview_parts:
            preview_parts.append(f"日均步行 {steps_int:,} 步{delta_text}")
        else:
            preview_parts.append(f"日均 {steps_int:,} 步")
        highlights.append(f"日均步数 {steps_int:,} 步{delta_text}")
        md_lines.append(f"- **步数**：日均 **{steps_int:,} 步**{delta_text}")

    if rhr_avg is not None:
        rhr_int = int(round(rhr_avg))
        delta_text = ""
        if prev_rhr is not None:
            diff_rhr = int(round(rhr_avg - prev_rhr))
            if abs(diff_rhr) >= 1:
                sign = "+" if diff_rhr > 0 else ""
                delta_text = f"（环比 {sign}{diff_rhr} 次/分）"
        highlights.append(f"静息心率均值 {rhr_int} 次/分{delta_text}")
        md_lines.append(f"- **静息心率**：均值 **{rhr_int} 次/分**{delta_text}")

    if hrv_avg is not None:
        hrv_int = int(round(hrv_avg))
        delta_text = ""
        if prev_hrv is not None:
            diff_hrv = int(round(hrv_avg - prev_hrv))
            if abs(diff_hrv) >= 1:
                sign = "+" if diff_hrv > 0 else ""
                delta_text = f"（环比 {sign}{diff_hrv} 毫秒）"
        highlights.append(f"HRV 均值 {hrv_int} 毫秒{delta_text}")
        md_lines.append(f"- **HRV（心率变异性）**：均值 **{hrv_int} 毫秒**{delta_text}")

    if active_kcal_avg is not None:
        md_lines.append(f"- **活动能量**：日均消耗 **{int(round(active_kcal_avg))} 千卡**")

    # Workouts within this window (convert UTC start_at to user's local timezone)
    try:
        local_tz = ZoneInfo(tz_name or "Asia/Shanghai")
    except Exception:
        local_tz = timezone.utc

    def _workout_local_dt(dt: datetime) -> datetime:
        if dt.tzinfo is None:
            return dt.replace(tzinfo=timezone.utc).astimezone(local_tz)
        return dt.astimezone(local_tz)

    recent_workouts = [
        w for w in state.recent_workouts if _workout_local_dt(w.start_at).strftime("%Y-%m-%d") >= start_date
    ]
    if recent_workouts:
        total_min = int(round(sum(w.duration_minutes for w in recent_workouts)))
        md_lines.extend(
            [
                "",
                "## 体能训练",
                "",
                f"本周期记录 **{len(recent_workouts)} 次**训练，累计 **{total_min} 分钟**：",
                "",
            ]
        )
        for w in recent_workouts[:6]:
            extra = f" · {int(round(w.energy_kcal))} 千卡" if w.energy_kcal is not None else ""
            md_lines.append(
                f"- {_workout_local_dt(w.start_at).strftime('%m-%d %H:%M')} · **{w.activity_type}**（{int(round(w.duration_minutes))} 分钟{extra}）"
            )

    md_lines.extend(
        [
            "",
            "> 以上为基于 Apple 健康数据的自动统计摘要，点击右上角「AI 生成」可获取更深入的节律解读与个性化建议。",
        ]
    )

    preview = "，".join(preview_parts) if preview_parts else f"已汇总 {start_date} 至 {end_date} 共 {len(recent_7)} 天健康数据。"
    return AppleHealthWeeklyReportOut(
        week_key=week_key,
        start_date=start_date,
        end_date=end_date,
        title=title,
        preview=preview,
        summary_markdown="\n".join(md_lines),
        highlights=highlights[:4],
        is_ai_generated=False,
        generated_at=state.synced_at or datetime.now(timezone.utc),
    )


async def get_apple_health_weekly_report(
    db: AsyncSession, user_id: str
) -> AppleHealthWeeklyReportOut | None:
    state = await get_apple_health_state(db, user_id=user_id)
    baseline = _compute_statistical_weekly_report(state)
    if baseline is None:
        return None

    cached = await _get_setting_json(db, user_id, APPLE_HEALTH_WEEKLY_REPORT_KEY)
    if cached and cached.get("week_key") == baseline.week_key:
        try:
            return AppleHealthWeeklyReportOut(**cached)
        except Exception:
            pass
    return baseline


async def generate_apple_health_weekly_report(
    db: AsyncSession,
    user_id: str,
    user_name: str = "朋友",
    tz_name: str = "Asia/Shanghai",
    health_memories_text: str = "",
    provider: ProviderSpec | None = None,
    force: bool = True,
    router: LLMRouter = llm_router,
) -> AppleHealthWeeklyReportOut | None:
    state = await get_apple_health_state(db, user_id=user_id)
    baseline = _compute_statistical_weekly_report(state)
    if baseline is None:
        return None

    if not force:
        cached = await _get_setting_json(db, user_id, APPLE_HEALTH_WEEKLY_REPORT_KEY)
        if cached and cached.get("week_key") == baseline.week_key and cached.get("is_ai_generated"):
            try:
                return AppleHealthWeeklyReportOut(**cached)
            except Exception:
                pass

    if provider is None or not provider.api_key.strip():
        return baseline

    health_context = format_apple_health_for_prompt(state, tz_name=tz_name, detailed=True)
    prompt = build_health_weekly_report_prompt(
        user_name=user_name,
        start_date=baseline.start_date,
        end_date=baseline.end_date,
        stats_markdown=baseline.summary_markdown,
        health_context=health_context,
        health_memories_text=health_memories_text,
    )

    try:
        raw = await router.complete_chat(
            provider,
            [
                {
                    "role": "system",
                    "content": "你是 Nomi，一位温和、专业、克制的个人健康生活顾问，擅长解读 Apple 健康趋势。",
                },
                {"role": "user", "content": prompt},
            ],
            temperature=0.4,
        )
        start_idx = raw.find("{")
        end_idx = raw.rfind("}")
        if start_idx == -1 or end_idx <= start_idx:
            return baseline
        parsed = json.loads(raw[start_idx : end_idx + 1])
        if not isinstance(parsed, dict):
            return baseline

        report = AppleHealthWeeklyReportOut(
            week_key=baseline.week_key,
            start_date=baseline.start_date,
            end_date=baseline.end_date,
            title=str(parsed.get("title") or baseline.title).strip()[:120],
            preview=str(parsed.get("preview") or baseline.preview).strip()[:200],
            summary_markdown=str(
                parsed.get("summary_markdown") or baseline.summary_markdown
            ).strip(),
            highlights=[
                str(h).strip()
                for h in (parsed.get("highlights") or baseline.highlights)
                if str(h).strip()
            ][:5],
            is_ai_generated=True,
            generated_at=datetime.now(timezone.utc),
        )
        await _upsert_setting_json(
            db,
            user_id,
            APPLE_HEALTH_WEEKLY_REPORT_KEY,
            report.model_dump(mode="json"),
        )
        return report
    except Exception as exc:
        logger.warning("AI health weekly report generation failed, returning baseline: %s", exc)
        return baseline


# ============================================================================
# Historical Health Records Auto-Summarization (into MemoryItem category='health')
# ============================================================================


def _min_max_avg(values: list[float | int | None]) -> tuple[float, float, float, int] | None:
    nums = [float(v) for v in values if v is not None]
    if not nums:
        return None
    return (min(nums), max(nums), sum(nums) / len(nums), len(nums))


def _build_statistical_health_record_drafts(
    state: AppleHealthStateOut,
) -> list[dict[str, str | int]]:
    if not state.has_data:
        return []

    days = state.daily_summaries  # newest first
    date_end = days[0].date if days else ""
    date_start = days[-1].date if days else ""
    window_str = f"{date_start} → {date_end}" if date_start and date_end else "近期同步"
    source_str = f"{state.device_name} / Apple Health" if state.device_name else "Apple Health / HealthKit"

    drafts: list[dict[str, str | int]] = []

    # 1. Sleep baseline
    sleep_stats = _min_max_avg([d.sleep_hours for d in days])
    in_bed_stats = _min_max_avg([d.sleep_in_bed_hours for d in days])
    deep_stats = _min_max_avg([d.sleep_deep_hours for d in days])
    rem_stats = _min_max_avg([d.sleep_rem_hours for d in days])
    core_stats = _min_max_avg([d.sleep_core_hours for d in days])
    awake_stats = _min_max_avg([d.sleep_awake_hours for d in days])
    mindful_stats = _min_max_avg([d.mindful_minutes for d in days if d.mindful_minutes and d.mindful_minutes > 0])

    if sleep_stats is not None or in_bed_stats is not None:
        night_count = sleep_stats[3] if sleep_stats else (in_bed_stats[3] if in_bed_stats else 0)
        lines: list[str] = [
            f"睡眠基线（{source_str}）",
            "",
            f"数据窗口 **{window_str}**，共覆盖 **{night_count} 个夜晚**的被动采集记录。",
            "",
            "### 核心睡眠指标",
        ]
        if sleep_stats is not None:
            mn, mx, avg, _ = sleep_stats
            lines.append(
                f"- **平均睡眠时长**：{_format_hours_hm(avg)}（区间 {_format_hours_hm(mn)} ~ {_format_hours_hm(mx)}）"
            )
        if in_bed_stats is not None:
            lines.append(f"- **平均在床时长**：{_format_hours_hm(in_bed_stats[2])}")
        eff_vals = [
            min(100.0, (d.sleep_hours / d.sleep_in_bed_hours) * 100.0)
            for d in days
            if d.sleep_hours is not None and d.sleep_in_bed_hours and d.sleep_in_bed_hours > 0.1
        ]
        if eff_vals:
            avg_eff = sum(eff_vals) / len(eff_vals)
            lines.append(f"- **平均睡眠效率**：{avg_eff:.1f}%")
        if awake_stats is not None:
            lines.append(f"- **夜间清醒均值**：{_format_hours_hm(awake_stats[2])}")

        stage_parts: list[str] = []
        if deep_stats is not None:
            stage_parts.append(f"深睡 {_format_hours_hm(deep_stats[2])}")
        if rem_stats is not None:
            stage_parts.append(f"REM {_format_hours_hm(rem_stats[2])}")
        if core_stats is not None:
            stage_parts.append(f"核心睡眠 {_format_hours_hm(core_stats[2])}")
        if stage_parts:
            lines.append(f"- **睡眠阶段分布**：{' · '.join(stage_parts)}")
        if mindful_stats is not None:
            lines.append(f"- **正念练习**：记录 {mindful_stats[3]} 天，日均 {int(round(mindful_stats[2]))} 分钟")

        drafts.append(
            {
                "key": "auto_health:sleep",
                "title": "睡眠基线",
                "importance": 4,
                "content": "\n".join(lines),
            }
        )

    # 2. Recovery & Vitals baseline
    rhr_stats = _min_max_avg([d.resting_heart_rate for d in days])
    hr_stats = _min_max_avg([d.heart_rate_avg for d in days])
    hrv_stats = _min_max_avg([d.hrv_ms for d in days])
    spo2_stats = _min_max_avg([d.spo2_pct for d in days])
    resp_stats = _min_max_avg([d.respiratory_rate for d in days])
    wrist_temp_stats = _min_max_avg([d.wrist_temp_c for d in days])
    body_temp_stats = _min_max_avg([d.body_temp_c for d in days])
    env_db_stats = _min_max_avg([d.env_audio_db for d in days])
    vo2_stats = _min_max_avg([d.vo2_max for d in days])

    if any(
        s is not None
        for s in (rhr_stats, hr_stats, hrv_stats, spo2_stats, resp_stats, wrist_temp_stats, body_temp_stats, env_db_stats, vo2_stats)
    ):
        lines = [
            f"恢复与心率基线（{source_str}）",
            "",
            f"数据窗口 **{window_str}**，用于衡量日常自主神经恢复、心肺基线与压力负荷。",
            "",
            "### 心肺与恢复基线",
        ]
        if rhr_stats is not None:
            mn, mx, avg, cnt = rhr_stats
            lines.append(
                f"- **静息心率**：均值 **{avg:.0f} 次/分**（范围 {mn:.0f}~{mx:.0f} 次/分，{cnt} 天）"
            )
        if hr_stats is not None:
            mn, mx, avg, cnt = hr_stats
            lines.append(f"- **日均心率**：均值 **{avg:.0f} 次/分**（范围 {mn:.0f}~{mx:.0f} 次/分）")
        if hrv_stats is not None:
            mn, mx, avg, cnt = hrv_stats
            lines.append(
                f"- **心率变异性 (HRV / SDNN)**：均值 **{avg:.0f} 毫秒**（范围 {mn:.0f}~{mx:.0f} 毫秒，{cnt} 天）"
            )
        if spo2_stats is not None:
            lines.append(f"- **血氧饱和度 (SpO2)**：均值 **{spo2_stats[2]:.1f}%**（最低 {spo2_stats[0]:.1f}%）")
        if resp_stats is not None:
            lines.append(
                f"- **呼吸频率**：均值 **{resp_stats[2]:.1f} 次/分**（范围 {resp_stats[0]:.1f}~{resp_stats[1]:.1f}）"
            )
        if wrist_temp_stats is not None:
            lines.append(f"- **皮肤 / 手腕睡眠温度**：均值 **{wrist_temp_stats[2]:.2f} °C**")
        elif body_temp_stats is not None:
            lines.append(f"- **体温**：均值 **{body_temp_stats[2]:.1f} °C**")
        if vo2_stats is not None:
            lines.append(f"- **最大摄氧量 (VO2Max)**：均值 **{vo2_stats[2]:.1f} mL/kg·min**")
        if env_db_stats is not None:
            lines.append(f"- **环境声音暴露**：均值 **{env_db_stats[2]:.0f} 分贝**")

        drafts.append(
            {
                "key": "auto_health:recovery-vitals",
                "title": "恢复与心率基线",
                "importance": 4,
                "content": "\n".join(lines),
            }
        )

    # 3. Activity & Workouts habits
    steps_stats = _min_max_avg([d.steps for d in days])
    active_kcal_stats = _min_max_avg([d.active_energy_kcal for d in days])
    basal_kcal_stats = _min_max_avg([d.basal_energy_kcal for d in days])
    exercise_stats = _min_max_avg([d.exercise_minutes for d in days])
    distance_stats = _min_max_avg([d.distance_km for d in days])
    flights_stats = _min_max_avg([d.flights_climbed for d in days])
    workouts = state.recent_workouts

    if any(
        s is not None
        for s in (steps_stats, active_kcal_stats, exercise_stats, distance_stats)
    ) or workouts:
        lines = [
            f"活动与运动习惯（{source_str}）",
            "",
            f"数据窗口 **{window_str}**，汇总日常活动量与近期体能训练节奏。",
            "",
            "### 日常活动基线",
        ]
        if steps_stats is not None:
            mn, mx, avg, cnt = steps_stats
            lines.append(
                f"- **每日步数**：日均 **{int(round(avg)):,} 步**（区间 {int(round(mn)):,} ~ {int(round(mx)):,} 步，{cnt} 天）"
            )
        if active_kcal_stats is not None:
            lines.append(f"- **活动能量**：日均消耗 **{int(round(active_kcal_stats[2]))} 千卡**")
        if basal_kcal_stats is not None:
            lines.append(f"- **基础能量**：日均 **{int(round(basal_kcal_stats[2]))} 千卡**")
        if distance_stats is not None:
            lines.append(f"- **步行与跑步距离**：日均 **{distance_stats[2]:.2f} 公里**")
        if exercise_stats is not None:
            lines.append(f"- **锻炼时长**：日均 **{int(round(exercise_stats[2]))} 分钟**")
        if flights_stats is not None and flights_stats[2] > 0:
            lines.append(f"- **爬楼层数**：日均 **{flights_stats[2]:.1f} 层**")

        if workouts:
            by_type: dict[str, list[AppleHealthWorkout]] = {}
            for w in workouts:
                by_type.setdefault(w.activity_type, []).append(w)
            sorted_types = sorted(by_type.items(), key=lambda kv: len(kv[1]), reverse=True)
            total_min = int(round(sum(w.duration_minutes for w in workouts)))
            lines.extend(
                [
                    "",
                    "### 近期体能训练",
                    f"- 近期共记录 **{len(workouts)} 次**训练，累计 **{total_min} 分钟**。",
                ]
            )
            for act_type, ws in sorted_types[:5]:
                avg_dur = int(round(sum(w.duration_minutes for w in ws) / len(ws)))
                lines.append(f"- **{act_type}**：{len(ws)} 次，单次平均 {avg_dur} 分钟")

        drafts.append(
            {
                "key": "auto_health:activity-workouts",
                "title": "活动与运动习惯",
                "importance": 4,
                "content": "\n".join(lines),
            }
        )

    # 4. Body Profile & Nutrition (only if body profile or nutrition data exists)
    p = state.profile
    water_stats = _min_max_avg([d.water_ml for d in days if d.water_ml and d.water_ml > 0])
    diet_stats = _min_max_avg([d.dietary_energy_kcal for d in days if d.dietary_energy_kcal and d.dietary_energy_kcal > 0])
    caffeine_stats = _min_max_avg([d.caffeine_mg for d in days if d.caffeine_mg and d.caffeine_mg > 0])
    has_profile_fields = any(
        [
            p.biological_sex,
            p.age is not None,
            p.blood_type,
            p.height_cm is not None,
            p.latest_weight_kg is not None,
            p.latest_bmi is not None,
            p.latest_body_fat_pct is not None,
        ]
    )
    if has_profile_fields or water_stats or diet_stats or caffeine_stats:
        lines = [
            f"身体基础体征（{source_str}）",
            "",
            "### 身体测量与档案",
        ]
        basics: list[str] = []
        if p.biological_sex:
            basics.append(p.biological_sex)
        if p.age is not None:
            basics.append(f"{p.age} 岁")
        if p.blood_type:
            basics.append(f"血型 {p.blood_type}")
        if basics:
            lines.append("- **基础档案**：" + " · ".join(basics))
        if p.height_cm is not None:
            lines.append(f"- **身高**：{_fmt_num(p.height_cm, ' cm', 1)}")
        if p.latest_weight_kg is not None:
            lines.append(f"- **体重**：{_fmt_num(p.latest_weight_kg, ' kg', 1)}")
        if p.latest_bmi is not None:
            lines.append(f"- **BMI**：{_fmt_num(p.latest_bmi, '', 1)}")
        if p.latest_body_fat_pct is not None:
            lines.append(f"- **体脂率**：{_fmt_num(p.latest_body_fat_pct, '%', 1)}")
        if water_stats is not None:
            lines.append(f"- **饮水量**：记录日均值 **{int(round(water_stats[2]))} mL**")
        if diet_stats is not None:
            lines.append(f"- **饮食摄入**：记录日均值 **{int(round(diet_stats[2]))} 千卡**")
        if caffeine_stats is not None:
            lines.append(f"- **咖啡因**：记录日均值 **{int(round(caffeine_stats[2]))} mg**")

        drafts.append(
            {
                "key": "auto_health:body-profile",
                "title": "身体基础体征",
                "importance": 3,
                "content": "\n".join(lines),
            }
        )

    return drafts


async def summarize_apple_health_records(
    db: AsyncSession,
    user_id: str,
    user_name: str = "朋友",
    tz_name: str = "Asia/Shanghai",
    use_ai: bool = False,
    force_recreate: bool = False,
    provider: ProviderSpec | None = None,
    state_override: AppleHealthStateOut | None = None,
    router: LLMRouter = llm_router,
) -> list[MemoryItemOut]:
    """Automatically synthesize historical Apple Health data into structured 'health' MemoryItems."""
    state = state_override or await get_apple_health_state(db, user_id=user_id)
    drafts = _build_statistical_health_record_drafts(state)
    if not drafts:
        return []

    if use_ai and provider is not None and provider.api_key.strip():
        try:
            drafts_payload = [
                {"key": d["key"], "title": d["title"], "content": d["content"]}
                for d in drafts
            ]
            health_context = format_apple_health_for_prompt(state, tz_name=tz_name, detailed=True)
            prompt = build_health_records_synthesis_prompt(
                user_name=user_name,
                drafts_json=json.dumps(drafts_payload, ensure_ascii=False, indent=2),
                health_context=health_context,
            )
            raw = await router.complete_chat(
                provider,
                [
                    {
                        "role": "system",
                        "content": "你是 Nomi，擅长将 Apple Health 历史数据整理为精准、清晰、温暖的长期健康基线档案。",
                    },
                    {"role": "user", "content": prompt},
                ],
                temperature=0.3,
            )
            start_idx = raw.find("[")
            end_idx = raw.rfind("]")
            if start_idx != -1 and end_idx > start_idx:
                parsed = json.loads(raw[start_idx : end_idx + 1])
                if isinstance(parsed, list):
                    ai_by_key = {
                        str(entry.get("key", "")).strip(): entry
                        for entry in parsed
                        if isinstance(entry, dict) and entry.get("content")
                    }
                    for draft in drafts:
                        ai_entry = ai_by_key.get(str(draft["key"]))
                        if ai_entry:
                            ai_title = str(ai_entry.get("title") or draft["title"]).strip()[:160]
                            ai_content = str(ai_entry.get("content") or draft["content"]).strip()
                            if ai_title:
                                draft["title"] = ai_title
                            if ai_content:
                                draft["content"] = ai_content
        except Exception as exc:
            logger.warning("AI health record synthesis failed, using statistical drafts: %s", exc)

    results: list[MemoryItemOut] = []
    for draft in drafts:
        saved = await upsert_system_memory(
            db,
            user_id=user_id,
            source_key=str(draft["key"]),
            category="health",
            title=str(draft["title"]),
            content=str(draft["content"]),
            importance=int(draft["importance"]),
            force_recreate=force_recreate,
            provider=provider if use_ai else None,
            router=router,
        )
        if saved is not None:
            results.append(saved)
    return results


# ============================================================================
# Prompt Formatting
# ============================================================================


def _fmt_num(val: float | int | None, unit: str = "", digits: int = 1) -> str:
    if val is None:
        return ""
    if isinstance(val, int):
        return f"{val}{unit}"
    rounded = round(float(val), digits)
    text = f"{rounded:.{digits}f}".rstrip("0").rstrip(".") if digits > 0 else str(round(rounded))
    return f"{text}{unit}"


def _format_day_line(d: AppleHealthDailySummary, verbose: bool = True) -> str:
    parts: list[str] = []
    if d.steps is not None:
        parts.append(f"步数 {d.steps}")
    if d.active_energy_kcal is not None:
        goal = f"/{_fmt_num(d.move_goal_kcal, '', 0)}" if d.move_goal_kcal else ""
        parts.append(f"活动 {_fmt_num(d.active_energy_kcal, '', 0)}{goal}千卡")
    if d.exercise_minutes is not None:
        goal = f"/{_fmt_num(d.exercise_goal_min, '', 0)}" if d.exercise_goal_min else ""
        parts.append(f"锻炼 {_fmt_num(d.exercise_minutes, '', 0)}{goal}分钟")
    if d.stand_hours is not None:
        goal = f"/{d.stand_goal_hours}" if d.stand_goal_hours else ""
        parts.append(f"站立 {d.stand_hours}{goal}小时")
    elif d.stand_minutes is not None:
        parts.append(f"站立 {_fmt_num(d.stand_minutes, '分钟', 0)}")
    if d.distance_km is not None and d.distance_km > 0:
        parts.append(f"步行跑步 {_fmt_num(d.distance_km, 'km', 2)}")
    if d.sleep_hours is not None:
        stages: list[str] = []
        if d.sleep_deep_hours is not None:
            stages.append(f"深睡{_fmt_num(d.sleep_deep_hours, 'h', 1)}")
        if d.sleep_rem_hours is not None:
            stages.append(f"REM{_fmt_num(d.sleep_rem_hours, 'h', 1)}")
        if d.sleep_core_hours is not None:
            stages.append(f"核心{_fmt_num(d.sleep_core_hours, 'h', 1)}")
        stage_str = f"（{'/'.join(stages)}）" if stages and verbose else ""
        parts.append(f"睡眠 {_fmt_num(d.sleep_hours, 'h', 1)}{stage_str}")
    if d.resting_heart_rate is not None:
        parts.append(f"静息心率 {_fmt_num(d.resting_heart_rate, 'bpm', 0)}")
    if d.heart_rate_avg is not None:
        hr_range = ""
        if d.heart_rate_min is not None and d.heart_rate_max is not None and verbose:
            hr_range = f"（{_fmt_num(d.heart_rate_min, '', 0)}~{_fmt_num(d.heart_rate_max, '', 0)}）"
        parts.append(f"心率均值 {_fmt_num(d.heart_rate_avg, 'bpm', 0)}{hr_range}")
    if d.hrv_ms is not None:
        parts.append(f"HRV {_fmt_num(d.hrv_ms, 'ms', 0)}")
    if d.spo2_pct is not None:
        parts.append(f"血氧 {_fmt_num(d.spo2_pct, '%', 1)}")

    if verbose:
        if d.flights_climbed is not None and d.flights_climbed > 0:
            parts.append(f"爬楼 {d.flights_climbed}层")
        if d.cycling_km is not None and d.cycling_km > 0:
            parts.append(f"骑行 {_fmt_num(d.cycling_km, 'km', 2)}")
        if d.swimming_km is not None and d.swimming_km > 0:
            parts.append(f"游泳 {_fmt_num(d.swimming_km, 'km', 2)}")
        if d.basal_energy_kcal is not None:
            parts.append(f"静息消耗 {_fmt_num(d.basal_energy_kcal, '千卡', 0)}")
        if d.walking_heart_rate_avg is not None:
            parts.append(f"步行心率 {_fmt_num(d.walking_heart_rate_avg, 'bpm', 0)}")
        if d.respiratory_rate is not None:
            parts.append(f"呼吸 {_fmt_num(d.respiratory_rate, '次/分', 1)}")
        if d.wrist_temp_c is not None:
            parts.append(f"手腕睡眠体温 {_fmt_num(d.wrist_temp_c, '°C', 2)}")
        if d.body_temp_c is not None:
            parts.append(f"体温 {_fmt_num(d.body_temp_c, '°C', 1)}")
        if d.blood_pressure_systolic is not None and d.blood_pressure_diastolic is not None:
            parts.append(
                f"血压 {_fmt_num(d.blood_pressure_systolic, '', 0)}/{_fmt_num(d.blood_pressure_diastolic, 'mmHg', 0)}"
            )
        if d.blood_glucose_mmol is not None:
            parts.append(f"血糖 {_fmt_num(d.blood_glucose_mmol, 'mmol/L', 1)}")
        if d.mindful_minutes is not None and d.mindful_minutes > 0:
            parts.append(f"正念 {_fmt_num(d.mindful_minutes, '分钟', 0)}")
        if d.water_ml is not None and d.water_ml > 0:
            parts.append(f"饮水 {_fmt_num(d.water_ml, 'mL', 0)}")
        if d.dietary_energy_kcal is not None and d.dietary_energy_kcal > 0:
            parts.append(f"饮食摄入 {_fmt_num(d.dietary_energy_kcal, '千卡', 0)}")
        if d.protein_g is not None and d.protein_g > 0:
            parts.append(f"蛋白质 {_fmt_num(d.protein_g, 'g', 0)}")
        if d.carbs_g is not None and d.carbs_g > 0:
            parts.append(f"碳水 {_fmt_num(d.carbs_g, 'g', 0)}")
        if d.fat_g is not None and d.fat_g > 0:
            parts.append(f"脂肪 {_fmt_num(d.fat_g, 'g', 0)}")
        if d.caffeine_mg is not None and d.caffeine_mg > 0:
            parts.append(f"咖啡因 {_fmt_num(d.caffeine_mg, 'mg', 0)}")
        if d.daylight_minutes is not None and d.daylight_minutes > 0:
            parts.append(f"日光 {_fmt_num(d.daylight_minutes, '分钟', 0)}")
        if d.headphone_audio_db is not None:
            parts.append(f"耳机音量 {_fmt_num(d.headphone_audio_db, 'dB', 0)}")
        if d.env_audio_db is not None:
            parts.append(f"环境音量 {_fmt_num(d.env_audio_db, 'dB', 0)}")
        if d.vo2_max is not None:
            parts.append(f"VO2Max {_fmt_num(d.vo2_max, '', 1)}")
        for k, v in (d.extra_metrics or {}).items():
            if v:
                parts.append(f"{k} {v}")

    if not parts:
        return ""
    return f"- {d.date}：" + "，".join(parts)


def format_apple_health_for_prompt(
    state: AppleHealthStateOut | None,
    tz_name: str = "Asia/Shanghai",
    detailed: bool = True,
) -> str:
    if state is None or not state.is_enabled or not state.has_data:
        return ""

    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc

    lines: list[str] = []
    if state.synced_at is not None:
        synced_local = (
            state.synced_at
            if state.synced_at.tzinfo
            else state.synced_at.replace(tzinfo=timezone.utc)
        ).astimezone(tz)
        dev = f"（来自 {state.device_name}）" if state.device_name else ""
        lines.append(f"- 同步时间：{synced_local.strftime('%Y-%m-%d %H:%M')}{dev}")

    # Profile summary
    p = state.profile
    prof_parts: list[str] = []
    if p.biological_sex:
        prof_parts.append(p.biological_sex)
    if p.age is not None:
        prof_parts.append(f"{p.age}岁")
    if p.blood_type:
        prof_parts.append(f"血型{p.blood_type}")
    if p.height_cm is not None:
        prof_parts.append(f"身高 {_fmt_num(p.height_cm, 'cm', 1)}")
    if p.latest_weight_kg is not None:
        prof_parts.append(f"体重 {_fmt_num(p.latest_weight_kg, 'kg', 1)}")
    if p.latest_bmi is not None:
        prof_parts.append(f"BMI {_fmt_num(p.latest_bmi, '', 1)}")
    if p.latest_body_fat_pct is not None:
        prof_parts.append(f"体脂 {_fmt_num(p.latest_body_fat_pct, '%', 1)}")
    if prof_parts:
        lines.append("- 基础体征：" + " · ".join(prof_parts))

    if not detailed:
        # Concise snapshot for general non-health chat turns (today + yesterday + latest workout)
        for day in state.daily_summaries[:2]:
            line = _format_day_line(day, verbose=False)
            if line:
                lines.append(line)
        if state.recent_workouts:
            w = state.recent_workouts[0]
            w_start = (
                w.start_at if w.start_at.tzinfo else w.start_at.replace(tzinfo=timezone.utc)
            ).astimezone(tz)
            w_bits = [f"{w.activity_type} {_fmt_num(w.duration_minutes, '分钟', 0)}"]
            if w.energy_kcal is not None:
                w_bits.append(f"{_fmt_num(w.energy_kcal, '千卡', 0)}")
            if w.distance_km is not None and w.distance_km > 0:
                w_bits.append(f"{_fmt_num(w.distance_km, 'km', 2)}")
            lines.append(f"- 最近运动（{w_start.strftime('%m-%d %H:%M')}）：" + "，".join(w_bits))
        return "\n".join(lines)

    # Full detailed health context (up to 14 days + latest readings + recent workouts)
    day_lines = [
        line
        for day in state.daily_summaries[:14]
        if (line := _format_day_line(day, verbose=True))
    ]
    if day_lines:
        lines.append("### 近期每日健康数据")
        lines.extend(day_lines)

    if state.latest_metrics:
        metric_chunks: list[str] = []
        for m in state.latest_metrics[:30]:
            t_str = ""
            if m.recorded_at is not None:
                rec_local = (
                    m.recorded_at
                    if m.recorded_at.tzinfo
                    else m.recorded_at.replace(tzinfo=timezone.utc)
                ).astimezone(tz)
                t_str = f"({rec_local.strftime('%m-%d %H:%M')})"
            metric_chunks.append(f"{m.label}: {m.value_text}{t_str}")
        lines.append("### 最新单项指标读数")
        lines.append("- " + "；".join(metric_chunks))

    if state.recent_workouts:
        lines.append("### 近期体能训练记录")
        for w in state.recent_workouts[:12]:
            w_start = (
                w.start_at if w.start_at.tzinfo else w.start_at.replace(tzinfo=timezone.utc)
            ).astimezone(tz)
            bits = [f"{w.activity_type}", f"时长 {_fmt_num(w.duration_minutes, '分钟', 0)}"]
            if w.energy_kcal is not None:
                bits.append(f"消耗 {_fmt_num(w.energy_kcal, '千卡', 0)}")
            if w.distance_km is not None and w.distance_km > 0:
                bits.append(f"距离 {_fmt_num(w.distance_km, 'km', 2)}")
            lines.append(f"- {w_start.strftime('%Y-%m-%d %H:%M')}：" + "，".join(bits))

    return "\n".join(lines)
