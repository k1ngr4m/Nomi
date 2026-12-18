from datetime import datetime, timedelta, timezone
import pytest
from httpx import AsyncClient


@pytest.mark.asyncio
async def test_calendar_sync_and_briefing_generation(client: AsyncClient) -> None:
    now = datetime.now(timezone.utc)
    sync_res = await client.post(
        "/api/calendar/sync",
        json={
            "replace_missing": True,
            "events": [
                {
                    "external_id": "ek-event-1",
                    "kind": "calendar",
                    "title": "Nomi 架构评审会",
                    "location": "线上会议",
                    "start_at": (now + timedelta(hours=2)).isoformat(),
                    "end_at": (now + timedelta(hours=3)).isoformat(),
                    "calendar_name": "工作",
                },
                {
                    "external_id": "ek-rem-1",
                    "kind": "reminder",
                    "title": "买手冲咖啡豆",
                    "is_completed": False,
                    "calendar_name": "个人",
                },
            ],
        },
    )
    assert sync_res.status_code == 200
    assert sync_res.json()["synced_count"] == 2

    upcoming = await client.get("/api/calendar/upcoming")
    assert upcoming.status_code == 200
    titles = [e["title"] for e in upcoming.json()]
    assert "Nomi 架构评审会" in titles
    assert "买手冲咖啡豆" in titles

    # Generate morning briefing (offline fallback works cleanly even without API key)
    gen_res = await client.post("/api/briefings/generate")
    assert gen_res.status_code == 200
    briefing = gen_res.json()
    assert "Nomi 架构评审会" in briefing["summary_markdown"]
    assert len(briefing["highlights"]) >= 1

    # Fetch today's briefing and mark as read
    today_res = await client.get("/api/briefings/today")
    assert today_res.status_code == 200
    assert today_res.json()["id"] == briefing["id"]

    read_res = await client.post(f"/api/briefings/{briefing['id']}/read")
    assert read_res.status_code == 200
    assert read_res.json()["is_read"] is True
