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
