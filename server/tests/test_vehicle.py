from datetime import datetime, timedelta, timezone

import pytest
from httpx import AsyncClient

from app.schemas import VehicleSnapshotOut
from app.services import vehicle_service
from app.services.vehicle_service import format_vehicle_for_prompt


@pytest.mark.asyncio
async def test_vehicle_ingest_lenient_values_and_query_token(client: AsyncClient) -> None:
    # iOS Shortcuts often send strings with units and Chinese booleans
    r = await client.post(
        "/api/vehicle/status?token=test-secret-token",
        headers={"Authorization": ""},
        json={
            "vehicle_name": "极氪 001",
            "battery_percent": "78%",
            "range_km": "412 km",
            "is_charging": "否",
            "is_locked": "已锁",
            "tire_pressure_bar": {"FL": "2.5bar", "fr": 2.5, "rl": "2.4", "rr": ""},
            "location_text": "公司地下车库",
        },
    )
    assert r.status_code == 201, r.text
    body = r.json()
    assert body["battery_percent"] == 78.0
    assert body["range_km"] == 412.0
    assert body["is_charging"] is False
    assert body["is_locked"] is True
    assert body["tire_pressure_bar"] == {"fl": 2.5, "fr": 2.5, "rl": 2.4}
    assert body["alerts"] == []

    # Wrong token rejected
    bad = await client.post(
        "/api/vehicle/status?token=wrong",
        headers={"Authorization": ""},
        json={"battery_percent": 50},
    )
    assert bad.status_code == 401

    # Unparseable value rejected with 422
    invalid = await client.post("/api/vehicle/status", json={"battery_percent": "很多"})
    assert invalid.status_code == 422

    latest = await client.get("/api/vehicle/status/latest")
    assert latest.status_code == 200
    assert latest.json()["id"] == body["id"]


@pytest.mark.asyncio
async def test_vehicle_latest_404_when_empty(client: AsyncClient) -> None:
    r = await client.get("/api/vehicle/status/latest")
    assert r.status_code == 404


@pytest.mark.asyncio
async def test_vehicle_alerts_push_only_on_new_alert_types(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    pushes: list[tuple[str, str]] = []

    async def fake_push(url: str, title: str, body: str) -> None:
        pushes.append((title, body))

    monkeypatch.setattr(vehicle_service, "send_push_webhook", fake_push)
    prefs = await client.put(
        "/api/settings/preferences", json={"push_webhook_url": "https://push.example/hook"}
    )
    assert prefs.status_code == 200

    r1 = await client.post(
        "/api/vehicle/status",
        json={"battery_percent": 15, "is_charging": False, "is_locked": False},
    )
    assert r1.status_code == 201
    alerts = r1.json()["alerts"]
    assert any("电量偏低" in a for a in alerts)
    assert "车辆未上锁" in alerts
    assert len(pushes) == 1
    assert "电量偏低" in pushes[0][1] and "未上锁" in pushes[0][1]

    # Same alert types again (battery dropped further) -> no new push
    r2 = await client.post(
        "/api/vehicle/status",
        json={"battery_percent": 12, "is_charging": False, "is_locked": False},
    )
    assert r2.status_code == 201
    assert len(pushes) == 1

    # Charging now, locked -> no alerts, no push
    r3 = await client.post(
        "/api/vehicle/status",
        json={"battery_percent": 13, "is_charging": True, "is_locked": True},
    )
    assert r3.json()["alerts"] == []
    assert len(pushes) == 1

    # New alert type (low tire) -> push
    r4 = await client.post(
        "/api/vehicle/status",
        json={"battery_percent": 60, "tire_pressure_bar": {"rl": 1.7, "rr": 2.5}},
    )
    assert any("胎压偏低" in a and "左后" in a for a in r4.json()["alerts"])
    assert len(pushes) == 2

    history = await client.get("/api/vehicle/status/history?limit=10")
    assert history.status_code == 200
    items = history.json()
    assert len(items) == 4
    assert items[0]["id"] == r4.json()["id"]

    d = await client.delete(f"/api/vehicle/status/{items[0]['id']}")
    assert d.status_code == 204
    missing = await client.delete(f"/api/vehicle/status/{items[0]['id']}")
    assert missing.status_code == 404
    latest = await client.get("/api/vehicle/status/latest")
    assert latest.json()["id"] == r3.json()["id"]


def _snapshot(**overrides) -> VehicleSnapshotOut:
    now = datetime.now(timezone.utc)
    data = dict(
        id="x",
        vehicle_name="极氪 001",
        battery_percent=18.0,
        range_km=95.0,
        is_charging=False,
        is_locked=True,
        doors_open=None,
        windows_open=None,
        cabin_temp_c=None,
        odometer_km=None,
        tire_pressure_bar={},
        latitude=None,
        longitude=None,
        location_text="家",
        extra={},
        alerts=["电量偏低（18%），建议尽快充电"],
        source="ios_shortcut",
        reported_at=now,
        created_at=now,
    )
    data.update(overrides)
    return VehicleSnapshotOut(**data)


def test_format_vehicle_for_prompt() -> None:
    assert format_vehicle_for_prompt(None) == ""
    text = format_vehicle_for_prompt(_snapshot())
    assert "电量 18%" in text and "续航 95 km" in text and "已上锁" in text
    assert "需注意" in text
    assert "小时前上报" not in text

    stale = format_vehicle_for_prompt(
        _snapshot(reported_at=datetime.now(timezone.utc) - timedelta(hours=30))
    )
    assert "小时前上报" in stale


@pytest.mark.asyncio
async def test_offline_briefing_includes_vehicle_alerts(client: AsyncClient) -> None:
    await client.post(
        "/api/vehicle/status",
        json={"vehicle_name": "极氪 001", "battery_percent": 10, "is_charging": False},
    )
    r = await client.post("/api/briefings/generate")
    assert r.status_code in (200, 201), r.text
    briefing = r.json()
    assert any("电量偏低" in h for h in briefing["highlights"])
    assert "车辆状态" in briefing["summary_markdown"]
