from __future__ import annotations

import json
from datetime import datetime, timezone
from typing import Any

from fastapi import HTTPException, status
from sqlalchemy import select
from sqlalchemy.ext.asyncio import AsyncSession

from app.db.models import UserDevice, UserSession
from app.schemas import (
    DeviceHeartbeatRequest,
    DeviceOut,
    DevicePermissionOut,
    DevicePermissionsUpdateRequest,
)

DEVICE_ONLINE_TTL_SECONDS = 90
SUPPORTED_DEVICE_TYPES = ("iphone", "mac")
DEVICE_PERMISSION_KEYS: dict[str, tuple[str, ...]] = {
    "iphone": ("location", "apple_health", "photos", "calendar", "reminders"),
    "mac": ("location", "calendar", "reminders"),
}
VALID_SYSTEM_STATUSES = {
    "authorized",
    "denied",
    "not_determined",
    "restricted",
    "unsupported",
}


def _as_utc(dt: datetime | None) -> datetime | None:
    if dt is None:
        return None
    if dt.tzinfo is None:
        return dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(timezone.utc)


def _parse_iso_dt(raw: Any) -> datetime | None:
    if raw is None:
        return None
    if isinstance(raw, datetime):
        return _as_utc(raw)
    if isinstance(raw, str) and raw.strip():
        try:
            text = raw.strip()
            if text.endswith("Z"):
                text = text[:-1] + "+00:00"
            return _as_utc(datetime.fromisoformat(text))
        except Exception:
            return None
    return None


def _max_dt(a: datetime | None, b: datetime | None) -> datetime | None:
    a_utc = _as_utc(a)
    b_utc = _as_utc(b)
    if a_utc is None:
        return b_utc
    if b_utc is None:
        return a_utc
    return a_utc if a_utc >= b_utc else b_utc


def normalize_device_type(
    raw_type: str = "",
    os_name: str = "",
    device_name: str = "",
) -> str | None:
    t = raw_type.strip().lower()
    if t in ("iphone", "ios"):
        return "iphone"
    if t in ("mac", "macos", "macbook", "imac"):
        return "mac"

    o = os_name.strip().lower()
    if o == "ios":
        return "iphone"
    if o == "macos":
        return "mac"

    n = device_name.strip().lower()
    if "iphone" in n:
        return "iphone"
    if "macbook" in n or "imac" in n or n == "mac" or "mac " in n:
        return "mac"
    return None


def _load_permissions_map(raw_json: str) -> dict[str, dict[str, Any]]:
    try:
        parsed = json.loads(raw_json or "{}")
        if isinstance(parsed, dict):
            return {
                str(k): dict(v)
                for k, v in parsed.items()
                if isinstance(v, dict)
            }
    except Exception:
        pass
    return {}


def _dump_permissions_map(perms: dict[str, dict[str, Any]]) -> str:
    return json.dumps(perms, ensure_ascii=False)


def _ensure_default_permissions(
    device_type: str, existing: dict[str, dict[str, Any]]
) -> dict[str, dict[str, Any]]:
    allowed_keys = DEVICE_PERMISSION_KEYS.get(device_type, DEVICE_PERMISSION_KEYS["iphone"])
    out: dict[str, dict[str, Any]] = {}
    for key in allowed_keys:
        entry = existing.get(key)
        if isinstance(entry, dict):
            sys_status = str(entry.get("system_status", "not_determined"))
            if sys_status not in VALID_SYSTEM_STATUSES:
                sys_status = "not_determined"
            sharing = bool(entry.get("sharing_enabled", False))
            last_up = _parse_iso_dt(entry.get("last_uploaded_at"))
            out[key] = {
                "system_status": sys_status,
                "sharing_enabled": sharing,
                "last_uploaded_at": last_up.isoformat() if last_up else None,
                "user_configured": bool(entry.get("user_configured", False)),
            }
        else:
            out[key] = {
                "system_status": "not_determined",
                "sharing_enabled": False,
                "last_uploaded_at": None,
                "user_configured": False,
            }
    return out


