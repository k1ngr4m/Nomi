from collections.abc import AsyncGenerator
import pytest
from httpx import AsyncClient

from app.llm.router import ProviderSpec, llm_router


@pytest.mark.asyncio
async def test_apple_health_sync_toggle_clear_and_prompt_injection(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # 1. Default empty state
    res0 = await client.get("/api/apple-health/summary")
    assert res0.status_code == 200
    body0 = res0.json()
    assert body0["is_enabled"] is False
    assert body0["has_data"] is False

    # 2. Sync full HealthKit snapshot from iPhone
    sync_payload = {
        "device_name": "iPhone 16 Pro",
        "timezone": "Asia/Shanghai",
        "synced_at": "2026-12-22T06:00:00Z",
        "profile": {
            "biological_sex": "男",
            "age": 29,
            "blood_type": "O+",
            "height_cm": 176.5,
            "latest_weight_kg": 69.2,
            "latest_bmi": 22.2,
            "latest_body_fat_pct": 16.8,
        },
        "daily_summaries": [
            {
                "date": "2026-12-22",
                "steps": 8420,
                "active_energy_kcal": 485.0,
                "exercise_minutes": 42.0,
                "stand_hours": 10,
                "move_goal_kcal": 500.0,
                "exercise_goal_min": 30.0,
                "stand_goal_hours": 12,
                "distance_km": 6.32,
                "sleep_hours": 7.2,
                "sleep_deep_hours": 1.6,
                "sleep_rem_hours": 1.8,
                "sleep_core_hours": 3.8,
                "resting_heart_rate": 58.0,
                "heart_rate_avg": 71.0,
                "heart_rate_min": 52.0,
                "heart_rate_max": 146.0,
                "hrv_ms": 62.0,
                "spo2_pct": 98.5,
                "water_ml": 1800.0,
                "caffeine_mg": 120.0,
                "extra_metrics": {"步行速度": "4.8 km/h"},
            },
            {
                "date": "2026-12-21",
                "steps": 11200,
                "active_energy_kcal": 620.0,
                "sleep_hours": 6.4,
            },
        ],
        "latest_metrics": [
            {
                "key": "blood_pressure",
                "label": "血压",
                "category": "vitals",
                "value_text": "118/76 mmHg",
                "recorded_at": "2026-12-21T22:00:00Z",
            }
        ],
        "recent_workouts": [
            {
                "activity_type": "户外跑步",
                "start_at": "2026-12-22T00:10:00Z",
                "end_at": "2026-12-22T00:45:00Z",
                "duration_minutes": 35.0,
                "energy_kcal": 340.0,
                "distance_km": 5.4,
                "source_name": "Apple Watch",
            }
        ],
    }

    sync_res = await client.post("/api/apple-health/sync", json=sync_payload)
    assert sync_res.status_code == 200
    synced = sync_res.json()
    assert synced["is_enabled"] is True
    assert synced["has_data"] is True
    assert synced["days_covered"] == 2
    assert synced["today"]["steps"] == 8420
    assert synced["today"]["sleep_hours"] == 7.2
    assert synced["recent_workouts"][0]["activity_type"] == "户外跑步"

    # 3. Configure mock LLM and verify detailed vs concise injection in stream
    captured_prompts: list[str] = []
    await client.post(
        "/api/settings/providers",
        json={
            "name": "MockLLM",
            "provider_type": "openai_compatible",
            "base_url": "https://mock.local/v1",
            "api_key": "sk-mock-key",
            "chat_model": "gpt-4o-mini",
            "is_default": True,
        },
    )

    async def fake_stream_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.6
    ) -> AsyncGenerator[str, None]:
        captured_prompts.append(str(messages[0]["content"]))
        yield "昨晚睡得不错，今天运动量也很达标。"

    async def fake_complete_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.3
    ) -> str:
        return "[]"

    monkeypatch.setattr(type(llm_router), "stream_chat", fake_stream_chat)
    monkeypatch.setattr(type(llm_router), "complete_chat", fake_complete_chat)

    # Detailed health question gets full report (including BP, extra_metrics, deep sleep, workouts)
    res_health_chat = await client.post(
        "/api/stream/send",
        json={"content": "我昨晚睡眠和今天心率怎么样？"},
    )
    assert res_health_chat.status_code == 200
    prompt_detailed = captured_prompts[-1]
    assert "Apple 健康数据（只读同步）" in prompt_detailed
    assert "深睡1.6h" in prompt_detailed
    assert "118/76 mmHg" in prompt_detailed
    assert "户外跑步" in prompt_detailed
    assert "步行速度 4.8 km/h" in prompt_detailed

    # 4. Morning briefing includes Apple Health summary
    gen = await client.post("/api/briefings/generate")
    assert gen.status_code == 200

    # 5. Disable toggle -> health data must NOT be injected into prompt
    off_res = await client.put("/api/apple-health/config", json={"is_enabled": False})
    assert off_res.status_code == 200
    assert off_res.json()["is_enabled"] is False
    assert off_res.json()["has_data"] is True

    res_disabled_chat = await client.post(
        "/api/stream/send",
        json={"content": "今天步数多少？"},
    )
    assert res_disabled_chat.status_code == 200
    assert "Apple 健康数据（只读同步）" not in captured_prompts[-1]

    # 6. Clear synced health data
    del_res = await client.delete("/api/apple-health/data")
    assert del_res.status_code == 200
    assert del_res.json()["has_data"] is False
    assert del_res.json()["daily_summaries"] == []


