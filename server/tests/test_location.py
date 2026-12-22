from datetime import datetime, timedelta, timezone

import pytest
from httpx import AsyncClient

from app.schemas import LocationSnapshotOut
from app.services.location_service import format_location_for_prompt


@pytest.mark.asyncio
async def test_location_latest_404_when_empty(client: AsyncClient) -> None:
    r = await client.get("/api/location/latest")
    assert r.status_code == 404


@pytest.mark.asyncio
async def test_location_update_history_delete_and_query_token(client: AsyncClient) -> None:
    # Supports query token & lenient float strings (for iOS Shortcuts)
    r = await client.post(
        "/api/location/update?token=test-secret-token",
        headers={"Authorization": ""},
        json={
            "latitude": "31.2304",
            "longitude": "121.4737",
            "horizontal_accuracy": "12.5m",
            "place_name": "人民广场",
            "locality": "上海市",
            "administrative_area": "上海市",
            "country": "中国",
            "formatted_address": "中国上海市黄浦区人民广场",
            "device_name": "iPhone",
            "source": "apple_app",
        },
    )
    assert r.status_code == 201, r.text
    first = r.json()
    assert first["latitude"] == pytest.approx(31.2304)
    assert first["longitude"] == pytest.approx(121.4737)
    assert first["horizontal_accuracy"] == pytest.approx(12.5)
    assert first["formatted_address"] == "中国上海市黄浦区人民广场"

    # Reject wrong query token
    bad = await client.post(
        "/api/location/update?token=wrong",
        headers={"Authorization": ""},
        json={"latitude": 31.2, "longitude": 121.4},
    )
    assert bad.status_code == 401

    # Reject out-of-range coordinates
    invalid = await client.post(
        "/api/location/update",
        json={"latitude": 120.0, "longitude": 121.4},
    )
    assert invalid.status_code == 422

    # Post a newer location
    r2 = await client.post(
        "/api/location/update",
        json={
            "latitude": 31.1700,
            "longitude": 121.4000,
            "place_name": "漕河泾开发区",
            "locality": "上海市",
            "formatted_address": "中国上海市徐汇区漕河泾开发区",
            "device_name": "MacBook Pro",
            "source": "apple_app",
        },
    )
    assert r2.status_code == 201
    second = r2.json()

    # Latest returns the most recent record
    latest = await client.get("/api/location/latest")
    assert latest.status_code == 200
    assert latest.json()["id"] == second["id"]

    # History returns newest first
    history = await client.get("/api/location/history?limit=10")
    assert history.status_code == 200
    items = history.json()
    assert len(items) == 2
    assert items[0]["id"] == second["id"]
    assert items[1]["id"] == first["id"]

    # Delete latest
    del_res = await client.delete(f"/api/location/{second['id']}")
    assert del_res.status_code == 204

    latest_after = await client.get("/api/location/latest")
    assert latest_after.status_code == 200
    assert latest_after.json()["id"] == first["id"]


def test_format_location_for_prompt_fresh_and_stale() -> None:
    now = datetime(2026, 12, 18, 8, 30, tzinfo=timezone.utc)
    fresh = LocationSnapshotOut(
        id="loc-1",
        latitude=31.2304,
        longitude=121.4737,
        horizontal_accuracy=15.0,
        altitude=None,
        place_name="静安寺",
        locality="上海市",
        administrative_area="上海市",
        country="中国",
        formatted_address="中国上海市静安区南京西路",
        device_name="iPhone",
        source="apple_app",
        recorded_at=now - timedelta(minutes=20),
        created_at=now - timedelta(minutes=20),
    )
    text = format_location_for_prompt(fresh, tz_name="Asia/Shanghai", now=now)
    assert "中国上海市静安区南京西路（静安寺）" in text
    assert "来自 iPhone" in text
    assert "精度约 15m" in text
    assert "可能不是当前实时位置" not in text

    stale = fresh.model_copy(update={"recorded_at": now - timedelta(hours=10)})
    stale_text = format_location_for_prompt(stale, tz_name="Asia/Shanghai", now=now)
    assert "约 10 小时前上报" in stale_text
