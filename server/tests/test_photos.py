from datetime import datetime, timezone

import pytest
from httpx import AsyncClient

from app.schemas import PhotoAlbumSummary, PhotosStateOut
from app.services.photos_service import format_photos_for_prompt
from app.services.stream_service import _extract_client_actions


@pytest.mark.asyncio
async def test_photos_sync_toggle_and_clear(client: AsyncClient) -> None:
    # Default state is disabled & empty
    res = await client.get("/api/photos/summary")
    assert res.status_code == 200
    body = res.json()
    assert body["is_enabled"] is False
    assert body["has_data"] is False
    assert body["authorization_scope"] == "none"

    # Sync iPhone Photos summary
    now_iso = datetime.now(timezone.utc).isoformat()
    sync_res = await client.post(
        "/api/photos/sync",
        json={
            "device_id": "iphone-photos-1",
            "device_name": "iPhone 16 Pro",
            "os_version": "18.3",
            "authorization_scope": "limited",
            "total_photos": 342,
            "total_videos": 19,
            "favorites_count": 28,
            "screenshots_count": 45,
            "albums": [
                {"id": "a1", "title": "旅行", "asset_count": 64, "album_type": "user"},
                {"id": "a2", "title": "个人收藏", "asset_count": 28, "album_type": "smart"},
            ],
            "earliest_date": "2024-01-10T08:00:00Z",
            "latest_date": now_iso,
            "synced_at": now_iso,
        },
    )
    assert sync_res.status_code == 200, sync_res.text
    synced = sync_res.json()
    assert synced["is_enabled"] is True
    assert synced["has_data"] is True
    assert synced["authorization_scope"] == "limited"
    assert synced["device_name"] == "iPhone 16 Pro"
    assert synced["total_photos"] == 342
    assert synced["total_videos"] == 19
    assert len(synced["albums"]) == 2

    # Pause via config
    cfg_res = await client.put("/api/photos/config", json={"is_enabled": False})
    assert cfg_res.status_code == 200
    assert cfg_res.json()["is_enabled"] is False
    assert cfg_res.json()["has_data"] is True

    # Clear data
    del_res = await client.delete("/api/photos/data")
    assert del_res.status_code == 200
    cleared = del_res.json()
    assert cleared["is_enabled"] is False
    assert cleared["has_data"] is False
    assert cleared["total_photos"] == 0


def test_format_photos_for_prompt_and_action_extraction() -> None:
    disabled = PhotosStateOut(is_enabled=False, has_data=True, total_photos=10)
    assert format_photos_for_prompt(disabled) == ""

    enabled = PhotosStateOut(
        is_enabled=True,
        has_data=True,
        authorization_scope="full",
        device_name="iPhone 15 Pro",
        os_version="18.2",
        total_photos=120,
        total_videos=8,
        favorites_count=15,
        screenshots_count=10,
        albums=[PhotoAlbumSummary(id="1", title="东京之行", asset_count=42, album_type="user")],
    )
    prompt_text = format_photos_for_prompt(enabled)
    assert "iPhone 15 Pro (iOS 18.2)" in prompt_text
    assert "照片 120 张" in prompt_text
    assert "东京之行(42)" in prompt_text

    raw_reply = (
        "我已经在你的 iPhone 相册中按条件筛选了上周的旅行照片，点开下方卡片即可查看或发给我分析。\n"
        "```nomi_action\n"
        '{"action": "search_photos", "title": "上周的东京旅行照片", "start_at": "2026-12-16T00:00:00+08:00", '
        '"end_at": "2026-12-23T23:59:59+08:00", "album": "东京之行", "media_type": "image", '
        '"favorites_only": false, "screenshots_only": false, "limit": 12}\n'
        "```"
    )
    cleaned, actions = _extract_client_actions(raw_reply)
    assert "nomi_action" not in cleaned
    assert len(actions) == 1
    assert actions[0]["action"] == "search_photos"
    assert actions[0]["album"] == "东京之行"
    assert actions[0]["media_type"] == "image"
    assert actions[0]["limit"] == 12