def is_device_online(device: UserDevice, now: datetime | None = None) -> bool:
    if not device.is_logged_in:
        return False
    last_seen = _as_utc(device.last_seen_at)
    if last_seen is None:
        return False
    ref_now = _as_utc(now) or datetime.now(timezone.utc)
    return (ref_now - last_seen).total_seconds() <= DEVICE_ONLINE_TTL_SECONDS


def device_to_out(
    device: UserDevice,
    current_device_id: str = "",
    now: datetime | None = None,
) -> DeviceOut:
    device_type = device.device_type if device.device_type in SUPPORTED_DEVICE_TYPES else "iphone"
    perms_map = _ensure_default_permissions(device_type, _load_permissions_map(device.permissions_json))
    allowed_keys = DEVICE_PERMISSION_KEYS[device_type]
    permissions_out = [
        DevicePermissionOut(
            key=key,  # type: ignore[arg-type]
            system_status=perms_map[key]["system_status"],  # type: ignore[arg-type]
            sharing_enabled=bool(perms_map[key]["sharing_enabled"]),
            last_uploaded_at=_parse_iso_dt(perms_map[key].get("last_uploaded_at")),
        )
        for key in allowed_keys
    ]
    is_current = bool(current_device_id) and device.device_id == current_device_id
    return DeviceOut(
        device_id=device.device_id,
        device_name=device.device_name or device.model_name or ("iPhone" if device_type == "iphone" else "Mac"),
        device_type=device_type,  # type: ignore[arg-type]
        model_name=device.model_name or "",
        os_name=device.os_name or ("iOS" if device_type == "iphone" else "macOS"),
        os_version=device.os_version or "",
        is_current=is_current,
        is_online=is_device_online(device, now=now),
        is_logged_in=bool(device.is_logged_in),
        last_seen_at=_as_utc(device.last_seen_at),
        permissions=permissions_out,
        created_at=_as_utc(device.created_at) or datetime.now(timezone.utc),
        updated_at=_as_utc(device.updated_at) or datetime.now(timezone.utc),
    )


async def upsert_device_from_auth(
    db: AsyncSession,
    user_id: str,
    device_id: str,
    device_name: str = "",
    device_type: str = "",
    model_name: str = "",
    os_name: str = "",
    os_version: str = "",
) -> UserDevice | None:
    clean_id = device_id.strip()[:80]
    if not clean_id:
        return None
    normalized_type = normalize_device_type(device_type, os_name=os_name, device_name=device_name)
    if normalized_type not in SUPPORTED_DEVICE_TYPES:
        return None

    now = datetime.now(timezone.utc)
    res = await db.execute(
        select(UserDevice).where(
            UserDevice.user_id == user_id,
            UserDevice.device_id == clean_id,
        )
    )
    device = res.scalar_one_or_none()
    if device is None:
        device = UserDevice(
            user_id=user_id,
            device_id=clean_id,
            device_name=device_name.strip()[:120],
            device_type=normalized_type,
            model_name=model_name.strip()[:120],
            os_name=os_name.strip()[:32] or ("iOS" if normalized_type == "iphone" else "macOS"),
            os_version=os_version.strip()[:32],
            is_logged_in=True,
            last_seen_at=now,
            permissions_json="{}",
            created_at=now,
            updated_at=now,
        )
        db.add(device)
    else:
        if device_name.strip():
            device.device_name = device_name.strip()[:120]
        device.device_type = normalized_type
        if model_name.strip():
            device.model_name = model_name.strip()[:120]
        if os_name.strip():
            device.os_name = os_name.strip()[:32]
        if os_version.strip():
            device.os_version = os_version.strip()[:32]
        device.is_logged_in = True
        device.last_seen_at = now
        device.updated_at = now

    await db.flush()
    return device


