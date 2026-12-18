"""Vehicle status ingestion.

Nomi does not talk to any carmaker backend directly. Status snapshots are pushed in from
legitimate, user-controlled sources (e.g. iOS Shortcuts automations, manual entry) via
``POST /api/vehicle/status``. Nomi stores them, derives alerts, and feeds the latest
snapshot into the morning briefing and chat context.
"""

from __future__ import annotations

import json
import logging
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.config import get_settings
from app.db.models import VehicleSnapshot
from app.schemas import VehicleSnapshotOut, VehicleStatusIngestRequest
from app.services.push_service import send_push_webhook
from app.services.settings_service import get_preferences

logger = logging.getLogger(__name__)

TIRE_LABELS = {"fl": "左前", "fr": "右前", "rl": "左后", "rr": "右后"}

# Snapshots older than this are flagged as stale in prompts.
STALE_AFTER_HOURS = 12


def _loads(raw: str, default):
    try:
        value = json.loads(raw)
    except Exception:
        return default
    return value if isinstance(value, type(default)) else default


def snapshot_to_out(item: VehicleSnapshot) -> VehicleSnapshotOut:
    return VehicleSnapshotOut(
        id=item.id,
        vehicle_name=item.vehicle_name,
        battery_percent=item.battery_percent,
        range_km=item.range_km,
        is_charging=item.is_charging,
        is_locked=item.is_locked,
        doors_open=item.doors_open,
        windows_open=item.windows_open,
        cabin_temp_c=item.cabin_temp_c,
        odometer_km=item.odometer_km,
        tire_pressure_bar={k: float(v) for k, v in _loads(item.tire_pressure_json, {}).items()},
        latitude=item.latitude,
        longitude=item.longitude,
        location_text=item.location_text,
        extra=_loads(item.extra_json, {}),
        alerts=[str(a) for a in _loads(item.alerts_json, [])],
        source=item.source,
        reported_at=item.reported_at,
        created_at=item.created_at,
    )


def compute_alerts(
    payload: VehicleStatusIngestRequest,
    low_battery_percent: float,
    low_tire_pressure_bar: float,
) -> list[str]:
    alerts: list[str] = []
    if (
        payload.battery_percent is not None
        and payload.battery_percent < low_battery_percent
        and payload.is_charging is not True
    ):
        alerts.append(f"电量偏低（{payload.battery_percent:.0f}%），建议尽快充电")
    if payload.is_locked is False:
        alerts.append("车辆未上锁")
    if payload.doors_open is True:
        alerts.append("有车门未关闭")
    if payload.windows_open is True:
        alerts.append("有车窗未关闭")
    low_tires = [
        f"{TIRE_LABELS.get(k, k)} {v:.1f}bar"
        for k, v in payload.tire_pressure_bar.items()
        if 0 < v < low_tire_pressure_bar
    ]
    if low_tires:
        alerts.append("胎压偏低：" + "、".join(low_tires))
    return alerts


def _alert_key(alert: str) -> str:
    # Compare alert *types*, not numbers, so 18% -> 15% does not re-trigger a push.
    return alert.split("（")[0].split("：")[0]


async def _latest_row(db: AsyncSession, vehicle_name: str | None = None) -> VehicleSnapshot | None:
    stmt = select(VehicleSnapshot)
    if vehicle_name is not None:
        stmt = stmt.where(VehicleSnapshot.vehicle_name == vehicle_name)
    res = await db.execute(stmt.order_by(VehicleSnapshot.reported_at.desc()).limit(1))
    return res.scalar_one_or_none()


