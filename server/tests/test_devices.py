from datetime import datetime, timedelta, timezone

import pytest
from httpx import AsyncClient
from sqlalchemy import update

from app.db.database import get_session_factory
from app.db.models import UserDevice


@pytest.mark.asyncio
async def test_devices_heartbeat_online_offline_permissions_and_remote_controls(
    anon_client: AsyncClient,
) -> None:
    # Register user on iPhone
    reg = await anon_client.post(
        "/api/auth/register",
        json={
            "email": "dev@nomi.test",
            "password": "password123",
            "display_name": "Dev",
            "device_id": "iphone-001",
            "device_name": "iPhone 15 Pro",
            "device_type": "iphone",
            "model_name": "iPhone 15 Pro",
            "os_name": "iOS",
            "os_version": "18.2",
        },
    )
    assert reg.status_code == 201, reg.text
    iphone_headers = {"Authorization": f"Bearer {reg.json()['access_token']}"}

    # Login same user on MacBook
    mac_login = await anon_client.post(
        "/api/auth/login",
        json={
            "identifier": "dev@nomi.test",
            "password": "password123",
            "device_id": "mac-001",
            "device_name": "好吃哈奇的 MacBook Pro",
            "device_type": "mac",
            "model_name": "MacBook Pro",
            "os_name": "macOS",
            "os_version": "15.3",
        },
    )
    assert mac_login.status_code == 200, mac_login.text
    mac_headers = {"Authorization": f"Bearer {mac_login.json()['access_token']}"}

    # Heartbeat from iPhone with permissions
    now_iso = datetime.now(timezone.utc).isoformat()
    hb_iphone = await anon_client.post(
        "/api/devices/heartbeat",
        headers=iphone_headers,
        json={
            "device_id": "iphone-001",
            "device_name": "iPhone 15 Pro",
            "device_type": "iphone",
            "model_name": "iPhone 15 Pro",
            "os_name": "iOS",
            "os_version": "18.2",
            "permissions": [
                {"key": "location", "system_status": "authorized", "last_uploaded_at": now_iso},
                {"key": "apple_health", "system_status": "authorized", "last_uploaded_at": now_iso},
                {"key": "photos", "system_status": "authorized", "last_uploaded_at": now_iso},
                {"key": "calendar", "system_status": "denied"},
                {"key": "reminders", "system_status": "not_determined"},
            ],
        },
    )
    assert hb_iphone.status_code == 200, hb_iphone.text
    iphone_dev = hb_iphone.json()
    assert iphone_dev["is_current"] is True
    assert iphone_dev["is_online"] is True
    assert [p["key"] for p in iphone_dev["permissions"]] == [
        "location",
        "apple_health",
        "photos",
        "calendar",
        "reminders",
    ]
    perm_map = {p["key"]: p for p in iphone_dev["permissions"]}
    assert perm_map["location"]["sharing_enabled"] is True
    assert perm_map["apple_health"]["sharing_enabled"] is True
    assert perm_map["photos"]["sharing_enabled"] is True
    assert perm_map["calendar"]["sharing_enabled"] is False

    # Heartbeat from Mac (only location, calendar, reminders — no apple_health or photos)
    hb_mac = await anon_client.post(
        "/api/devices/heartbeat",
        headers=mac_headers,
        json={
            "device_id": "mac-001",
            "device_name": "好吃哈奇的 MacBook Pro",
            "device_type": "mac",
            "model_name": "MacBook Pro",
            "os_name": "macOS",
            "os_version": "15.3",
            "permissions": [
                {"key": "location", "system_status": "authorized"},
                {"key": "calendar", "system_status": "authorized"},
                {"key": "reminders", "system_status": "authorized"},
                {"key": "apple_health", "system_status": "unsupported"},
                {"key": "photos", "system_status": "unsupported"},
            ],
        },
    )
    assert hb_mac.status_code == 200, hb_mac.text
    mac_dev = hb_mac.json()
    assert [p["key"] for p in mac_dev["permissions"]] == ["location", "calendar", "reminders"]

    # List devices from iPhone: iPhone is_current first, Mac second, both online
    list_res = await anon_client.get("/api/devices", headers=iphone_headers)
    assert list_res.status_code == 200
    devices = list_res.json()
    assert len(devices) == 2
    assert devices[0]["device_id"] == "iphone-001"
    assert devices[0]["is_current"] is True
    assert devices[0]["is_online"] is True
    assert devices[1]["device_id"] == "mac-001"
    assert devices[1]["is_current"] is False
    assert devices[1]["is_online"] is True

    # Remote toggle: from Mac, disable iPhone location sharing
    patch_res = await anon_client.patch(
        "/api/devices/iphone-001/permissions",
        headers=mac_headers,
        json={"permissions": [{"key": "location", "sharing_enabled": False}]},
    )
    assert patch_res.status_code == 200
    patched_perms = {p["key"]: p for p in patch_res.json()["permissions"]}
    assert patched_perms["location"]["sharing_enabled"] is False
    assert patched_perms["apple_health"]["sharing_enabled"] is True

    # Subsequent iPhone heartbeat MUST NOT clobber remote sharing_enabled=False
    hb_again = await anon_client.post(
        "/api/devices/heartbeat",
        headers=iphone_headers,
        json={
            "device_id": "iphone-001",
            "device_name": "iPhone 15 Pro",
            "device_type": "iphone",
            "permissions": [
                {"key": "location", "system_status": "authorized"},
            ],
        },
    )
    assert hb_again.status_code == 200
    again_perms = {p["key"]: p for p in hb_again.json()["permissions"]}
    assert again_perms["location"]["sharing_enabled"] is False

    # Expire Mac heartbeat beyond 90s -> Mac becomes offline
    stale_time = datetime.now(timezone.utc) - timedelta(seconds=120)
    factory = get_session_factory()
    async with factory() as db:
        await db.execute(
            update(UserDevice)
            .where(UserDevice.device_id == "mac-001")
            .values(last_seen_at=stale_time)
        )
        await db.commit()

    list_after_timeout = await anon_client.get("/api/devices", headers=iphone_headers)
    assert list_after_timeout.status_code == 200
    by_id = {d["device_id"]: d for d in list_after_timeout.json()}
    assert by_id["iphone-001"]["is_online"] is True
    assert by_id["mac-001"]["is_online"] is False
    assert by_id["mac-001"]["is_logged_in"] is True

    # Mac logs out -> remains in list as offline with is_logged_in=False
    mac_logout = await anon_client.post("/api/auth/logout", headers=mac_headers)
    assert mac_logout.status_code == 204
    list_after_logout = await anon_client.get("/api/devices", headers=iphone_headers)
    by_id = {d["device_id"]: d for d in list_after_logout.json()}
    assert "mac-001" in by_id
    assert by_id["mac-001"]["is_online"] is False
    assert by_id["mac-001"]["is_logged_in"] is False

    # Cannot remove current device
    del_self = await anon_client.delete("/api/devices/iphone-001", headers=iphone_headers)
    assert del_self.status_code == 400

    # Can remove offline Mac device
    del_mac = await anon_client.delete("/api/devices/mac-001", headers=iphone_headers)
    assert del_mac.status_code == 204
    list_final = await anon_client.get("/api/devices", headers=iphone_headers)
    assert [d["device_id"] for d in list_final.json()] == ["iphone-001"]


@pytest.mark.asyncio
async def test_remote_logout_revokes_other_device_session(
    anon_client: AsyncClient,
) -> None:
    reg = await anon_client.post(
        "/api/auth/register",
        json={
            "email": "remote@nomi.test",
            "password": "password123",
            "device_id": "iphone-r1",
            "device_name": "iPhone",
            "device_type": "iphone",
        },
    )
    assert reg.status_code == 201
    iphone_headers = {"Authorization": f"Bearer {reg.json()['access_token']}"}

    mac_login = await anon_client.post(
        "/api/auth/login",
        json={
            "identifier": "remote@nomi.test",
            "password": "password123",
            "device_id": "mac-r1",
            "device_name": "MacBook Pro",
            "device_type": "mac",
        },
    )
    assert mac_login.status_code == 200
    mac_headers = {"Authorization": f"Bearer {mac_login.json()['access_token']}"}

    # Remote logout Mac from iPhone
    out = await anon_client.post("/api/devices/mac-r1/logout", headers=iphone_headers)
    assert out.status_code == 200
    assert out.json()["is_logged_in"] is False
    assert out.json()["is_online"] is False

    # Mac token is now revoked
    me = await anon_client.get("/api/auth/me", headers=mac_headers)
    assert me.status_code == 401
