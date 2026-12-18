import pytest
from httpx import AsyncClient


@pytest.mark.asyncio
async def test_health_and_auth_enforcement(client: AsyncClient) -> None:
    res = await client.get("/api/health")
    assert res.status_code == 200
    assert res.json()["status"] == "ok"

    # Unauthenticated request to protected route must fail
    unauth = await client.get("/api/memories", headers={"Authorization": ""})
    assert unauth.status_code == 401


@pytest.mark.asyncio
async def test_providers_and_preferences_crud(client: AsyncClient) -> None:
    # Add provider
    create_res = await client.post(
        "/api/settings/providers",
        json={
            "name": "DeepSeek",
            "provider_type": "openai_compatible",
            "base_url": "https://api.deepseek.com/v1",
            "api_key": "sk-test-1234567890",
            "chat_model": "deepseek-chat",
            "is_default": True,
        },
    )
    assert create_res.status_code == 201
    created = create_res.json()
    assert created["has_api_key"] is True
    assert created["api_key_masked"].startswith("sk-t")

    list_res = await client.get("/api/settings/providers")
    assert list_res.status_code == 200
    assert len(list_res.json()) == 1

    # Preferences update
    pref_res = await client.put(
        "/api/settings/preferences",
        json={"user_name": "Yiming", "briefing_hour": 7, "briefing_minute": 30},
    )
    assert pref_res.status_code == 200
    assert pref_res.json()["user_name"] == "Yiming"
    assert pref_res.json()["briefing_hour"] == 7

    # Delete provider
    del_res = await client.delete(f"/api/settings/providers/{created['id']}")
    assert del_res.status_code == 204