@pytest.mark.asyncio
async def test_apple_health_weekly_report_statistical_and_ai(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Empty state returns null
    r0 = await client.get("/api/apple-health/weekly-report")
    assert r0.status_code == 200
    assert r0.json() is None

    # Sync 10 days of summaries (7 recent + 3 prior)
    daily = [
        {"date": f"2026-10-{18 - i:02d}", "steps": 7000 + i * 200, "sleep_hours": 7.5, "resting_heart_rate": 60.0, "hrv_ms": 48.0}
        for i in range(7)
    ] + [
        {"date": f"2026-10-{11 - i:02d}", "steps": 5500, "sleep_hours": 6.8, "resting_heart_rate": 63.0, "hrv_ms": 42.0}
        for i in range(3)
    ]
    await client.post(
        "/api/apple-health/sync",
        json={"device_name": "iPhone", "daily_summaries": daily},
    )

    # Statistical report works without LLM
    r1 = await client.get("/api/apple-health/weekly-report")
    assert r1.status_code == 200
    stat = r1.json()
    assert stat["week_key"] == "2026-10-12..2026-10-18"
    assert stat["is_ai_generated"] is False
    assert "7 小时 30 分钟" in stat["preview"]

    # Configure mock LLM and generate AI weekly report (cached)
    await client.post(
        "/api/settings/providers",
        json={
            "name": "MockLLM",
            "provider_type": "openai_compatible",
            "base_url": "https://mock.local/v1",
            "api_key": "sk-mock-key",
            "chat_model": "gpt-4o-mini",
            "is_default": True,
        },
    )

    async def fake_complete_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.4
    ) -> str:
        return (
            '{"title": "健康周报 · 2026-10-12 ~ 10-18", '
            '"preview": "上周平均每晚睡 7 小时 30 分钟，比前一周多 42 分钟，恢复状态明显向好。", '
            '"highlights": ["睡眠增加 42 分钟", "HRV 提升至 48 ms"], '
            '"summary_markdown": "## 本周概览\\n\\n整体睡眠与恢复均优于前一周。"}'
        )

    monkeypatch.setattr(type(llm_router), "complete_chat", fake_complete_chat)

    r2 = await client.post("/api/apple-health/weekly-report/generate")
    assert r2.status_code == 200
    ai_rep = r2.json()
    assert ai_rep["is_ai_generated"] is True
    assert "恢复状态明显向好" in ai_rep["preview"]

    # Subsequent GET returns cached AI weekly report
    r3 = await client.get("/api/apple-health/weekly-report")
    assert r3.status_code == 200
    assert r3.json()["is_ai_generated"] is True
    assert r3.json()["summary_markdown"] == ai_rep["summary_markdown"]