async def ingest_vehicle_status(
    db: AsyncSession, payload: VehicleStatusIngestRequest
) -> VehicleSnapshotOut:
    cfg = get_settings()
    now = datetime.now(timezone.utc)
    vehicle_name = payload.vehicle_name.strip() or "我的车"
    reported_at = payload.reported_at or now
    if reported_at.tzinfo is None:
        reported_at = reported_at.replace(tzinfo=timezone.utc)

    previous = await _latest_row(db, vehicle_name)
    alerts = compute_alerts(
        payload,
        low_battery_percent=cfg.vehicle_low_battery_percent,
        low_tire_pressure_bar=cfg.vehicle_low_tire_pressure_bar,
    )

    item = VehicleSnapshot(
        vehicle_name=vehicle_name[:80],
        battery_percent=payload.battery_percent,
        range_km=payload.range_km,
        is_charging=payload.is_charging,
        is_locked=payload.is_locked,
        doors_open=payload.doors_open,
        windows_open=payload.windows_open,
        cabin_temp_c=payload.cabin_temp_c,
        odometer_km=payload.odometer_km,
        tire_pressure_json=json.dumps(payload.tire_pressure_bar, ensure_ascii=False),
        latitude=payload.latitude,
        longitude=payload.longitude,
        location_text=payload.location_text.strip(),
        extra_json=json.dumps(payload.extra, ensure_ascii=False, default=str),
        alerts_json=json.dumps(alerts, ensure_ascii=False),
        source=payload.source.strip() or "ios_shortcut",
        reported_at=reported_at,
        created_at=now,
    )
    db.add(item)
    await db.commit()
    await db.refresh(item)

    # Only push alerts that are new compared with the previous snapshot, to avoid spamming
    # every time a Shortcut automation reports the same unchanged state.
    previous_keys = (
        {_alert_key(a) for a in _loads(previous.alerts_json, [])} if previous is not None else set()
    )
    new_alerts = [a for a in alerts if _alert_key(a) not in previous_keys]
    if new_alerts:
        prefs = await get_preferences(db)
        if prefs.push_webhook_url:
            await send_push_webhook(
                prefs.push_webhook_url,
                title=f"{vehicle_name} 车辆提醒",
                body="；".join(new_alerts),
            )

    return snapshot_to_out(item)


async def get_latest_vehicle_status(
    db: AsyncSession, vehicle_name: str | None = None
) -> VehicleSnapshotOut | None:
    row = await _latest_row(db, vehicle_name)
    return snapshot_to_out(row) if row is not None else None


async def list_vehicle_history(
    db: AsyncSession, limit: int = 30, vehicle_name: str | None = None
) -> list[VehicleSnapshotOut]:
    stmt = select(VehicleSnapshot)
    if vehicle_name is not None:
        stmt = stmt.where(VehicleSnapshot.vehicle_name == vehicle_name)
    res = await db.execute(stmt.order_by(VehicleSnapshot.reported_at.desc()).limit(limit))
    return [snapshot_to_out(r) for r in res.scalars().all()]


async def delete_vehicle_snapshot(db: AsyncSession, snapshot_id: str) -> bool:
    res = await db.execute(select(VehicleSnapshot).where(VehicleSnapshot.id == snapshot_id))
    item = res.scalar_one_or_none()
    if item is None:
        return False
    await db.delete(item)
    await db.commit()
    return True


def _yes_no(value: bool | None, yes: str, no: str) -> str | None:
    if value is None:
        return None
    return yes if value else no


def format_vehicle_for_prompt(
    snapshot: VehicleSnapshotOut | None,
    tz_name: str = "Asia/Shanghai",
    now: datetime | None = None,
) -> str:
    if snapshot is None:
        return ""
    try:
        tz = ZoneInfo(tz_name)
    except Exception:
        tz = timezone.utc
    now = now or datetime.now(timezone.utc)
    reported = (
        snapshot.reported_at
        if snapshot.reported_at.tzinfo
        else snapshot.reported_at.replace(tzinfo=timezone.utc)
    )
    age_hours = (now - reported).total_seconds() / 3600

    parts: list[str] = []
    if snapshot.battery_percent is not None:
        parts.append(f"电量 {snapshot.battery_percent:.0f}%")
    if snapshot.range_km is not None:
        parts.append(f"续航 {snapshot.range_km:.0f} km")
    for text in (
        _yes_no(snapshot.is_charging, "充电中", "未充电"),
        _yes_no(snapshot.is_locked, "已上锁", "未上锁"),
        _yes_no(snapshot.doors_open, "车门未关", "车门已关"),
        _yes_no(snapshot.windows_open, "车窗未关", "车窗已关"),
    ):
        if text:
            parts.append(text)
    if snapshot.cabin_temp_c is not None:
        parts.append(f"车内 {snapshot.cabin_temp_c:.0f}°C")
    if snapshot.tire_pressure_bar:
        tires = "、".join(
            f"{TIRE_LABELS.get(k, k)} {v:.1f}" for k, v in snapshot.tire_pressure_bar.items()
        )
        parts.append(f"胎压(bar) {tires}")
    if snapshot.location_text:
        parts.append(f"位置：{snapshot.location_text}")

    time_str = reported.astimezone(tz).strftime("%m-%d %H:%M")
    line = f"- {snapshot.vehicle_name}（{time_str} 上报）：" + ("，".join(parts) or "无详细数据")
    lines = [line]
    if snapshot.alerts:
        lines.append("- 需注意：" + "；".join(snapshot.alerts))
    if age_hours > STALE_AFTER_HOURS:
        lines.append(f"- 注意：该数据已是约 {age_hours:.0f} 小时前上报，可能不是最新状态。")
    return "\n".join(lines)