async def record_heartbeat(
    db: AsyncSession,
    user_id: str,
    session: UserSession,
    payload: DeviceHeartbeatRequest,
) -> DeviceOut:
    now = datetime.now(timezone.utc)
    clean_id = payload.device_id.strip()[:80]
    device_type = payload.device_type

    if not session.device_id:
        session.device_id = clean_id
    if payload.device_name.strip() and not session.device_name:
        session.device_name = payload.device_name.strip()[:120]

    res = await db.execute(
        select(UserDevice).where(
            UserDevice.user_id == user_id,
            UserDevice.device_id == clean_id,
        )
    )
    device = res.scalar_one_or_none()
    existing_raw = _load_permissions_map(device.permissions_json) if device else {}
    perms_map = _ensure_default_permissions(device_type, existing_raw)
    allowed_keys = set(DEVICE_PERMISSION_KEYS[device_type])

    for report in payload.permissions:
        if report.key not in allowed_keys:
            continue
        entry = perms_map[report.key]
        prev_status = entry.get("system_status", "not_determined")
        entry["system_status"] = report.system_status
        merged_upload = _max_dt(
            _parse_iso_dt(entry.get("last_uploaded_at")),
            report.last_uploaded_at,
        )
        entry["last_uploaded_at"] = merged_upload.isoformat() if merged_upload else None
        # Only auto-enable if user has not explicitly configured this toggle
        if not entry.get("user_configured", False):
            if report.system_status == "authorized" and prev_status != "authorized":
                entry["sharing_enabled"] = True
            elif report.key not in existing_raw:
                entry["sharing_enabled"] = report.system_status == "authorized"
        perms_map[report.key] = entry

    if device is None:
        device = UserDevice(
            user_id=user_id,
            device_id=clean_id,
            device_name=payload.device_name.strip()[:120],
            device_type=device_type,
            model_name=payload.model_name.strip()[:120],
            os_name=payload.os_name.strip()[:32] or ("iOS" if device_type == "iphone" else "macOS"),
            os_version=payload.os_version.strip()[:32],
            is_logged_in=True,
            last_seen_at=now,
            permissions_json=_dump_permissions_map(perms_map),
            created_at=now,
            updated_at=now,
        )
        db.add(device)
    else:
        if payload.device_name.strip():
            device.device_name = payload.device_name.strip()[:120]
        device.device_type = device_type
        if payload.model_name.strip():
            device.model_name = payload.model_name.strip()[:120]
        if payload.os_name.strip():
            device.os_name = payload.os_name.strip()[:32]
        if payload.os_version.strip():
            device.os_version = payload.os_version.strip()[:32]
        device.is_logged_in = True
        device.last_seen_at = now
        device.permissions_json = _dump_permissions_map(perms_map)
        device.updated_at = now

    await db.commit()
    await db.refresh(device)
    return device_to_out(device, current_device_id=session.device_id, now=now)


async def list_user_devices(
    db: AsyncSession,
    user_id: str,
    current_session: UserSession,
) -> list[DeviceOut]:
    now = datetime.now(timezone.utc)
    res = await db.execute(
        select(UserDevice).where(
            UserDevice.user_id == user_id,
            UserDevice.device_type.in_(SUPPORTED_DEVICE_TYPES),
        )
    )
    devices = list(res.scalars().all())
    outs = [
        device_to_out(d, current_device_id=current_session.device_id, now=now)
        for d in devices
    ]
    epoch = datetime(1970, 1, 1, tzinfo=timezone.utc)
    outs.sort(
        key=lambda d: (
            1 if d.is_current else 0,
            1 if d.is_online else 0,
            d.last_seen_at or d.updated_at or epoch,
        ),
        reverse=True,
    )
    return outs


async def get_user_device(
    db: AsyncSession,
    user_id: str,
    device_id: str,
    current_session: UserSession,
) -> DeviceOut:
    res = await db.execute(
        select(UserDevice).where(
            UserDevice.user_id == user_id,
            UserDevice.device_id == device_id,
            UserDevice.device_type.in_(SUPPORTED_DEVICE_TYPES),
        )
    )
    device = res.scalar_one_or_none()
    if device is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="未找到该设备",
        )
    return device_to_out(device, current_device_id=current_session.device_id)