@pytest.mark.asyncio
async def test_apple_health_sync_auto_summarizes_historical_records(
    client: AsyncClient, monkeypatch: pytest.MonkeyPatch
) -> None:
    # 1. Sync rich Apple Health snapshot -> should auto-create structured health MemoryItems
    sync_payload = {
        "device_name": "iPhone 16 Pro",
        "daily_summaries": [
            {
                "date": "2026-10-20",
                "steps": 8200,
                "active_energy_kcal": 460.0,
                "sleep_hours": 7.4,
                "sleep_in_bed_hours": 7.9,
                "sleep_deep_hours": 1.5,
                "sleep_rem_hours": 1.8,
                "resting_heart_rate": 61.0,
                "hrv_ms": 46.0,
                "spo2_pct": 98.5,
            },
            {
                "date": "2026-10-19",
                "steps": 6400,
                "active_energy_kcal": 380.0,
                "sleep_hours": 6.9,
                "sleep_in_bed_hours": 7.5,
                "resting_heart_rate": 64.0,
                "hrv_ms": 40.0,
            },
        ],
        "profile": {
            "biological_sex": "男",
            "age": 29,
            "height_cm": 176.0,
            "latest_weight_kg": 69.5,
        },
        "recent_workouts": [
            {
                "activity_type": "户外跑步",
                "start_at": "2026-10-20T07:00:00Z",
                "end_at": "2026-10-20T07:35:00Z",
                "duration_minutes": 35.0,
                "energy_kcal": 320.0,
            }
        ],
    }

    sync_res = await client.post("/api/apple-health/sync", json=sync_payload)
    assert sync_res.status_code == 200

    mem_res = await client.get("/api/memories", params={"category": "health"})
    assert mem_res.status_code == 200
    health_mems = mem_res.json()
    titles = {m["title"] for m in health_mems}
    assert "睡眠基线" in titles
    assert "恢复与心率基线" in titles
    assert "活动与运动习惯" in titles
    assert "身体基础体征" in titles
    assert len(health_mems) == 4

    # 2. Syncing again updates in place without duplicating records
    sync_payload["daily_summaries"][0]["steps"] = 9500
    await client.post("/api/apple-health/sync", json=sync_payload)
    health_mems_2 = (await client.get("/api/memories", params={"category": "health"})).json()
    assert len(health_mems_2) == 4

    # 3. Deleting one auto record is respected on routine sync
    body_mem = next(m for m in health_mems_2 if m["title"] == "身体基础体征")
    await client.delete(f"/api/memories/{body_mem['id']}")
    await client.post("/api/apple-health/sync", json=sync_payload)
    health_mems_3 = (await client.get("/api/memories", params={"category": "health"})).json()
    assert len(health_mems_3) == 3

    # 4. Explicit /summarize-records with AI enriches & restores records
    await client.post(
        "/api/settings/providers",
        json={
            "name": "MockLLM",
            "provider_type": "openai_compatible",
            "base_url": "https://mock.local/v1",
            "api_key": "sk-mock-key",
            "chat_model": "gpt-4o-mini",
            "is_default": True,
        },
    )

    async def fake_complete_chat(
        self, provider: ProviderSpec | None, messages: list[dict], temperature: float = 0.3
    ) -> str:
        return (
            '[{"key": "auto_health:sleep", "title": "睡眠基线", '
            '"content": "## AI 睡眠基线\\n\\n近 2 晚平均睡 7 小时 9 分钟，作息规律。"}]'
        )

    monkeypatch.setattr(type(llm_router), "complete_chat", fake_complete_chat)

    sum_res = await client.post("/api/apple-health/summarize-records?use_ai=true&force=true")
    assert sum_res.status_code == 200
    summarized = sum_res.json()
    assert len(summarized) == 4
    sleep_rec = next(m for m in summarized if m["title"] == "睡眠基线")
    assert "AI 睡眠基线" in sleep_rec["content"]
