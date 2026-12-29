from datetime import datetime, timedelta, timezone
from pathlib import Path
import sqlite3
import pytest
from httpx import AsyncClient

from app.db.database import init_db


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
    body = sync_res.json()
    assert body["synced_count"] == 2
    assert body["created_count"] == 2
    assert body["updated_count"] == 0
    assert body["deleted_count"] == 0
    assert body["changed_count"] == 2
    assert body["calendar_changed_count"] == 1
    assert body["reminder_changed_count"] == 1

    # Re-syncing identical events (even with +08:00 equivalent timezone) reports 0 changes
    tz_sh = timezone(timedelta(hours=8))
    resync_same = await client.post(
        "/api/calendar/sync",
        json={
            "replace_missing": True,
            "events": [
                {
                    "external_id": "ek-event-1",
                    "kind": "calendar",
                    "title": "Nomi 架构评审会",
                    "location": "线上会议",
                    "start_at": (now + timedelta(hours=2)).astimezone(tz_sh).isoformat(),
                    "end_at": (now + timedelta(hours=3)).astimezone(tz_sh).isoformat(),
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
    assert resync_same.status_code == 200
    same_body = resync_same.json()
    assert same_body["changed_count"] == 0
    assert same_body["calendar_changed_count"] == 0
    assert same_body["reminder_changed_count"] == 0

    # Update 1 calendar event, add 1 reminder, delete 1 reminder -> 3 changes (1 cal + 2 rem)
    resync_delta = await client.post(
        "/api/calendar/sync",
        json={
            "replace_missing": True,
            "events": [
                {
                    "external_id": "ek-event-1",
                    "kind": "calendar",
                    "title": "Nomi 架构评审会（已改期）",
                    "location": "线上会议",
                    "start_at": (now + timedelta(hours=2)).isoformat(),
                    "end_at": (now + timedelta(hours=3)).isoformat(),
                    "calendar_name": "工作",
                },
                {
                    "external_id": "ek-rem-2",
                    "kind": "reminder",
                    "title": "取快递",
                    "is_completed": False,
                    "calendar_name": "个人",
                },
            ],
        },
    )
    assert resync_delta.status_code == 200
    delta_body = resync_delta.json()
    assert delta_body["created_count"] == 1
    assert delta_body["updated_count"] == 1
    assert delta_body["deleted_count"] == 1
    assert delta_body["changed_count"] == 3
    assert delta_body["calendar_changed_count"] == 1
    assert delta_body["reminder_changed_count"] == 2

    # Restore original events for the briefing assertions below
    await client.post(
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

    upcoming = await client.get("/api/calendar/upcoming")
    assert upcoming.status_code == 200
    titles = [e["title"] for e in upcoming.json()]
    assert "Nomi 架构评审会" in titles
    assert "买手冲咖啡豆" in titles

    # Generate morning briefing (offline fallback works cleanly even without API key)
    gen_res = await client.post("/api/briefings/generate?period=morning")
    assert gen_res.status_code == 200
    morning = gen_res.json()
    assert morning["period"] == "morning"
    assert "Nomi 架构评审会" in morning["summary_markdown"]
    assert len(morning["highlights"]) >= 1
    assert len(morning["cards"]) >= 1
    assert morning["cards"][0]["blocks"]

    # Generate evening briefing for the same day without overwriting morning
    eve_res = await client.post("/api/briefings/generate?period=evening")
    assert eve_res.status_code == 200
    evening = eve_res.json()
    assert evening["period"] == "evening"
    assert evening["id"] != morning["id"]
    assert evening["briefing_date"] == morning["briefing_date"]
    assert len(evening["cards"]) >= 1

    # Fetch day bundle with both morning & evening
    day_res = await client.get("/api/briefings/day")
    assert day_res.status_code == 200
    bundle = day_res.json()
    assert bundle["morning"]["id"] == morning["id"]
    assert bundle["evening"]["id"] == evening["id"]

    # Fetch today's morning specifically and mark as read
    today_morning = await client.get("/api/briefings/today?period=morning")
    assert today_morning.status_code == 200
    assert today_morning.json()["id"] == morning["id"]

    # Fetch filtered history
    eve_history = await client.get("/api/briefings?period=evening")
    assert eve_history.status_code == 200
    assert len(eve_history.json()) == 1
    assert eve_history.json()[0]["id"] == evening["id"]

    all_history = await client.get("/api/briefings")
    assert all_history.status_code == 200
    assert len(all_history.json()) == 2

    read_res = await client.post(f"/api/briefings/{morning['id']}/read")
    assert read_res.status_code == 200
    assert read_res.json()["is_read"] is True


@pytest.mark.asyncio
async def test_briefing_preferences_evening_and_prompt(client: AsyncClient) -> None:
    update_res = await client.put(
        "/api/settings/preferences",
        json={
            "briefing_hour": 8,
            "briefing_minute": 15,
            "evening_briefing_hour": 21,
            "evening_briefing_minute": 30,
            "morning_briefing_enabled": True,
            "evening_briefing_enabled": True,
            "briefing_preferences_prompt": "重点梳理日程、未读邮件和睡眠恢复情况",
        },
    )
    assert update_res.status_code == 200
    prefs = update_res.json()
    assert prefs["briefing_hour"] == 8
    assert prefs["briefing_minute"] == 15
    assert prefs["evening_briefing_hour"] == 21
    assert prefs["evening_briefing_minute"] == 30
    assert prefs["briefing_preferences_prompt"] == "重点梳理日程、未读邮件和睡眠恢复情况"

    get_res = await client.get("/api/settings/preferences")
    assert get_res.status_code == 200
    assert get_res.json()["evening_briefing_minute"] == 30


@pytest.mark.asyncio
async def test_sqlite_legacy_briefings_migration(tmp_path: Path) -> None:
    db_path = tmp_path / "legacy.db"
    conn = sqlite3.connect(db_path)
    conn.execute(
        """
        CREATE TABLE briefings (
            id VARCHAR(36) NOT NULL PRIMARY KEY,
            user_id VARCHAR(36),
            briefing_date VARCHAR(10) NOT NULL,
            title VARCHAR(120) NOT NULL,
            summary_markdown TEXT NOT NULL,
            highlights_json TEXT NOT NULL,
            is_read BOOLEAN NOT NULL,
            generated_at DATETIME NOT NULL,
            CONSTRAINT uq_briefings_user_date UNIQUE (user_id, briefing_date)
        )
        """
    )
    conn.execute(
        """
        INSERT INTO briefings (id, user_id, briefing_date, title, summary_markdown, highlights_json, is_read, generated_at)
        VALUES ('old-1', 'user-1', '2026-12-22', '旧晨报', '内容', '["重点"]', 0, '2026-12-22T00:00:00')
        """
    )
    conn.commit()
    conn.close()

    await init_db(f"sqlite+aiosqlite:///{db_path}")

    conn = sqlite3.connect(db_path)
    cols = {row[1] for row in conn.execute("PRAGMA table_info('briefings')").fetchall()}
    assert "period" in cols
    assert "cards_json" in cols
    row = conn.execute("SELECT id, period, cards_json FROM briefings WHERE id = 'old-1'").fetchone()
    assert row == ("old-1", "morning", "[]")
    # Ensure evening briefing for the same user_id + date is allowed
    conn.execute(
        """
        INSERT INTO briefings (id, user_id, briefing_date, period, title, summary_markdown, highlights_json, cards_json, is_read, generated_at)
        VALUES ('new-1', 'user-1', '2026-12-22', 'evening', '晚报', '晚间内容', '[]', '[]', 0, '2026-12-22T13:00:00')
        """
    )
    conn.commit()
    conn.close()