async def update_device_permissions(
    db: AsyncSession,
    user_id: str,
    device_id: str,
    current_session: UserSession,
    payload: DevicePermissionsUpdateRequest,
) -> DeviceOut:
    res = await db.execute(
        select(UserDevice).where(
            UserDevice.user_id == user_id,
            UserDevice.device_id == device_id,
            UserDevice.device_type.in_(SUPPORTED_DEVICE_TYPES),
        )
    )
    device = res.scalar_one_or_none()
    if device is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="未找到该设备",
        )

    perms_map = _ensure_default_permissions(
        device.device_type,
        _load_permissions_map(device.permissions_json),
    )
    allowed_keys = set(DEVICE_PERMISSION_KEYS[device.device_type])

    for patch in payload.permissions:
        if patch.key not in allowed_keys:
            continue
        entry = perms_map[patch.key]
        if patch.sharing_enabled is not None:
            entry["sharing_enabled"] = bool(patch.sharing_enabled)
            entry["user_configured"] = True
        if patch.system_status is not None:
            entry["system_status"] = patch.system_status
        if patch.last_uploaded_at is not None:
            merged_upload = _max_dt(
                _parse_iso_dt(entry.get("last_uploaded_at")),
                patch.last_uploaded_at,
            )
            entry["last_uploaded_at"] = merged_upload.isoformat() if merged_upload else None
        perms_map[patch.key] = entry

    now = datetime.now(timezone.utc)
    device.permissions_json = _dump_permissions_map(perms_map)
    device.updated_at = now
    await db.commit()
    await db.refresh(device)
    return device_to_out(device, current_device_id=current_session.device_id, now=now)


async def mark_device_offline_if_no_active_sessions(
    db: AsyncSession,
    user_id: str,
    device_id: str,
) -> None:
    clean_id = device_id.strip()
    if not clean_id:
        return
    now = datetime.now(timezone.utc)
    sess_res = await db.execute(
        select(UserSession).where(
            UserSession.user_id == user_id,
            UserSession.device_id == clean_id,
            UserSession.revoked_at.is_(None),
            UserSession.expires_at > now,
        )
    )
    remaining = sess_res.scalars().first()
    if remaining is not None:
        return

    dev_res = await db.execute(
        select(UserDevice).where(
            UserDevice.user_id == user_id,
            UserDevice.device_id == clean_id,
        )
    )
    device = dev_res.scalar_one_or_none()
    if device is not None:
        device.is_logged_in = False
        device.updated_at = now
        await db.flush()


async def logout_device(
    db: AsyncSession,
    user_id: str,
    device_id: str,
    current_session: UserSession,
) -> DeviceOut:
    res = await db.execute(
        select(UserDevice).where(
            UserDevice.user_id == user_id,
            UserDevice.device_id == device_id,
            UserDevice.device_type.in_(SUPPORTED_DEVICE_TYPES),
        )
    )
    device = res.scalar_one_or_none()
    if device is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="未找到该设备",
        )
    if current_session.device_id and device.device_id == current_session.device_id:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="如需退出当前本机，请使用账号退出登录功能",
        )

    now = datetime.now(timezone.utc)
    sess_res = await db.execute(
        select(UserSession).where(
            UserSession.user_id == user_id,
            UserSession.device_id == device_id,
            UserSession.revoked_at.is_(None),
        )
    )
    for s in sess_res.scalars().all():
        s.revoked_at = now

    device.is_logged_in = False
    device.updated_at = now
    await db.commit()
    await db.refresh(device)
    return device_to_out(device, current_device_id=current_session.device_id, now=now)


async def remove_device(
    db: AsyncSession,
    user_id: str,
    device_id: str,
    current_session: UserSession,
) -> None:
    res = await db.execute(
        select(UserDevice).where(
            UserDevice.user_id == user_id,
            UserDevice.device_id == device_id,
            UserDevice.device_type.in_(SUPPORTED_DEVICE_TYPES),
        )
    )
    device = res.scalar_one_or_none()
    if device is None:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail="未找到该设备",
        )
    if current_session.device_id and device.device_id == current_session.device_id:
        raise HTTPException(
            status_code=status.HTTP_400_BAD_REQUEST,
            detail="不能移除当前正在使用的本机设备",
        )

    now = datetime.now(timezone.utc)
    sess_res = await db.execute(
        select(UserSession).where(
            UserSession.user_id == user_id,
            UserSession.device_id == device_id,
            UserSession.revoked_at.is_(None),
        )
    )
    for s in sess_res.scalars().all():
        s.revoked_at = now

    await db.delete(device)
    await db.commit()
