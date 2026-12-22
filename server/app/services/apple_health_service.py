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
from app.schemas import (
    AppleHealthDailySummary,
    AppleHealthMetricItem,
    AppleHealthProfile,
    AppleHealthStateOut,
    AppleHealthSyncRequest,
    AppleHealthWorkout,
)

logger = logging.getLogger(__name__)

APPLE_HEALTH_CONFIG_KEY = "apple_health_config"
APPLE_HEALTH_SNAPSHOT_KEY = "apple_health_snapshot"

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

    return await get_apple_health_state(db, user_id)


async def clear_apple_health_data(
    db: AsyncSession, user_id: str
) -> AppleHealthStateOut:
    await _delete_setting(db, user_id, APPLE_HEALTH_SNAPSHOT_KEY)
    return await get_apple_health_state(db, user_id)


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
